#pragma once

#include <esp_wifi.h>
#include <mbedtls/md.h>
#include "reset_guard.h"

// Called only by the Arduino main loop. The server authorizes one nonce, but
// only a different proof returned after erasure can release the registration.
namespace heater_reset {
static String challenge;
static uint32_t since;
static String module() {
    char id[17];
    snprintf(id, sizeof(id), "%012llX", static_cast<unsigned long long>(ESP.getEfuseMac()));
    return String(id);
}

static String hex(const uint8_t* data, size_t count) {
    static const char digits[] = "0123456789abcdef";
    String result;
    if (!result.reserve(count * 2)) return "";
    for (size_t i = 0; i < count; ++i) {
        result += digits[data[i] >> 4];
        result += digits[data[i] & 15];
    }
    return result;
}

static String mac(const char* purpose, const String& id, const String& key, const String& nonce) {
    const String text = String("heater-reset-v1|") + purpose + "|" + module() + "|" + id + "|" + nonce;
    const mbedtls_md_info_t* sha = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    uint8_t hash[32], proof[32];
    const bool ok = sha && mbedtls_md(sha, reinterpret_cast<const uint8_t*>(key.c_str()), key.length(), hash) == 0 &&
        mbedtls_md_hmac(sha, hash, sizeof(hash), reinterpret_cast<const uint8_t*>(text.c_str()), text.length(), proof) == 0;
    mbedtls_platform_zeroize(hash, sizeof(hash));
    return ok ? hex(proof, sizeof(proof)) : String("");
}

static bool clearNamespace(const char* name) {
    Preferences storage;
    if (!storage.begin(name, false)) return false;
    const bool ok = storage.clear();
    storage.end();
    return ok;
}

// Recover an interrupted erase before loading Wi-Fi, cloud or radio settings.
// The journal contains only a receipt, never credentials or authorization.
static bool finish() {
    Preferences journal;
    if (!journal.begin("heater-reset", false)) return false;
    return completeJournal(journal, clearNamespace, [] {
        if (WiFi.getMode() == WIFI_MODE_NULL && !WiFi.mode(WIFI_STA)) return false;
        return esp_wifi_set_storage(WIFI_STORAGE_FLASH) == ESP_OK && esp_wifi_restore() == ESP_OK;
    });
}

static void recover() {
    Preferences journal;
    if (!journal.begin("heater-reset", true)) return; // Never create a journal on an ordinary boot.
    const bool interrupted = journal.isKey("pending");
    journal.end();
    if (interrupted) {
        if (!finish()) delay(3000);
        ESP.restart();
    }
}

static bool commandPending() {
    Preferences state;
    if (!state.begin("heater-cloud", false)) return true;
    const String command = state.getString("command", "");
    return state.isKey("command") && !command.startsWith("D:0:") && !command.startsWith("D:1:");
}

static bool canReset() {
    if (radioBusy) return false;
    const bool blocked = commandPending();
    return permitted(heaterPaired, radioStateValid, uint32_t(millis() - radioStateUpdate),
                     heaterStatus.state == STATE_OFF, blocked, heater_wifi::busy() || cloudPairingActive());
}

static bool field(cJSON* body, const char* name, const String& value) {
    cJSON* item = cJSON_GetObjectItemCaseSensitive(body, name);
    return cJSON_IsString(item) && item->valuestring && value == item->valuestring;
}

static void handle(bool confirm) {
    server.sendHeader("Cache-Control", "no-store");
    const uint32_t mask = useAP ? uint32_t(IPAddress(255,255,255,0)) : uint32_t(WiFi.subnetMask());
    const uint32_t own = useAP ? uint32_t(WiFi.softAPIP()) : uint32_t(WiFi.localIP());
    const uint32_t peer = uint32_t(server.client().remoteIP());
    if (!mask || !own || !peer || ((own ^ peer) & mask)) { server.send(403, "application/json", "{}"); return; }
    Preferences config;
    if (!config.begin("heater-cloudcfg", false)) { server.send(503, "application/json", "{}"); return; }
    const bool hosted = config.isKey("config");
    config.end();
    // A corrupt cloud configuration must never fall back to a local key.
    const String id = hosted ? cloudID : prefs.getString("resetID", "");
    const String key = hosted ? cloudKey : prefs.getString("resetKey", "");
    if (!hosted && id.isEmpty() && !confirm && useAP && staSSID.isEmpty()) {
        Preferences history;
        if (history.begin("heater-reset", true)) {
            const String done = history.getString("done", "");
            if (!done.isEmpty()) { server.send(200, "application/json", done); return; }
        }
    }
    if (!cloudSafeField(id.c_str(), 16, 128, false) || !cloudSafeField(key.c_str(), 43, 128, false)) {
        server.send(200, "application/json", "{\"result\":\"no_key\"}"); return;
    }
    if (!canReset()) {
        challenge = "";
        server.send(200, "application/json", heater_wifi::busy() || cloudPairingActive() ?
            "{\"result\":\"busy\"}" : "{\"result\":\"unsafe\"}");
        return;
    }
    if (!confirm) {
        uint8_t random[16];
        esp_fill_random(random, sizeof(random));
        challenge = hex(random, sizeof(random));
        since = millis();
    }
    const String nonce = challenge;
    const String prefix = String("{\"module_id\":\"") + module() + "\",\"device_id\":\"" + id + "\",\"nonce\":\"" + nonce + "\"";
    if (!challengeValid(nonce.length() == 32, since, millis())) {
        challenge = ""; server.send(409, "application/json", "{}"); return;
    }
    if (!confirm) { server.send(200, "application/json", prefix + "}"); return; }
    challenge = ""; // consume even a failed attempt
    const String data = server.arg("plain");
    cJSON* body = data.length() < 768 ? cJSON_Parse(data.c_str()) : nullptr;
    cJSON* auth = body ? cJSON_GetObjectItemCaseSensitive(body, "authorization") : nullptr;
    const String expected = mac("authorize", id, key, nonce);
    const bool accepted = cJSON_IsObject(body) && field(body, "nonce", nonce) && field(body, "module_id", module()) &&
        field(body, "device_id", id) && cJSON_IsString(auth) && auth->valuestring && expected.length() == 64 &&
        equalProof(expected.c_str(), auth->valuestring, strlen(auth->valuestring));
    cJSON_Delete(body);
    if (!accepted) { server.send(403, "application/json", "{}"); return; }
    const String proof = mac("done", id, key, nonce);
    const String receipt = prefix + ",\"receipt\":\"" + proof + "\"}";
    Preferences journal;
    if (proof.length() != 64 || !receipt.endsWith("\"}") || !canReset() ||
        !journal.begin("heater-reset", false) || journal.putString("pending", receipt) != receipt.length()) {
        server.send(503, "application/json", "{}"); return;
    }
    journal.end();
    if (finish()) server.send(200, "application/json", receipt);
    else server.send(503, "application/json", "{}");
    delay(500);
    ESP.restart();
}

static void routes() {
    server.on("/api/reset/start", HTTP_POST, []() { handle(false); });
    server.on("/api/reset/confirm", HTTP_POST, []() { handle(true); });
}

static void expire() {
    if (!challenge.isEmpty() && !challengeValid(true, since, millis())) challenge = "";
}
}
