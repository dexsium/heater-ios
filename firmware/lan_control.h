#pragma once
// Only the main loop consumes tickets. Neither a radio frame nor an HTTP
// retransmission can generate a second command from the same signed request.
namespace heater_lan {
struct Ticket {
    String value, version;
    uint32_t issued;
    int state, setting;
    bool automatic;
};
static Ticket tickets[4];
static uint8_t cursor;
static bool waiting;
static uint32_t sentAt;
static uint64_t baseline;
static int setting() {
    return heaterStatus.autoMode ? heaterStatus.setpoint :
        (heaterVersion == "V1" ? v1Readings.level : heaterStatus.pumpFreq);
}
static bool busy() {
    if (waiting && radioStateSequence > baseline && uint32_t(millis() - sentAt) > 5000u) waiting = false;
    return waiting;
}
static String proof(const String& id, const String& secret, const String& text) {
    const auto sha = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    uint8_t root[32], key[32], tag[32];
    const String scope = "heater-lan-v1|" + id;
    const bool ok = sha && scope.length() == 14 + id.length() &&
        mbedtls_md(sha, (const uint8_t*)secret.c_str(), secret.length(), root) == 0 &&
        mbedtls_md_hmac(sha, root, sizeof(root), (const uint8_t*)scope.c_str(), scope.length(), key) == 0 &&
        mbedtls_md_hmac(sha, key, sizeof(key), (const uint8_t*)text.c_str(), text.length(), tag) == 0;
    mbedtls_platform_zeroize(root, sizeof(root));
    mbedtls_platform_zeroize(key, sizeof(key));
    return ok ? heater_reset::hex(tag, sizeof(tag)) : String("");
}
static String field(cJSON* obj, const char* name) {
    auto entry = cJSON_GetObjectItemCaseSensitive(obj, name);
    return cJSON_IsString(entry) && entry->valuestring ? String(entry->valuestring) : String("");
}
static void fail(int code) { server.send(code, "application/json", "{}"); }
static void handle(bool write) {
    server.sendHeader("Cache-Control", "no-store");
    uint32_t own = uint32_t(WiFi.localIP()), mask = uint32_t(WiFi.subnetMask()), peer = uint32_t(server.client().remoteIP());
    if (useAP || !own || !mask || !peer || ((own ^ peer) & mask)) return fail(403);
    Preferences config;
    if (!config.begin("heater-cloudcfg", false)) return fail(503);
    const bool hosted = config.isKey("config");
    config.end();
    const String id = hosted ? cloudID : prefs.getString("resetID", "");
    const String secret = hosted ? cloudKey : prefs.getString("resetKey", "");
    if (!cloudSafeField(id.c_str(),16,128,false) || !cloudSafeField(secret.c_str(),43,128,false)) return fail(403);
    const String data = server.arg("plain");
    cJSON* root = data.length() <= 512 ? cJSON_Parse(data.c_str()) : nullptr;
    if (!root) return fail(400);
    if (!write) {
        const String nonce = field(root, "nonce");
        cJSON_Delete(root);
        if (!cloudSafeField(nonce.c_str(),36,36,false)) return fail(400);
        uint8_t random[32];
        esp_fill_random(random, sizeof(random));
        Ticket& ticket = tickets[cursor++ % 4];
        ticket = Ticket{heater_reset::hex(random, sizeof(random)), heaterVersion, millis(),
                        int(heaterStatus.state), setting(), bool(heaterStatus.autoMode)};
        const String payload = currentStatusJSON();
        const String mac = proof(id, secret, "status|" + nonce + "|" + ticket.value + "|" + payload);
        if (mac.length() != 64 || payload.isEmpty() || ticket.value.length() != 64) return fail(503);
        cJSON* reply = cJSON_CreateObject();
        if (!reply) return fail(503);
        cJSON_AddStringToObject(reply,"challenge",ticket.value.c_str());
        cJSON_AddStringToObject(reply,"id",id.c_str());
        cJSON_AddStringToObject(reply,"proof",mac.c_str());
        cJSON_AddStringToObject(reply,"payload",payload.c_str());
        char* text = cJSON_PrintUnformatted(reply);
        cJSON_Delete(reply);
        if (!text) return fail(503);
        server.send(200, "application/json", text);
        cJSON_free(text);
        return;
    }
    const String token = field(root,"challenge"), cmd = field(root,"action"), uuid = field(root,"id"), mac = field(root,"proof");
    cJSON_Delete(root);
    if (!cloudSafeField(uuid.c_str(),36,36,false) || token.length()!=64 || mac.length()!=64) return fail(400);
    Ticket* current = nullptr;
    for (auto& ticket : tickets) if (ticket.value == token) current = &ticket;
    if (!current || uint32_t(millis()-current->issued) >= 5000u) return fail(409);
    const String expected = proof(id, secret, "command|" + token + "|" + uuid + "|" + cmd);
    if (expected.length()!=64 || !heater_reset::equalProof(expected.c_str(),mac.c_str(),64)) return fail(403);
    current->value = "";
    if (!heaterPaired || radioBusy || radioSpiTimeout || !radioStateValid ||
        uint32_t(millis()-radioStateUpdate) >= 10000u || current->version != heaterVersion ||
        current->state != heaterStatus.state || heater_wifi::busy() || cloudPairingActive() ||
        !heater_reset::challenge.isEmpty() || heater_ota::active() || otaLocked || busy() ||
        (hosted && cloudStore.blockedOrDuplicate(uuid.c_str()))) return fail(409);
    const bool automatic = heaterStatus.autoMode;
    uint8_t code;
    if (cmd == "on" || cmd == "off") {
        if (cmd == "on" ? heaterStatus.state != STATE_OFF || heaterStatus.errorCode != ERR_NONE :
                          heaterStatus.state != STATE_RUNNING) return fail(409);
        code = CMD_POWER;
    } else {
        const int delta = cmd == "up" ? 1 : (cmd == "down" ? -1 : 0);
        if (current->automatic != automatic || current->setting != setting() ||
            cloudHeaterState() == heater_remote::HeaterState::Transitional ||
            (heaterVersion != "V2" && !v1CanControl(delta))) return fail(409);
        if (delta) code = delta > 0 ? CMD_UP : CMD_DOWN;
        else if ((cmd == "auto" && !automatic) || (cmd == "manual" && automatic)) code = CMD_MODE;
        else return fail(409);
    }
    for (auto& ticket : tickets) ticket.value = "";
    waiting = true;
    sentAt = millis();
    baseline = radioStateSequence;
    sendCommand(code);
    server.send(202, "application/json", "{\"result\":\"sent_unconfirmed\"}");
}
static void routes() {
    server.on("/api/lan/read", HTTP_POST, [] { handle(false); });
    server.on("/api/lan/command", HTTP_POST, [] { handle(true); });
}
}
