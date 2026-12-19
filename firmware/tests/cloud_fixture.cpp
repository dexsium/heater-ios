#include <Arduino.h>
#include "cloud_channel.h"
#include "cloud_nvs_store.h"

// Compile/link fixture only. Do not flash this program to a heater controller.
CloudChannel channel;
CloudPowerCommand command;
NvsRemoteCommandStore store;
RemotePowerExecutor executor(store);
void fakeRF() {}
void setup() {
    store.begin();
    channel.begin("example.com", 443, "abcdefghijklmnop", "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ", "certificate");
}
void loop() {
    channel.report("OFF", true, 0, 1);
    CloudTelemetry data = {12.6f, 9.0f, 20.0f, 22.0f, 1.0f, "AUTO", "V2", "NORMAL", "1.5.0", 4, false, true, true, {22.5f, 55.0f, 20, true}, {}, {}};
    channel.reportDetailed("OFF", true, 0, 1, data);
    if (channel.take(command) && executor.attempt(command.id, command.desiredOn, command.expiresAt,
        1800000000, true, true, true, 0, heater_remote::HeaterState::Off, 1, fakeRF)) {
        if (channel.acknowledgeSent(command, 1)) executor.acknowledged(command.id);
    }
}
