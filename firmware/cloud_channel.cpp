#include "cloud_channel.h"
#include <esp_transport_ssl.h>
#include <cJSON.h>
#include <cstring>
#include <ctime>
#include <cmath>

bool CloudChannel::safeToken(const String& value, size_t minimum, size_t maximum) {
    if (value.length() < minimum || value.length() > maximum) return false;
    for (size_t i = 0; i < value.length(); ++i) {
        const char c = value[i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '-' || c == '_')) return false;
    }
    return true;
}

bool CloudChannel::begin(const String& host, uint16_t port, const String& deviceID, const String& deviceKey, const char* trustedRoot) {
    if (running_.load() || !trustedRoot || !*trustedRoot || time(nullptr) < 1700000000 ||
        !safeToken(deviceID, 16, 128) || !safeToken(deviceKey, 43, 128) || !port || host.length() == 0 || host.length() > 253)
        return false;
    for (size_t i = 0; i < host.length(); ++i) {
        const char c = host[i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '-' || c == '.')) return false;
    }
    host_ = host;
    port_ = port;
    trust_ = trustedRoot;
    path_ = "/v1/device-channel/" + deviceID;
    headers_ = "Authorization: Bearer " + deviceKey + "\r\n";
    if (!queue_) queue_ = xQueueCreate(4, sizeof(CloudPowerCommand));
    if (!outbox_) outbox_ = xQueueCreate(1, sizeof(Outbound));
    if (!receipts_) receipts_ = xQueueCreate(1, sizeof(Receipt));
    if (!queue_ || !outbox_ || !receipts_) return false;
    xQueueReset(queue_);
    xQueueReset(outbox_);
    xQueueReset(receipts_);
    lastInbound_.store(millis());
    stopping_.store(false);
    running_.store(true);
    if (xTaskCreate(worker, "heater-wss", 16384, this, 4, nullptr) != pdPASS) {
        running_.store(false);
        return false;
    }
    return true;
}

// The network task alone owns TLS. A failed write cannot close a socket
// that another task is polling. Wait for disposal before reusing state.
bool CloudChannel::end() {
    stopping_.store(true);
    // Never stall radio processing or the loop watchdog on a TLS timeout.
    if (running_.load()) return false;
    offered_.store(false);
    if (block.available()) block.release();
    return true;
}

void CloudChannel::worker(void* context) {
    auto& channel = *static_cast<CloudChannel*>(context);
    uint32_t backoff = 1000;
    while (!channel.stopping_.load()) {
        const uint32_t before = channel.generation();
        esp_transport_handle_t tls = esp_transport_ssl_init();
        esp_transport_handle_t ws = tls ? esp_transport_ws_init(tls) : nullptr;
        if (ws) {
            // IDF 4.4 adds the terminating NUL when installing the PEM.
            esp_transport_ssl_set_cert_data(tls, channel.trust_, strlen(channel.trust_));
            esp_transport_ws_config_t cfg = {};
            cfg.ws_path = channel.path_.c_str();
            cfg.headers = channel.headers_.c_str();
            cfg.propagate_control_frames = true;
            if (esp_transport_ws_set_config(ws, &cfg) == ESP_OK) channel.communicate(ws);
            channel.connected_.store(false);
            channel.generation_.fetch_add(1);
            channel.frames_.reset();
            esp_transport_close(ws);
            esp_transport_destroy(ws);
        }
        if (tls) esp_transport_destroy(tls);
        const bool handshake = channel.generation() - before == 2;
        backoff = handshake ? 1000 : (backoff < 4000 ? backoff * 2 : 8000);
        for (uint32_t i = 0; i < backoff && !channel.stopping_.load(); i += 50) delay(50);
    }
    channel.running_.store(false);
    vTaskDelete(nullptr);
}

void CloudChannel::communicate(esp_transport_handle_t ws) {
    const uint32_t dial = millis();
    if (esp_transport_connect(ws, host_.c_str(), port_, 9000) < 0) {
        Serial.printf("[Link] dial_failed_ms=%u errno=%d\n", unsigned(millis()-dial), errno);
        return;
    }
    Serial.printf("[Link] dial_ms=%u\n", unsigned(millis()-dial));
    const uint32_t session = generation_.fetch_add(1) + 1;
    lastInbound_.store(millis());
    connected_.store(true);
    while (!stopping_.load()) {
        if (silenceMs() >= 15000u) {
            Serial.println("[Link] server_silent");
            return;
        }
        Outbound msg;
        if (xQueueReceive(outbox_, &msg, 0) == pdTRUE) {
            if (msg.session != session || uint32_t(millis()-msg.created) >= 2500u) {
                const Receipt expired = {msg.ticket, false};
                xQueueOverwrite(receipts_, &expired);
                continue;
            }
            const auto opcode = ws_transport_opcodes_t(WS_TRANSPORT_OPCODES_TEXT | WS_TRANSPORT_OPCODES_FIN);
            const int written = esp_transport_ws_send_raw(ws, opcode, msg.data, msg.length, 2200);
            const Receipt receipt = {msg.ticket, written == msg.length};
            xQueueOverwrite(receipts_, &receipt);
            if (!receipt.ok) {
                Serial.printf("[Link] write_failure=%d errno=%d\n", written, errno);
                return;
            }
        }
        const int ready = esp_transport_poll_read(ws, 20);
        if (ready < 0 || (ready > 0 && !receive(ws, session))) {
            Serial.printf("[Link] read_failure=%d errno=%d\n", ready, errno);
            return;
        }
    }
}

