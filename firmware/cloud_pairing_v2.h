#pragma once

// First-time setup requires no display, button or code. Ephemeral P-256 ECDH
// protects credentials from passive observers on local Wi-Fi. The public key
// itself is not authenticated: an active local-network impersonator can act
// as a man in the middle. Do not claim stronger device identity verification.
#include <Preferences.h>
#include "wifi_join.h"
#include <cJSON.h>
#include <esp_system.h>
#include <mbedtls/base64.h>
#include <mbedtls/ecdh.h>
#include <mbedtls/md.h>
#include <mbedtls/gcm.h>
#include <mbedtls/platform_util.h>

static mbedtls_ecp_group cloudPairGroup;
static mbedtls_mpi cloudPairPrivate;
static mbedtls_ecp_point cloudPairPublic;
static uint8_t cloudPairSalt[16] = {};
static uint32_t cloudPairStarted = 0;
static uint8_t cloudPairAttempts = 0;
static bool cloudPairActive = false;
static bool cloudPairIsWifi = false;

static int cloudRandom(void*, unsigned char* output, size_t size) {
    esp_fill_random(output, size);
    return 0;
}

static void cloudEndPairing() {
    if (cloudPairActive) {
        mbedtls_ecp_group_free(&cloudPairGroup);
        mbedtls_mpi_free(&cloudPairPrivate);
        mbedtls_ecp_point_free(&cloudPairPublic);
    }
    cloudPairActive = false;
    mbedtls_platform_zeroize(cloudPairSalt, sizeof(cloudPairSalt));
}

static bool cloudPairingActive() {
    if (cloudPairActive && static_cast<uint32_t>(millis() - cloudPairStarted) >= 180000u) cloudEndPairing();
    return cloudPairActive;
}

static bool cloudDecode64(const cJSON* item, unsigned char* output, size_t capacity, size_t& count) {
    if (!cJSON_IsString(item) || !item->valuestring || strlen(item->valuestring) > 1024) return false;
    return mbedtls_base64_decode(output, capacity, &count,
        reinterpret_cast<const unsigned char*>(item->valuestring), strlen(item->valuestring)) == 0;
}

static bool cloudSafeField(const char* value, size_t low, size_t high, bool host) {
    if (!value) return false;
    const size_t size = strlen(value);
    if (size < low || size > high) return false;
    for (size_t i = 0; i < size; ++i) {
        const char c = value[i];
        if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
              c == '-' || (!host && c == '_') || (host && c == '.'))) return false;
    }
    return true;
}

static bool cloudValidWifiPassword(const char* value) {
    if (!value) return false;
    const size_t size = strlen(value);
    if (size == 0 || (size >= 8 && size <= 63)) return true;
    if (size != 64) return false;
    for (size_t i = 0; i < size; ++i) {
        const char c = value[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) return false;
    }
    return true;
}

static void cloudStartPairing(bool wifi) {
    if (radioBusy || heater_wifi::busy()) { server.send(409, "application/json", "{\"error\":\"busy\"}"); return; }
    Preferences existing;
    if (!existing.begin("heater-cloudcfg", false)) { server.send(503, "application/json", "{}"); return; }
    const bool configured = existing.isKey("config");
    existing.end();
    if (configured && !wifi) { server.send(409, "application/json", "{\"error\":\"already_configured\"}"); return; }
    cloudEndPairing();
    mbedtls_ecp_group_init(&cloudPairGroup);
    mbedtls_mpi_init(&cloudPairPrivate);
    mbedtls_ecp_point_init(&cloudPairPublic);
    cloudPairActive = true;
    cloudPairIsWifi = wifi;
    if (mbedtls_ecp_group_load(&cloudPairGroup, MBEDTLS_ECP_DP_SECP256R1) != 0 ||
        mbedtls_ecp_gen_keypair(&cloudPairGroup, &cloudPairPrivate, &cloudPairPublic, cloudRandom, nullptr) != 0) {
        cloudEndPairing(); server.send(503, "application/json", "{}"); return;
    }
    esp_fill_random(cloudPairSalt, sizeof(cloudPairSalt));
    unsigned char publicBytes[65], public64[100], salt64[32];
    size_t publicSize = 0, public64Size = 0, salt64Size = 0;
    const bool ok = mbedtls_ecp_point_write_binary(&cloudPairGroup, &cloudPairPublic, MBEDTLS_ECP_PF_UNCOMPRESSED,
        &publicSize, publicBytes, sizeof(publicBytes)) == 0 && publicSize == sizeof(publicBytes) &&
        mbedtls_base64_encode(public64, sizeof(public64), &public64Size, publicBytes, publicSize) == 0 &&
        mbedtls_base64_encode(salt64, sizeof(salt64), &salt64Size, cloudPairSalt, sizeof(cloudPairSalt)) == 0;
    if (!ok) { cloudEndPairing(); server.send(503, "application/json", "{}"); return; }
    public64[public64Size] = 0; salt64[salt64Size] = 0;
    cloudPairAttempts = 0;
    cloudPairStarted = millis();
    String result = String("{\"public_key\":\"") + reinterpret_cast<char*>(public64) +
                    "\",\"session_id\":\"" + reinterpret_cast<char*>(salt64) + "\"}";
    server.sendHeader("Cache-Control", "no-store");
    if (wifi && useAP && staSSID.isEmpty() && !configured && !prefs.isKey("resetID")) {
        result.remove(result.length() - 1);
        result += ",\"create_local_key\":true}";
    }
    server.send(200, "application/json", result);
}

