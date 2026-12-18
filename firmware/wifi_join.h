#pragma once

#include <atomic>
#include "wifi_recovery.h"
#include <cJSON.h>
#include <ESPmDNS.h>
#include <esp_wifi.h>
#include <mbedtls/platform_util.h>

// Only the Arduino loop owns the transaction. Wi-Fi events run on another task.
SET_LOOP_TASK_STACK_SIZE(16384);
#include <esp_ota_ops.h>
#define HEATER_BUILD 16
namespace heater_wifi {
static bool cloudOnline = false;
static bool watchdog = false;
static uint32_t cloudRestarts = 0, silenceMs = 0;
static std::atomic<uint32_t> drops{0};
enum class Phase { Idle, Queued, Disconnecting, Joining, Joined, Failed };
static Phase phase = Phase::Idle;
static std::atomic<uint8_t> disconnectReason{0};
static const char* failure = nullptr;
static uint32_t since = 0;
static Recovery recovery;
static uint32_t retryCount = 0, recoveredCount = 0, linkRepairs = 0;
static uint32_t lastPoll = 0;
static bool retried = false;
static String candidate, secret, name, localID, localKey;

static bool busy() {
    return phase != Phase::Idle && phase != Phase::Failed;
}

static bool connected() {
    return WiFi.status() == WL_CONNECTED && uint32_t(WiFi.localIP()) != 0;
}

static const char* reason() {
    switch (disconnectReason.load()) {
        case WIFI_REASON_NO_AP_FOUND: return "no_ap";
        case WIFI_REASON_AUTH_FAIL:
        case WIFI_REASON_4WAY_HANDSHAKE_TIMEOUT:
        case WIFI_REASON_HANDSHAKE_TIMEOUT: return "auth";
        case WIFI_REASON_ASSOC_FAIL:
        case WIFI_REASON_ASSOC_TOOMANY: return "association";
        default: return "timeout";
    }
}

static void advertise() {
    char host[32];
    snprintf(host, sizeof(host), "dieselpilot-%08lx", (unsigned long)(ESP.getEfuseMac() & 0xffffffffUL));
    if (MDNS.begin(host)) {
        MDNS.addService("dieselpilot", "tcp", 80);
        MDNS.addServiceTxt("dieselpilot", "tcp", "api", "1");
    }
}

static bool compatibility = false;
static bool setProfile(bool legacy) {
    const uint8_t mask = WIFI_PROTOCOL_11B | WIFI_PROTOCOL_11G | (legacy ? 0 : WIFI_PROTOCOL_11N);
    uint8_t actual = 0;
    const bool ok = esp_wifi_set_protocol(WIFI_IF_STA, mask) == ESP_OK &&
        esp_wifi_get_protocol(WIFI_IF_STA, &actual) == ESP_OK && mask == actual;
    compatibility = ok && legacy;
    Serial.printf("[WiFi] station_protocol=%u applied=%d\n", unsigned(actual), int(ok));
    return ok;
}

static void narrowChannel() {
    // Less overlap in crowded 2.4 GHz networks. Only change this station.
    const auto result = esp_wifi_set_bandwidth(WIFI_IF_STA, WIFI_BW_HT20);
    Serial.printf("[WiFi] ht20=%u\n", unsigned(result == ESP_OK));
}

static void openSetup() {
    WiFi.setAutoReconnect(false);
    WiFi.disconnect();
    WiFi.mode(WIFI_AP_STA);
    setProfile(false);
    narrowChannel();
    useAP = true;
    if (!WiFi.softAP(apSSID.c_str(), apPassword.c_str())) Serial.println("WiFi: AP start failed");
    Serial.printf("WiFi: AP, result=%s, reason=%u\n", failure ? failure : "setup", unsigned(disconnectReason.load()));
    displayLine2 = "AP: " + apSSID;
    displayLine3 = WiFi.softAPIP().toString();
}

static void boot() {
    WiFi.persistent(false);
    WiFi.setHostname(deviceName.c_str());
    WiFi.setScanMethod(WIFI_ALL_CHANNEL_SCAN);
    WiFi.onEvent([](arduino_event_id_t, arduino_event_info_t info) {
        const uint8_t r = info.wifi_sta_disconnected.reason;
        if (r != WIFI_REASON_ASSOC_LEAVE) {
            disconnectReason.store(r);
            drops.fetch_add(1);
        }
    }, ARDUINO_EVENT_WIFI_STA_DISCONNECTED);
    if (!staSSID.isEmpty()) {
        WiFi.mode(WIFI_STA);
        // Do not experiment with an active heater. On a previously set up,
        // unpaired controller prefer b/g for the first join attempt only.
        if (!heaterPaired) setProfile(true);
        narrowChannel();
        WiFi.setAutoReconnect(false);
        for (int attempt = 0; attempt < 2 && !connected(); ++attempt) {
            if (attempt && compatibility) {
                WiFi.disconnect(false, false);
                setProfile(false);
                narrowChannel();
            }
            WiFi.begin(staSSID.c_str(), staPassword.c_str());
            const uint32_t start = millis();
            while (!connected() && millis() - start < 12500u) delay(100);
        }
        if (connected()) {
            useAP = false;
            WiFi.setAutoReconnect(true);
            WiFi.setSleep(false);
            advertise();
            displayLine2 = "IP:";
            displayLine3 = WiFi.localIP().toString();
            Serial.println("WiFi: STA " + displayLine3);
            return;
        }
        failure = reason();
        phase = Phase::Failed;
    }
    openSetup();
}

static void clearCandidate() {
    if (secret.length()) mbedtls_platform_zeroize(secret.begin(), secret.length());
    if (localKey.length()) mbedtls_platform_zeroize(localKey.begin(), localKey.length());
    localKey = ""; localID = "";
    secret = ""; candidate = ""; name = "";
}

static bool enqueue(const char* ssid, const char* password, const char* device,
                    const char* keyID = "", const char* key = "") {
    if (busy()) return false;
    localID = keyID; localKey = key;
    if (localID != keyID || localKey != key) { clearCandidate(); return false; }
    candidate = ssid; secret = password; name = device;
    if (candidate != ssid || secret != password || name != device) { clearCandidate(); return false; }
    recovery.reset();
    phase = Phase::Queued;
    since = millis();
    failure = nullptr;
    return true;
}

static bool saveVerified() {
    prefs.putString("deviceName", name);
    prefs.putString("staPass", secret);
    prefs.putString("staSSID", candidate);
    if (prefs.getString("deviceName", "") == name && prefs.getString("staPass", "\xff") == secret &&
        prefs.getString("staSSID", "") == candidate) {
        // Save an owner key only on the first verified join. A change of
        // network must never replace an existing local or cloud identity.
        if (localID.isEmpty() || (!prefs.isKey("resetID") &&
            prefs.putString("resetKey", localKey) == localKey.length() &&
            prefs.putString("resetID", localID) == localID.length())) {
            deviceName = name; staSSID = candidate; staPassword = secret;
            return true;
        }
    }
    prefs.putString("deviceName", deviceName);
    prefs.putString("staPass", staPassword);
    prefs.putString("staSSID", staSSID);
    return false;
}

static void fail(const char* error) {
    failure = error;
    phase = Phase::Failed;
    clearCandidate();
    Serial.printf("WiFi: failed, result=%s, reason=%u\n", failure, unsigned(disconnectReason.load()));
    WiFi.disconnect();
    if (!useAP && !staSSID.isEmpty()) {
        WiFi.setAutoReconnect(true);
        WiFi.begin(staSSID.c_str(), staPassword.c_str());
    }
}

static void tick() {
    const uint32_t now = millis();
    const uint32_t elapsed = now - since;
    switch (phase) {
        case Phase::Idle:
        case Phase::Failed:
            if (uint32_t(now - lastPoll) < 500u) return;
            lastPoll = now;
            switch (recovery.poll(now, !staSSID.isEmpty(), connected(), useAP,
                                  useAP && WiFi.softAPgetStationNum() != 0, otaLocked)) {
                case Recovery::Action::Wait: break;
                case Recovery::Action::Retry:
                    ++retryCount;
                    Serial.printf("[WiFi] retry=%u ap=%u reason=%u\n", unsigned(retryCount),
                                  unsigned(useAP), unsigned(disconnectReason.load()));
                    // Keep the setup AP and NVS intact. Only retry verified credentials.
                    WiFi.disconnect(false, false);
                    WiFi.begin(staSSID.c_str(), staPassword.c_str());
                    break;
                case Recovery::Action::Setup:
                    if (!failure) failure = reason();
                    phase = Phase::Failed;
                    MDNS.end();
                    openSetup();
                    break;
                case Recovery::Action::Restored:
                    if (useAP) {
                        if (WiFi.SSID() != staSSID) { WiFi.disconnect(false, false); return; }
                        WiFi.softAPdisconnect(true);
                        useAP = false;
                        failure = nullptr;
                        phase = Phase::Idle;
                    } else {
                        MDNS.end();
                    }
                    WiFi.setAutoReconnect(true);
                    WiFi.setSleep(false);
                    advertise();
                    if (time(nullptr) < 1700000000) configTime(0, 0, "pool.ntp.org", "time.cloudflare.com");
                    displayLine2 = "IP:";
                    displayLine3 = WiFi.localIP().toString();
                    ++recoveredCount;
                    Serial.printf("[WiFi] restored=%u\n", unsigned(recoveredCount));
                    break;
            }
            return;
        case Phase::Queued:
            // Let the client receive HTTP 202 before changing the radio channel.
            if (elapsed < 1000u) return;
            WiFi.setAutoReconnect(false);
            WiFi.disconnect();
            since = now;
            phase = Phase::Disconnecting;
            return;
        case Phase::Disconnecting:
            if (connected()) { if (elapsed > 3000u) fail("timeout"); return; }
            if (compatibility) setProfile(false);
            if (elapsed < 250u) return;
            disconnectReason.store(0);
            retried = false;
            WiFi.begin(candidate.c_str(), secret.c_str());
            since = now;
            phase = Phase::Joining;
            return;
        case Phase::Joining:
            if (connected() && WiFi.SSID() == candidate) {
                if (!saveVerified()) { fail("storage"); return; }
                clearCandidate();
                phase = Phase::Joined;
                since = now;
                Serial.println("WiFi: verified STA " + WiFi.localIP().toString());
            } else if (elapsed >= 25000u) {
                fail(reason());
            } else if (!retried && elapsed >= 12500u && WiFi.status() != WL_IDLE_STATUS) {
                retried = true;
                WiFi.begin(candidate.c_str(), secret.c_str());
            }
            return;
        case Phase::Joined:
            // Still report AP while the iPhone reads the assigned LAN address.
            if (useAP && elapsed < 6000u) return;
            if (useAP) WiFi.softAPdisconnect(true);
            else MDNS.end();
            useAP = false;
            WiFi.setAutoReconnect(true);
            advertise();
            configTime(0, 0, "pool.ntp.org", "time.cloudflare.com");
            displayLine2 = "IP:";
            displayLine3 = WiFi.localIP().toString();
            phase = Phase::Idle;
            WiFi.setSleep(false);
            recovery.reset();
            return;
    }
}

static void info() {
    char id[17];
    snprintf(id, sizeof(id), "%012llX", static_cast<unsigned long long>(ESP.getEfuseMac()));
    const bool station = !useAP && connected() && !busy();
    cJSON* root = cJSON_CreateObject();
    if (!root) { server.send(503, "application/json", "{}"); return; }
    cJSON_AddStringToObject(root, "moduleID", id);
    cJSON_AddStringToObject(root, "hostname", deviceName.c_str());
    cJSON_AddStringToObject(root, "wifiMode", useAP ? "AP" : (station ? "STA" : "OFFLINE"));
    cJSON_AddStringToObject(root, "wifiState", phase == Phase::Joined ? "joined" : busy() ? "connecting" :
                            failure ? "failed" : station ? "connected" : "idle");
    if (failure) cJSON_AddStringToObject(root, "wifiError", failure);
    if (station) cJSON_AddStringToObject(root, "wifiSSID", WiFi.SSID().c_str());
    if (phase == Phase::Joined && connected()) cJSON_AddStringToObject(root, "homeIP", WiFi.localIP().toString().c_str());
    cJSON_AddStringToObject(root, "ip", (useAP ? WiFi.softAPIP() : WiFi.localIP()).toString().c_str());
    cJSON_AddStringToObject(root, "mqtt", mqttEnabled && mqtt.connected() ? "Connected" : "Disconnected");
    cJSON_AddStringToObject(root, "ota", "SignedCloud");
    cJSON_AddStringToObject(root, "uptime", (String(millis() / 60000) + " min").c_str());
    cJSON_AddStringToObject(root, "version", version.c_str());
    cJSON_AddNumberToObject(root, "firmwareBuild", HEATER_BUILD);
    cJSON_AddBoolToObject(root, "cloudOTA", true);
    cJSON_AddStringToObject(root, "otaSlot", esp_ota_get_running_partition()->label);
    cJSON_AddBoolToObject(root, "cloudConnected", station && cloudOnline);
    cJSON_AddNumberToObject(root, "wifiDrops", drops.load());
    cJSON_AddNumberToObject(root, "cloudRestarts", cloudRestarts);
    cJSON_AddNumberToObject(root, "cloudSilenceMs", silenceMs);
    cJSON_AddNumberToObject(root, "resetReason", int(esp_reset_reason()));
    cJSON_AddBoolToObject(root, "loopWatchdog", watchdog);
    if (station) cJSON_AddNumberToObject(root, "wifiRssi", WiFi.RSSI());
    cJSON_AddNumberToObject(root, "wifiRetries", retryCount);
    cJSON_AddNumberToObject(root, "wifiRecoveries", recoveredCount);
    cJSON_AddNumberToObject(root, "wifiLinkRepairs", linkRepairs);
    cJSON_AddBoolToObject(root, "wifiCompatibility", compatibility);
    cJSON_AddNumberToObject(root, "wifiLastDisconnect", disconnectReason.load());
    cJSON_AddBoolToObject(root, "wifiScan", true);
    char* body = cJSON_PrintUnformatted(root);
    cJSON_Delete(root);
    server.sendHeader("Cache-Control", "no-store");
    if (body) { server.send(200, "application/json", body); cJSON_free(body); }
    else server.send(503, "application/json", "{}");
}
} // namespace heater_wifi