bool CloudChannel::receive(esp_transport_handle_t ws, uint32_t session) {
    char buffer[1024];
    uint32_t received = 0;
    int total = 0;
    const uint32_t start = millis();
    do {
        if (stopping_.load() || uint32_t(millis()-start) >= 6000u) return false;
        const int n = esp_transport_read(ws, buffer, sizeof(buffer), 3000);
        const auto opcode = esp_transport_ws_get_read_opcode(ws);
        const int length = esp_transport_ws_get_read_payload_len(ws);
        if (n < 0 || length < 0 || length > 4104 || (received && length != total)) return false;
        total = length;
        if (opcode == WS_TRANSPORT_OPCODES_PING || opcode == WS_TRANSPORT_OPCODES_PONG) {
            if (n != total || n > 125 || received) return false;
            if (opcode == WS_TRANSPORT_OPCODES_PING) {
                const auto pong = ws_transport_opcodes_t(WS_TRANSPORT_OPCODES_PONG | WS_TRANSPORT_OPCODES_FIN);
                if (esp_transport_ws_send_raw(ws, pong, buffer, n, 2000) != n) return false;
            }
            return true;
        }
        if (n == 0 || received + n > uint32_t(total)) return false;
        if (opcode == WS_TRANSPORT_OPCODES_BINARY) {
            block.feed(session, received, total, buffer, n);
        } else if (opcode == WS_TRANSPORT_OPCODES_TEXT && total < 512) {
            if (frames_.feed(1, received, total, buffer, n)) parse();
        } else return false;
        received += n;
    } while (received < uint32_t(total));
    lastInbound_.store(millis());
    return true;
}

void CloudChannel::parse() {
    auto* self = this;
    cJSON* root = cJSON_ParseWithLength(self->frames_.data(), self->frames_.size());
    if (!root || !cJSON_IsObject(root)) { cJSON_Delete(root); return; }
    cJSON* type = cJSON_GetObjectItemCaseSensitive(root, "type");
    if (cJSON_IsString(type) && !strcmp(type->valuestring, "status_ack")) {
        self->lastAck_.store(millis());
        self->ackGeneration_.store(self->generation());
        cJSON_Delete(root);
        return;
    }
    if (cJSON_IsString(type) && !strcmp(type->valuestring, "ota")) {
        if (!self->offered_.load()) {
            self->start_.generation = self->generation();
            strlcpy(self->start_.text, self->frames_.data(), sizeof(self->start_.text));
            self->offered_.store(true);
        }
        cJSON_Delete(root);
        return;
    }
    cJSON* id = cJSON_GetObjectItemCaseSensitive(root, "id");
    cJSON* desired = cJSON_GetObjectItemCaseSensitive(root, "desired_on");
    cJSON* expected = cJSON_GetObjectItemCaseSensitive(root, "expected_on");
    cJSON* action = cJSON_GetObjectItemCaseSensitive(root, "action");
    cJSON* targetMode = cJSON_GetObjectItemCaseSensitive(root, "target_mode");
    cJSON* expires = cJSON_GetObjectItemCaseSensitive(root, "expires_at");
    const time_t now = time(nullptr);
    const bool isPower = cJSON_IsString(type) && strcmp(type->valuestring, "power") == 0 && cJSON_IsBool(desired);
    const bool isReconcile = cJSON_IsString(type) && strcmp(type->valuestring, "reconcile") == 0 && cJSON_IsBool(expected);
    const bool isAdjust = cJSON_IsString(type) && strcmp(type->valuestring, "adjustment") == 0 && cJSON_IsString(action) &&
        (strcmp(action->valuestring, "up") == 0 || strcmp(action->valuestring, "down") == 0 ||
         (strcmp(action->valuestring, "mode") == 0 && cJSON_IsString(targetMode) &&
          (strcmp(targetMode->valuestring, "AUTO") == 0 || strcmp(targetMode->valuestring, "MANUAL") == 0)));
    if ((isPower || isAdjust || isReconcile) && cJSON_IsString(id) && cJSON_IsNumber(expires) && now >= 1700000000 &&
        expires->valuedouble >= 0 && expires->valuedouble <= 9007199254740991.0 &&
        static_cast<double>(static_cast<uint64_t>(expires->valuedouble)) == expires->valuedouble &&
        safeToken(String(id->valuestring), 16, 128)) {
        CloudPowerCommand command = {};
        strlcpy(command.id, id->valuestring, sizeof(command.id));
        command.desiredOn = isReconcile ? cJSON_IsTrue(expected) : (isPower && cJSON_IsTrue(desired));
        if (isPower) command.action = CloudAction::Power;
        else if (isReconcile) command.action = CloudAction::Reconcile;
        else if (strcmp(action->valuestring, "up") == 0) command.action = CloudAction::Up;
        else if (strcmp(action->valuestring, "down") == 0) command.action = CloudAction::Down;
        else command.action = strcmp(targetMode->valuestring, "AUTO") == 0 ? CloudAction::ModeAuto : CloudAction::ModeManual;
        cJSON* expectedV1 = cJSON_GetObjectItemCaseSensitive(root, "expected_v1");
        cJSON* expectedAuto = cJSON_GetObjectItemCaseSensitive(root, "expected_auto");
        if (isAdjust && cJSON_IsNumber(expectedV1) && cJSON_IsBool(expectedAuto) &&
            expectedV1->valuedouble == expectedV1->valueint && expectedV1->valueint > 0 && expectedV1->valueint <= 35) {
            command.expectedAuto = cJSON_IsTrue(expectedAuto);
            command.expectedV1 = uint8_t(expectedV1->valueint);
        }
        command.generation = self->generation_.load();
        command.expiresAt = static_cast<uint64_t>(expires->valuedouble);
        xQueueSend(self->queue_, &command, 0); // Full queue drops, never retries.
    }
    cJSON_Delete(root);
}