static void cloudSavePairing(bool wifi) {
    if (!cloudPairingActive()) { server.send(409, "application/json", "{\"error\":\"expired\"}"); return; }
    if (cloudPairIsWifi != wifi) { server.send(409, "application/json", "{\"error\":\"wrong_session\"}"); return; }
    if (++cloudPairAttempts > 5) { cloudEndPairing(); server.send(403, "application/json", "{}"); return; }
    const String body = server.arg("plain");
    if (body.length() > 1024) { server.send(400, "application/json", "{}"); return; }
    cJSON* envelope = cJSON_Parse(body.c_str());
    unsigned char nonce[12] = {}, tag[16] = {}, ciphertext[512] = {}, plaintext[513] = {}, peerBytes[65] = {}, salt[16] = {};
    unsigned char shared[32] = {}, key[32] = {}, prk[32] = {};
    size_t nonceSize=0, tagSize=0, ciphertextSize=0, peerSize=0, saltSize=0;
    bool ok = envelope && cJSON_IsObject(envelope) &&
        cloudDecode64(cJSON_GetObjectItemCaseSensitive(envelope, "nonce"), nonce, sizeof(nonce), nonceSize) && nonceSize == sizeof(nonce) &&
        cloudDecode64(cJSON_GetObjectItemCaseSensitive(envelope, "tag"), tag, sizeof(tag), tagSize) && tagSize == sizeof(tag) &&
        cloudDecode64(cJSON_GetObjectItemCaseSensitive(envelope, "payload"), ciphertext, sizeof(ciphertext), ciphertextSize) && ciphertextSize > 0 &&
        cloudDecode64(cJSON_GetObjectItemCaseSensitive(envelope, "client_key"), peerBytes, sizeof(peerBytes), peerSize) && peerSize == sizeof(peerBytes) &&
        cloudDecode64(cJSON_GetObjectItemCaseSensitive(envelope, "session_id"), salt, sizeof(salt), saltSize) && saltSize == sizeof(salt);
    unsigned int mismatch = 0;
    for (size_t i=0; i<sizeof(salt); ++i) mismatch |= salt[i] ^ cloudPairSalt[i];
    ok = ok && mismatch == 0;
    mbedtls_ecp_point peer; mbedtls_ecp_point_init(&peer);
    mbedtls_mpi secret; mbedtls_mpi_init(&secret);
    const unsigned char info[] = "heater-cloud-v2";
    unsigned char expand[sizeof(info)];
    memcpy(expand, info, sizeof(info) - 1);
    expand[sizeof(info) - 1] = 1;
    if (ok) {
        ok = mbedtls_ecp_point_read_binary(&cloudPairGroup, &peer, peerBytes, peerSize) == 0 &&
             mbedtls_ecp_check_pubkey(&cloudPairGroup, &peer) == 0 &&
             mbedtls_ecdh_compute_shared(&cloudPairGroup, &secret, &peer, &cloudPairPrivate, cloudRandom, nullptr) == 0 &&
             mbedtls_mpi_write_binary(&secret, shared, sizeof(shared)) == 0 &&
             mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256), salt, sizeof(salt), shared, sizeof(shared), prk) == 0 &&
             mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256), prk, sizeof(prk), expand, sizeof(expand), key) == 0;
    }
    mbedtls_ecp_point_free(&peer); mbedtls_mpi_free(&secret);
    if (ok) {
        mbedtls_gcm_context gcm; mbedtls_gcm_init(&gcm);
        ok = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, key, 256) == 0 &&
             mbedtls_gcm_auth_decrypt(&gcm, ciphertextSize, nonce, sizeof(nonce), info, sizeof(info)-1,
                                      tag, sizeof(tag), ciphertext, plaintext) == 0;
        mbedtls_gcm_free(&gcm);
    }
    mbedtls_platform_zeroize(shared, sizeof(shared)); mbedtls_platform_zeroize(key, sizeof(key)); mbedtls_platform_zeroize(prk, sizeof(prk));
    cJSON_Delete(envelope);
    cJSON* config = ok ? cJSON_ParseWithLength(reinterpret_cast<const char*>(plaintext), ciphertextSize) : nullptr;
    if (wifi) {
        cJSON* ssid = config ? cJSON_GetObjectItemCaseSensitive(config, "ssid") : nullptr;
        cJSON* password = config ? cJSON_GetObjectItemCaseSensitive(config, "password") : nullptr;
        cJSON* name = config ? cJSON_GetObjectItemCaseSensitive(config, "device_name") : nullptr;
        ok = ok && cJSON_IsString(ssid) && ssid->valuestring && strlen(ssid->valuestring) > 0 && strlen(ssid->valuestring) <= 32 &&
             cJSON_IsString(password) && cloudValidWifiPassword(password->valuestring) &&
             cJSON_IsString(name) && name->valuestring && strlen(name->valuestring) > 0 && strlen(name->valuestring) <= 63;
        cJSON* localID = config ? cJSON_GetObjectItemCaseSensitive(config, "local_id") : nullptr;
        cJSON* localKey = config ? cJSON_GetObjectItemCaseSensitive(config, "local_key") : nullptr;
        const bool createKey = localID || localKey;
        if (ok && createKey) {
            Preferences stored;
            ok = useAP && staSSID.isEmpty() && !prefs.isKey("resetID") &&
                 cJSON_IsString(localID) && cloudSafeField(localID->valuestring, 36, 36, false) &&
                 cJSON_IsString(localKey) && cloudSafeField(localKey->valuestring, 43, 43, false) &&
                 stored.begin("heater-cloudcfg", false) && !stored.isKey("config");
        }
        if (ok) ok = heater_wifi::enqueue(ssid->valuestring, password->valuestring, name->valuestring,
            createKey ? localID->valuestring : "", createKey ? localKey->valuestring : "");
        if (cJSON_IsString(localKey) && localKey->valuestring)
            mbedtls_platform_zeroize(localKey->valuestring, strlen(localKey->valuestring));
        if (cJSON_IsString(password) && password->valuestring)
            mbedtls_platform_zeroize(password->valuestring, strlen(password->valuestring));
        cJSON_Delete(config); mbedtls_platform_zeroize(plaintext, sizeof(plaintext));
        if (!ok) { server.send(403, "application/json", "{\"error\":\"invalid\"}"); return; }
        cloudEndPairing(); server.sendHeader("Cache-Control", "no-store");
        server.send(202, "application/json", "{\"accepted\":true}");
        return;
    }
    cJSON* host = config ? cJSON_GetObjectItemCaseSensitive(config, "host") : nullptr;
    cJSON* port = config ? cJSON_GetObjectItemCaseSensitive(config, "port") : nullptr;
    cJSON* id = config ? cJSON_GetObjectItemCaseSensitive(config, "device_id") : nullptr;
    cJSON* deviceKey = config ? cJSON_GetObjectItemCaseSensitive(config, "device_key") : nullptr;
    ok = ok && cJSON_IsString(host) && cloudSafeField(host->valuestring, 1, 253, true) &&
         cJSON_IsNumber(port) && port->valuedouble >= 1 && port->valuedouble <= 65535 &&
         port->valuedouble == static_cast<int>(port->valuedouble) &&
         cJSON_IsString(id) && cloudSafeField(id->valuestring, 16, 128, false) &&
         cJSON_IsString(deviceKey) && cloudSafeField(deviceKey->valuestring, 43, 128, false);
    if (ok) {
        Preferences settings;
        if (!settings.begin("heater-cloudcfg", false)) ok = false;
        else {
            const String value(reinterpret_cast<const char*>(plaintext));
            ok = settings.putString("config", value) == value.length() && settings.getString("config", "") == value;
            settings.end();
        }
    }
    cJSON_Delete(config); mbedtls_platform_zeroize(plaintext, sizeof(plaintext));
    if (!ok) { server.send(403, "application/json", "{\"error\":\"invalid\"}"); return; }
    cloudEndPairing();
    server.sendHeader("Cache-Control", "no-store");
    server.send(200, "application/json", "{\"configured\":true}");
    delay(200); ESP.restart();
}

