#include "cloud_channel.h"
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
    if (client_ || !trustedRoot || !*trustedRoot || time(nullptr) < 1700000000 ||
        !safeToken(deviceID, 16, 128) || !safeToken(deviceKey, 43, 128) || !port || host.length() == 0 || host.length() > 253)
        return false;
    for (size_t i = 0; i < host.length(); ++i) {
        const char c = host[i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '-' || c == '.')) return false;
    }
    uri_ = "wss://" + host + ":" + String(port) + "/v1/device-channel/" + deviceID;
    headers_ = "Authorization: Bearer " + deviceKey + "\r\n";
    queue_ = xQueueCreate(4, sizeof(CloudPowerCommand));
    if (!queue_) return false;
    esp_websocket_client_config_t config = {};
    config.uri = uri_.c_str();
    config.headers = headers_.c_str();
    config.cert_pem = trustedRoot;
    config.skip_cert_common_name_check = false;
    // The default WebSocket stack overflowed during the TLS handshake on ESP32.
    config.task_stack = 16 * 1024;
    config.buffer_size = 512;
    config.keep_alive_enable = true;
    config.keep_alive_idle = 10;
    config.keep_alive_interval = 5;
    config.keep_alive_count = 3;
    config.ping_interval_sec = 8;
    config.pingpong_timeout_sec = 25;
    lastInbound_.store(millis());
    client_ = esp_websocket_client_init(&config);
    if (!client_) { vQueueDelete(queue_); queue_ = nullptr; return false; }
    if (esp_websocket_register_events(client_, WEBSOCKET_EVENT_ANY, &CloudChannel::event, this) != ESP_OK ||
        esp_websocket_client_start(client_) != ESP_OK) {
        esp_websocket_client_destroy(client_); client_ = nullptr;
        vQueueDelete(queue_); queue_ = nullptr;
        return false;
    }
    return true;
}

// Only the loop task calls end(). Join the transport before releasing its
// queue. No command or partial packet may cross the session boundary.
void CloudChannel::end() {
    if (!client_) return;
    esp_websocket_client_destroy(client_);
    client_ = nullptr;
    connected_.store(false);
    generation_.fetch_add(1);
    offered_.store(false);
    frames_.reset();
    if (block.available()) block.release();
    if (queue_) { vQueueDelete(queue_); queue_ = nullptr; }
}

void CloudChannel::event(void* arg, esp_event_base_t, int32_t eventID, void* eventData) {
    auto* self = static_cast<CloudChannel*>(arg);
    if (eventID == WEBSOCKET_EVENT_CONNECTED) {
        self->frames_.reset();
        self->generation_.fetch_add(1);
        self->lastInbound_.store(millis());
        self->connected_.store(true);
        return;
    }
    if (eventID == WEBSOCKET_EVENT_DISCONNECTED || eventID == WEBSOCKET_EVENT_CLOSED || eventID == WEBSOCKET_EVENT_ERROR) {
        self->frames_.reset();
        self->connected_.store(false);
        self->generation_.fetch_add(1);
        return;
    }
    if (eventID != WEBSOCKET_EVENT_DATA || !self->connected_.load()) return;
    auto* data = static_cast<esp_websocket_event_data_t*>(eventData);
    // Incoming data, including an empty PONG, proves the peer can reply.
    // Outgoing telemetry alone must never reset the receive deadline.
    self->lastInbound_.store(millis());
    if (data->op_code == 9 || data->op_code == 10) return;
    if (data->op_code == 2 || (data->op_code == 0 && data->payload_len > 511)) {
        self->block.feed(self->generation(), data->payload_offset, data->payload_len,
                         data->data_ptr, data->data_len);
        return;
    }
    if (data->payload_offset < 0 || data->payload_len < 0 || data->data_len < 0 ||
        !self->frames_.feed(data->op_code, static_cast<size_t>(data->payload_offset),
                            static_cast<size_t>(data->payload_len), data->data_ptr,
                            static_cast<size_t>(data->data_len))) return;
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
    if (!connected_.load() || !client_) return false;
    const size_t length = strlen(data);
    return esp_websocket_client_send_text(client_, data, length, pdMS_TO_TICKS(100)) == static_cast<int>(length);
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
    return connected() && client_ && n > 0 && n < int(sizeof(message)) &&
           esp_websocket_client_send_text(client_, message, n, pdMS_TO_TICKS(2500)) == n;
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
    char buffer[500];
    const int count = snprintf(buffer, sizeof(buffer),
        "{\"type\":\"status\",\"state\":\"%s\",\"radio_valid\":%s,\"radio_age_ms\":%lu,\"radio_seq\":%llu,"
        "\"voltage\":%.1f,\"ambient\":%.1f,\"case\":%.1f,\"setpoint\":%.1f,\"pump\":%.1f,"
        "\"mode\":\"%s\",\"version\":\"%s\",\"errorName\":\"%s\","
        "\"fw\":{\"version\":\"%s\",\"build\":%u,\"paired\":%s,\"ready\":%s,\"confirmed\":%s,\"resume\":true,\"status_ack\":true}}",
        state, valid ? "true" : "false", static_cast<unsigned long>(ageMs), static_cast<unsigned long long>(sequence),
        telemetry.voltage, telemetry.ambient, telemetry.caseTemperature, telemetry.setpoint, telemetry.pump,
        telemetry.mode, telemetry.version, telemetry.errorName,
        telemetry.firmware ? telemetry.firmware : "0.0.0", unsigned(telemetry.build),
        telemetry.paired ? "true" : "false", telemetry.ready ? "true" : "false",
        telemetry.confirmed ? "true" : "false");
    return count > 0 && count < static_cast<int>(sizeof(buffer)) && send(buffer);
}