bool CloudChannel::take(CloudPowerCommand& command) {
    if (!queue_) return false;
    while (xQueueReceive(queue_, &command, 0) == pdTRUE) {
        if (connected() && command.generation == generation_.load()) return true;
    }
    return false;
}

bool CloudChannel::isCurrent(const CloudPowerCommand& command) const {
    const time_t now = time(nullptr);
    return connected() && command.generation == generation_.load() && now >= 1700000000 &&
           static_cast<uint64_t>(now) <= command.expiresAt;
}

bool CloudChannel::send(const char* data) {
    if (!connected() || !outbox_ || !receipts_) return false;
    Outbound msg = {};
    msg.session = generation();
    msg.created = millis();
    msg.ticket = ++ticket_;
    msg.length = strlen(data);
    if (!msg.length || size_t(msg.length) >= sizeof(msg.data)) return false;
    memcpy(msg.data, data, msg.length);
    if (xQueueSend(outbox_, &msg, 0) != pdTRUE) return false;
    Receipt receipt;
    while (connected() && generation() == msg.session && uint32_t(millis()-msg.created) < 2800u) {
        if (xQueueReceive(receipts_, &receipt, pdMS_TO_TICKS(50)) == pdTRUE &&
            receipt.ticket == msg.ticket) return receipt.ok && generation() == msg.session;
    }
    return false;
}

bool CloudChannel::report(const char* state, bool valid, uint32_t ageMs, uint64_t sequence) {
    if (!state || sequence > 9007199254740991ULL) return false;
    const char* allowed[] = {"OFF", "STARTUP", "WARMING", "WARM WAIT", "PRE-RUN", "RUNNING", "SHUTDOWN", "SHUTTING", "COOLING", "UNKNOWN"};
    bool match = false;
    for (const char* value : allowed) if (strcmp(state, value) == 0) match = true;
    if (!match) return false;
    char buffer[220];
    const int count = snprintf(buffer, sizeof(buffer),
        "{\"type\":\"status\",\"state\":\"%s\",\"radio_valid\":%s,\"radio_age_ms\":%lu,\"radio_seq\":%llu}",
        state, valid ? "true" : "false", static_cast<unsigned long>(ageMs), static_cast<unsigned long long>(sequence));
    return count > 0 && count < static_cast<int>(sizeof(buffer)) && send(buffer);
}

bool CloudChannel::acknowledgeSent(const CloudPowerCommand& command, uint64_t sequence) {
    if (!connected_.load() || command.generation != generation_.load() || !safeToken(String(command.id), 16, 128) || sequence > 9007199254740991ULL) return false;
    char buffer[230];
    const int count = snprintf(buffer, sizeof(buffer),
        "{\"type\":\"command_sent\",\"id\":\"%s\",\"radio_seq\":%llu}",
        command.id, static_cast<unsigned long long>(sequence));
    return count > 0 && count < static_cast<int>(sizeof(buffer)) && send(buffer);
}