static void cloudProvisionRoutes() {
    server.on("/api/wifi/networks", HTTP_GET, []() {
        server.sendHeader("Cache-Control", "no-store");
        if (radioBusy || heater_wifi::busy()) { server.send(409, "application/json", "{\"error\":\"busy\"}"); return; }
        // Only serve the setup AP or peers on the directly connected LAN.
        const uint32_t mask = useAP ? uint32_t(IPAddress(255,255,255,0)) : uint32_t(WiFi.subnetMask());
        const uint32_t own = useAP ? uint32_t(WiFi.softAPIP()) : uint32_t(WiFi.localIP());
        const uint32_t peer = uint32_t(server.client().remoteIP());
        if (!mask || !own || !peer || ((own ^ peer) & mask)) {
            server.send(403, "application/json", "{}"); return;
        }
        static uint32_t lastScan = 0;
        static String cached;
        if (lastScan && uint32_t(millis() - lastScan) < 8000u && !cached.isEmpty()) {
            server.send(200, "application/json", cached); return;
        }
        const int count = WiFi.scanNetworks(false, false, false, 150);
        if (count < 0) { WiFi.scanDelete(); server.send(503, "application/json", "{\"error\":\"scan_failed\"}"); return; }
        cJSON* root = cJSON_CreateObject();
        cJSON* networks = root ? cJSON_AddArrayToObject(root, "networks") : nullptr;
        if (!networks) { if (root) cJSON_Delete(root); WiFi.scanDelete(); server.send(503, "application/json", "{}"); return; }
        for (int i = 0; i < count && i < 40; ++i) {
            const String name = WiFi.SSID(i);
            if (!name.isEmpty() && name.length() <= 32 && name != "Diesel-Pilot") cJSON_AddItemToArray(networks, cJSON_CreateString(name.c_str()));
        }
        char* body = cJSON_PrintUnformatted(root);
        if (body) { cached = body; lastScan = millis(); server.send(200, "application/json", body); cJSON_free(body); }
        else server.send(503, "application/json", "{}");
        cJSON_Delete(root);
        WiFi.scanDelete();
    });
    server.on("/api/cloud/info", HTTP_GET, []() {
        Preferences settings;
        String deviceID;
        if (settings.begin("heater-cloudcfg", true)) {
            String saved = settings.getString("config", "");
            settings.end();
            cJSON* root = cJSON_Parse(saved.c_str());
            cJSON* id = root ? cJSON_GetObjectItemCaseSensitive(root, "device_id") : nullptr;
            if (cJSON_IsString(id) && cloudSafeField(id->valuestring, 16, 128, false)) deviceID = id->valuestring;
            cJSON_Delete(root);
        }
        server.sendHeader("Cache-Control", "no-store");
        if (deviceID.isEmpty()) server.send(200, "application/json", "{}");
        else server.send(200, "application/json", String("{\"device_id\":\"") + deviceID + "\"}");
    });
    server.on("/api/cloud/start", HTTP_POST, []() { cloudStartPairing(false); });
    server.on("/api/cloud/setup", HTTP_POST, []() { cloudSavePairing(false); });
    server.on("/api/wifi/start", HTTP_POST, []() { cloudStartPairing(true); });
    server.on("/api/wifi/setup", HTTP_POST, []() { cloudSavePairing(true); });
}
