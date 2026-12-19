#pragma once

#include <esp_ota_ops.h>
#include <mbedtls/pk.h>
#include <mbedtls/sha256.h>
#include "ota_public_key.h"
#include "ota_policy.h"

// Arduino normally confirms an image before setup(). Wait for the main loop
// and an authenticated cloud connection instead.
extern "C" bool verifyRollbackLater() { return true; }

#define OTA_STRINGIFY_IMPL(x) #x
#define OTA_STRINGIFY(x) OTA_STRINGIFY_IMPL(x)
namespace heater_ota {
static const char target[] = "heater-esp32-4m-v1";
static const char identity[] = "heater-esp32-4m-v1|" HEATER_VERSION "|" OTA_STRINGIFY(HEATER_BUILD);
static bool trial = false, usable = false, live = false;
static uint64_t finalSequence = 0;
static uint32_t startedAt, connectedAt, lastPacket, generation, build, size, offset;
static uint32_t lastRequest;
static char transfer[33];
static wifi_ps_type_t originalSleep;
static bool changedSleep = false;
static esp_ota_handle_t handle = 0;
static const esp_partition_t* slot = nullptr;
static uint8_t expected[32];

static bool active() { return trial || handle != 0; }

static void memory() {
    Serial.printf("[OTA] heap=%u min=%u largest=%u stack=%u\n", unsigned(ESP.getFreeHeap()),
                  unsigned(ESP.getMinFreeHeap()), unsigned(ESP.getMaxAllocHeap()),
                  unsigned(uxTaskGetStackHighWaterMark(nullptr)));
}

static void setup() {
    const auto* running = esp_ota_get_running_partition();
    slot = esp_ota_get_next_update_partition(nullptr);
    if (!running || !slot || slot == running || slot->size != 0x140000 || running->size != slot->size ||
        !((running->address == 0x10000 && slot->address == 0x150000) ||
          (running->address == 0x150000 && slot->address == 0x10000))) return;
    esp_ota_img_states_t state;
    const esp_err_t result = esp_ota_get_state_partition(running, &state);
    if (result == ESP_OK && state == ESP_OTA_IMG_PENDING_VERIFY) {
        trial = true;
        startedAt = millis();
    } else if (result == ESP_ERR_NOT_FOUND && running->address == 0x10000) {
        // Standard USB installations can have empty otadata. Register the
        // working slot as the rollback candidate before the first OTA.
        if (esp_ota_set_boot_partition(running) != ESP_OK ||
            esp_ota_mark_app_valid_cancel_rollback() != ESP_OK) return;
    } else if (result != ESP_OK || (state != ESP_OTA_IMG_VALID && state != ESP_OTA_IMG_UNDEFINED)) {
        return;
    }
    usable = true;
    Serial.println(identity);
    Serial.printf("[OTA] boot build=%u slot=%s trial=%d reset=%d\n", unsigned(HEATER_BUILD), running->label, trial, int(esp_reset_reason()));
}

static void checkTrial() {
    if (!trial) return;
    const uint32_t now = millis();
    if (!cloudChannel.acknowledged() || useAP || WiFi.status() != WL_CONNECTED) connectedAt = 0;
    else if (!connectedAt) connectedAt = now;
    else if (uint32_t(now - connectedAt) >= 12000u && cloudConfigured &&
             ota_policy::confirmBoot(heaterPaired, radioStateValid, uint32_t(now - radioStateUpdate)) &&
             esp_ota_mark_app_valid_cancel_rollback() == ESP_OK) {
        trial = false;
        Serial.println("[OTA] boot confirmed");
        return;
    }
    if (uint32_t(now - startedAt) >= 120000u) {
        esp_ota_mark_app_invalid_rollback_and_reboot();
        ESP.restart();
    }
}

static bool permitted(bool runningInstall) {
    return ota_policy::permit(runningInstall, heaterPaired, radioStateValid,
            uint32_t(millis() - radioStateUpdate), heaterStatus.state == STATE_OFF,
            heaterStatus.state == STATE_RUNNING, heaterStatus.errorCode == ERR_ON || heaterStatus.errorCode == ERR_NONE);
}
static bool safe(bool runningInstall) {
    return usable && !trial && cloudChannel.connected() && !useAP && WiFi.status() == WL_CONNECTED &&
           !radioBusy && !heater_wifi::busy() && !cloudPairingActive() && heater_reset::challenge.isEmpty() &&
           permitted(runningInstall) && !heater_reset::commandPending();
}
static bool ready() {
    return !active() && safe(heaterPaired && heaterStatus.state == STATE_RUNNING);
}

static uint32_t number(cJSON* root, const char* field) {
    cJSON* value = cJSON_GetObjectItemCaseSensitive(root, field);
    if (!cJSON_IsNumber(value) || !(value->valuedouble > 0 && value->valuedouble <= 2147483647.0) ||
        value->valuedouble != double(value->valueint)) return 0;
    return uint32_t(value->valueint);
}

static const char* text(cJSON* root, const char* field) {
    cJSON* item = cJSON_GetObjectItemCaseSensitive(root, field);
    return cJSON_IsString(item) ? item->valuestring : "";
}

static bool decode(const char* input, uint8_t* output, size_t length) {
    if (strlen(input) != length * 2) return false;
    for (size_t i = 0; i < length; ++i) {
        unsigned value = 0;
        for (unsigned j = 0; j < 2; ++j) {
            char c = input[i*2+j];
            if (c >= '0' && c <= '9') value = value * 16 + c - '0';
            else if (c >= 'a' && c <= 'f') value = value * 16 + c - 'a' + 10;
            else return false;
        }
        output[i] = uint8_t(value);
    }
    return true;
}

static bool verify(cJSON* root) {
    size = number(root, "size");
    const uint32_t now = uint32_t(time(nullptr)), expires = number(root, "expires_at");
    const char* digest = text(root, "sha256");
    const char* signature = text(root, "signature");
    const char* release = text(root, "version");
    const size_t length = strlen(signature) / 2;
    uint8_t der[72], hash[32];
    if (!safe(live) || strcmp(target, text(root, "target")) || build <= HEATER_BUILD ||
        !size || size > slot->size || now < 1700000000u || expires < now || expires - now > 30 ||
        !*release || strlen(release) > 17 || strspn(release, "0123456789.") != strlen(release) ||
        !decode(digest, expected, 32) || length < 68 || length > sizeof(der) ||
        !decode(signature, der, length)) return false;
    char message[160];
    const int n = snprintf(message, sizeof(message), "heater-ota-v1|%s|%s|%u|%u|%s",
                           target, release, unsigned(build), unsigned(size), digest);
    if (n <= 0 || n >= int(sizeof(message)) ||
        mbedtls_sha256_ret(reinterpret_cast<uint8_t*>(message), n, hash, 0) != 0) return false;
    mbedtls_pk_context key;
    mbedtls_pk_init(&key);
    const bool valid = mbedtls_pk_parse_public_key(&key, reinterpret_cast<const uint8_t*>(OTA_PUBLIC_KEY),
                                                   sizeof(OTA_PUBLIC_KEY)) == 0 &&
                       mbedtls_pk_verify(&key, MBEDTLS_MD_SHA256, hash, 32, der, length) == 0;
    mbedtls_pk_free(&key);
    return valid;
}

static bool imageMatches() {
    mbedtls_sha256_context ctx;
    mbedtls_sha256_init(&ctx);
    uint8_t buffer[1024], hash[32];
    bool ok = mbedtls_sha256_starts_ret(&ctx, 0) == 0;
    for (uint32_t i = 0; ok && i < size; i += sizeof(buffer)) {
        const size_t n = size - i < sizeof(buffer) ? size - i : sizeof(buffer);
        ok = esp_partition_read(slot, i, buffer, n) == ESP_OK &&
             mbedtls_sha256_update_ret(&ctx, buffer, n) == 0;
        if (!(i % 65536)) delay(1);
    }
    ok = ok && mbedtls_sha256_finish_ret(&ctx, hash) == 0 && !memcmp(hash, expected, 32);
    mbedtls_sha256_free(&ctx);
    return ok;
}

static void restoreSleep() {
    if (changedSleep) WiFi.setSleep(originalSleep);
    changedSleep = false;
}

static void fail(const char* reason) {
    if (handle) esp_ota_abort(handle);
    handle = 0;
    Serial.printf("[OTA] failed %s at %u\n", reason, unsigned(offset));
    memory();
    if (cloudChannel.connected() && build && (transfer[0] || generation == cloudChannel.generation()))
        cloudChannel.otaMessage("ota_failed", build, offset, transfer, reason);
    restoreSleep();
}

static void request() {
    lastRequest = millis();
    if (!cloudChannel.otaMessage("ota_next", build, offset, transfer)) {
        if (!transfer[0]) fail("disconnected");
        else Serial.printf("[OTA] waiting to retry at %u\n", unsigned(offset));
    }
}

static void tick() {
    checkTrial();
    OtaFrame& frame = cloudChannel.block;
    OtaStart start;
    if (!handle) {
        if (frame.available()) frame.release();
        if (!cloudChannel.offer(start)) {
            // During trial the HTTP handler is suspended, so its idle delay
            // is absent. Block for one tick instead of spinning until ACK.
            if (trial) vTaskDelay(1);
            return;
        }
        generation = start.generation;
        offset = 0;
        transfer[0] = 0;
        cJSON* msg = cJSON_Parse(start.text);
        live = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(msg, "live"));
        build = number(msg, "build");
        const char* id = text(msg, "transfer");
        if (strlen(id) == 32 && strspn(id, "0123456789abcdef") == 32)
            memcpy(transfer, id, sizeof(transfer));
        const bool valid = msg && (!*id || *transfer) && verify(msg);
        cJSON_Delete(msg);
        if (!safe(live)) { fail("unsafe"); return; }
        if (!valid || generation != cloudChannel.generation()) { fail("manifest"); return; }
        if (esp_ota_begin(slot, OTA_WITH_SEQUENTIAL_WRITES, &handle) != ESP_OK) { fail("storage"); return; }
        originalSleep = WiFi.getSleep();
        changedSleep = originalSleep != WIFI_PS_NONE && WiFi.setSleep(false);
        Serial.printf("[OTA] start build=%u size=%u resume=%d\n",unsigned(build),unsigned(size),transfer[0]!=0);
        memory();
        lastPacket = millis();
        request();
        return;
    }
    if (!permitted(live)) { fail("unsafe"); return; }
    const uint32_t now = millis();
    const bool online = cloudChannel.connected() && WiFi.status() == WL_CONNECTED;
    if (useAP || (!transfer[0] && (!online || generation != cloudChannel.generation()))) {
        fail("disconnected"); return;
    }
    if (uint32_t(now - lastPacket) >= (transfer[0] ? 80000u : 20000u)) {
        fail(online ? "transfer_timeout" : "disconnected"); return;
    }
    if (!online) { delay(2); return; }
    if (offset == size) {
        if (frame.available()) frame.release();
        if (generation != cloudChannel.generation()) { fail("disconnected"); return; }
        // Wait for a new state from the bound heater after the final block.
        // Leave the loop available for stop commands until activation.
        if (live && radioStateSequence == finalSequence) { delay(1); return; }
        const esp_err_t finished = esp_ota_end(handle);
        handle = 0;
        if (finished != ESP_OK || !imageMatches()) { fail("integrity"); return; }
        if (!safe(live) || generation != cloudChannel.generation()) { fail("unsafe"); return; }
        if (esp_ota_set_boot_partition(slot) != ESP_OK) { fail("activation"); return; }
        cloudChannel.otaMessage("ota_reboot", build, offset, transfer);
        delay(300);
        ESP.restart();
        return;
    }
    if (generation != cloudChannel.generation()) {
        generation = cloudChannel.generation();
        if (frame.available()) frame.release();
        Serial.printf("[OTA] resume at %u\n", unsigned(offset));
        request();
        return;
    }
    if (!frame.available()) {
        if (transfer[0] && uint32_t(now - lastRequest) >= 6000u) request();
        delay(1);
        return;
    }
    // A reply delayed beyond a retry must never be written twice.
    if (transfer[0] && (frame.generation() != generation ||
        (frame.word(0) == build && frame.word(4) < offset))) {
        frame.release();
        return;
    }
    const bool validFrame = frame.generation() == generation && frame.word(0) == build && frame.word(4) == offset &&
                    frame.length() == (size-offset > 4096u ? 4096u : size-offset) &&
                    frame.length() > 0;
    const auto writeResult = validFrame ? esp_ota_write(handle, frame.payload(), frame.length()) : ESP_ERR_INVALID_ARG;
    const bool ok = writeResult == ESP_OK;
    if (!ok) Serial.printf("[OTA] write result=0x%x\n", unsigned(writeResult));
    if (ok) offset += frame.length();
    frame.release();
    if (!ok) { fail(validFrame ? "storage" : "invalid_packet"); return; }
    lastPacket = millis();
    if (!(offset % 131072u) || offset == size) {
        Serial.printf("[OTA] stored %u\n", unsigned(offset));
        memory();
    }
    if (offset < size) request();
    else finalSequence = radioStateSequence;
}
}