bool CloudChannel::reject(const CloudPowerCommand& command) {
    if (!connected_.load() || command.generation != generation_.load() || !safeToken(String(command.id), 16, 128)) return false;
    char buffer[190];
    const int count = snprintf(buffer, sizeof(buffer), "{\"type\":\"command_rejected\",\"id\":\"%s\"}", command.id);
    return count > 0 && count < static_cast<int>(sizeof(buffer)) && send(buffer);
}

bool CloudChannel::reconciled(const CloudPowerCommand& command) {
    if (!connected_.load() || command.generation != generation_.load() || !safeToken(String(command.id), 16, 128)) return false;
    char buffer[190];
    const int count = snprintf(buffer, sizeof(buffer), "{\"type\":\"command_reconciled\",\"id\":\"%s\"}", command.id);
    return count > 0 && count < static_cast<int>(sizeof(buffer)) && send(buffer);
}

bool CloudChannel::otaMessage(const char* type, uint32_t build, uint32_t offset, const char* transfer, const char* failure) {
    char message[192];
    const int n = snprintf(message, sizeof(message),
        "{\"type\":\"%s\",\"build\":%u,\"offset\":%u,\"failure\":\"%s\"%s%s%s}",
        type, unsigned(build), unsigned(offset), failure, *transfer ? ",\"transfer\":\"" : "",
        transfer, *transfer ? "\"" : "");
    return n > 0 && n < int(sizeof(message)) && send(message);
}

bool CloudChannel::reportDetailed(const char* state, bool valid, uint32_t ageMs, uint64_t sequence,
                                  const CloudTelemetry& telemetry) {
    if (!state || sequence > 9007199254740991ULL || !telemetry.mode || !telemetry.version || !telemetry.errorName ||
        !std::isfinite(telemetry.voltage) || !std::isfinite(telemetry.ambient) || !std::isfinite(telemetry.caseTemperature) ||
        !std::isfinite(telemetry.setpoint) || !std::isfinite(telemetry.pump) ||
        (strcmp(telemetry.mode, "AUTO") && strcmp(telemetry.mode, "MANUAL")) ||
        (strcmp(telemetry.version, "V1") && strcmp(telemetry.version, "V2"))) return false;
    const char* states[] = {"OFF", "STARTUP", "WARMING", "WARM WAIT", "PRE-RUN", "RUNNING", "SHUTDOWN", "SHUTTING", "COOLING", "UNKNOWN"};
    bool match = false;
    for (const char* value : states) if (strcmp(state, value) == 0) match = true;
    if (!match) return false;
    size_t errorLength = strlen(telemetry.errorName);
    if (errorLength > 32) return false;
    for (size_t i = 0; i < errorLength; ++i) {
        char c = telemetry.errorName[i];
        if (!((c >= 'A' && c <= 'Z') || c == ' ' || c == '_')) return false;
    }
    char climate[96], radio[288], v1Fields[128], buffer[1024];
    telemetry.v1.json(v1Fields, valid && strcmp(telemetry.version, "V1") == 0);
    telemetry.radio.json(radio, valid);
    telemetry.climate.json(climate);
    const int count = snprintf(buffer, sizeof(buffer),
        "{\"type\":\"status\",\"state\":\"%s\",\"radio_valid\":%s,\"radio_age_ms\":%lu,\"radio_seq\":%llu,"
        "\"voltage\":%.1f,\"ambient\":%.1f,\"case\":%.1f,\"setpoint\":%.1f,\"pump\":%.1f,"
        "\"mode\":\"%s\",\"version\":\"%s\",\"errorName\":\"%s\","
        "%s%s%s\"fw\":{\"version\":\"%s\",\"build\":%u,\"paired\":%s,\"ready\":%s,\"confirmed\":%s,\"resume\":true,\"status_ack\":true,\"live\":true}}",
        state, valid ? "true" : "false", static_cast<unsigned long>(ageMs), static_cast<unsigned long long>(sequence),
        telemetry.voltage, telemetry.ambient, telemetry.caseTemperature, telemetry.setpoint, telemetry.pump,
        telemetry.mode, telemetry.version, telemetry.errorName,
        climate, radio, v1Fields, telemetry.firmware ? telemetry.firmware : "0.0.0", unsigned(telemetry.build),
        telemetry.paired ? "true" : "false", telemetry.ready ? "true" : "false",
        telemetry.confirmed ? "true" : "false");
    return count > 0 && count < static_cast<int>(sizeof(buffer)) && send(buffer);
}
