#pragma once

// Transport only. Do not connect this module to a heater until protected
// provisioning, persistent command deduplication and RF confirmation exist.
#include <Arduino.h>
#include <atomic>
#include <esp_transport_ws.h>
#include "sht31.h"
#include "radio_snapshot.h"
#include "v1_telemetry.h"
#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>
#include "cloud_frame_assembler.h"
#include "ota_frame.h"

enum class CloudAction : uint8_t { Power, Up, Down, ModeAuto, ModeManual, Reconcile };

struct CloudPowerCommand {
    char id[129];
    CloudAction action;
    bool desiredOn;
    bool expectedAuto;
    uint8_t expectedV1;
    uint32_t generation;
    uint64_t expiresAt;
};

struct CloudTelemetry {
    float voltage;
    float ambient;
    float caseTemperature;
    float setpoint;
    float pump;
    const char* mode;
    const char* version;
    const char* errorName;
    const char* firmware;
    uint32_t build;
    bool paired;
    bool ready;
    bool confirmed;
    heater_climate::Sample climate;
    radio_policy::Snapshot radio;
    heater_v1::Snapshot v1;
};

struct OtaStart {
    uint32_t generation;
    char text[512];
};

class CloudChannel {
public:
    OtaFrame block;
    uint32_t generation() const { return generation_.load(); }
    bool offer(OtaStart& result) {
        if (!offered_.load()) return false;
        result = start_;
        offered_.store(false);
        return connected() && result.generation == generation();
    }
    bool otaMessage(const char* type, uint32_t build, uint32_t offset, const char* transfer, const char* failure = "");
    bool connected() const { return !stopping_.load() && connected_.load() && silenceMs() < 30000u; }
    uint32_t silenceMs() const {
        const uint32_t last = lastInbound_.load();
        return uint32_t(millis() - last);
    }
    bool acknowledged() const {
        const uint32_t received = lastAck_.load();
        return connected() && ackGeneration_.load() == generation() && uint32_t(millis() - received) < 20000u;
    }
    bool end();
    bool begin(const String& host, uint16_t port, const String& deviceID, const String& deviceKey, const char* trustedRoot);
    bool take(CloudPowerCommand& command);
    bool isCurrent(const CloudPowerCommand& command) const;
    bool report(const char* state, bool valid, uint32_t ageMs, uint64_t radioSequence);
    bool reportDetailed(const char* state, bool valid, uint32_t ageMs, uint64_t radioSequence,
                        const CloudTelemetry& telemetry);
    bool acknowledgeSent(const CloudPowerCommand& command, uint64_t radioSequence);
    bool reject(const CloudPowerCommand& command);
    bool reconciled(const CloudPowerCommand& command);

private:
    static void worker(void* context);
    void communicate(esp_transport_handle_t ws);
    bool receive(esp_transport_handle_t ws, uint32_t session);
    void parse();
    static bool safeToken(const String& value, size_t minimum, size_t maximum);
    bool send(const char* data);
    struct Outbound {
        uint32_t session, ticket, created;
        int length;
        char data[1024];
    };
    struct Receipt { uint32_t ticket; bool ok; };
    QueueHandle_t outbox_ = nullptr, receipts_ = nullptr;
    std::atomic<bool> running_{false}, stopping_{false};
    uint32_t ticket_ = 0;
    String host_, path_;
    uint16_t port_ = 0;
    const char* trust_ = nullptr;
    String headers_;
    QueueHandle_t queue_ = nullptr;
    std::atomic<uint32_t> generation_{0};
    std::atomic<bool> connected_{false};
    std::atomic<uint32_t> lastInbound_{0};
    std::atomic<uint32_t> lastAck_{0}, ackGeneration_{0};
    CloudFrameAssembler frames_;
    std::atomic<bool> offered_{false};
    OtaStart start_{};
};
