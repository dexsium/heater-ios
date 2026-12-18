#pragma once

// Experimental bridge into the pinned DieselPilot sketch. Configuration must
// be provisioned separately over a protected channel; there is deliberately no
// local HTTP endpoint accepting cloud keys. Not validated with real hardware.
#include <Preferences.h>
#include <time.h>
#include "cloud_channel.h"
#include "cloud_nvs_store.h"
#include "cloud_adjustment_executor.h"
#include "isrg_root.h"
#include "cloud_pairing_v2.h"

static CloudChannel cloudChannel;
static NvsRemoteCommandStore cloudStore;
static RemotePowerExecutor cloudExecutor(cloudStore);
static RemoteAdjustmentExecutor cloudAdjustment(cloudStore);
static String cloudHost, cloudID, cloudKey;
static uint16_t cloudPort = 443;
static bool cloudConfigured = false;
static bool cloudStarted = false;
static uint32_t cloudLastReport = 0;
extern uint64_t radioStateSequence;

static heater_remote::HeaterState cloudHeaterState() {
    if (heaterStatus.state == STATE_OFF) return heater_remote::HeaterState::Off;
    if (heaterStatus.state == STATE_RUNNING) return heater_remote::HeaterState::Running;
    return heater_remote::HeaterState::Transitional;
}

static void cloudSendPower() { sendCommand(CMD_POWER); }
static void cloudSendAdjustment(CloudAction action) {
    if (action == CloudAction::Up) sendCommand(CMD_UP);
    else if (action == CloudAction::Down) sendCommand(CMD_DOWN);
    else if (action == CloudAction::ModeAuto || action == CloudAction::ModeManual) sendCommand(CMD_MODE);
}

#include "factory_reset.h"
#include "ota_update.h"

static void cloudSetup() {
    heater_reset::routes();
    cloudProvisionRoutes();
    Preferences config;
    if (!config.begin("heater-cloudcfg", true)) return;
    String saved = config.getString("config", "");
    config.end();
    cJSON* root = cJSON_Parse(saved.c_str());
    cJSON* host = root ? cJSON_GetObjectItemCaseSensitive(root, "host") : nullptr;
    cJSON* port = root ? cJSON_GetObjectItemCaseSensitive(root, "port") : nullptr;
    cJSON* id = root ? cJSON_GetObjectItemCaseSensitive(root, "device_id") : nullptr;
    cJSON* key = root ? cJSON_GetObjectItemCaseSensitive(root, "device_key") : nullptr;
    if (cJSON_IsString(host) && cloudSafeField(host->valuestring, 1, 253, true) &&
        cJSON_IsNumber(port) && port->valuedouble >= 1 && port->valuedouble <= 65535 &&
        port->valuedouble == static_cast<int>(port->valuedouble) &&
        cJSON_IsString(id) && cloudSafeField(id->valuestring, 16, 128, false) &&
        cJSON_IsString(key) && cloudSafeField(key->valuestring, 43, 128, false)) {
        cloudHost = host->valuestring;
        cloudID = id->valuestring;
        cloudKey = key->valuestring;
        cloudPort = static_cast<uint16_t>(port->valueint);
    }
    cJSON_Delete(root);
    if (cloudHost.isEmpty() || cloudID.isEmpty() || cloudKey.isEmpty() || !cloudStore.begin()) return;
    cloudConfigured = true;
    configTime(0, 0, "pool.ntp.org", "time.cloudflare.com");
}

static void cloudTick() {
    heater_reset::expire();
    heater_wifi::cloudOnline = cloudChannel.connected();
    cloudPairingActive(); // Discard any expired ephemeral setup key, even before configuration.
    if (!cloudConfigured || useAP || WiFi.status() != WL_CONNECTED) return;
    if (!cloudStarted) {
        if (time(nullptr) < 1700000000) return;
        cloudStarted = cloudChannel.begin(cloudHost, cloudPort, cloudID, cloudKey, ISRG_ROOT_X1);
        if (!cloudStarted) return;
    }
    const uint32_t now = millis();
    const uint32_t age = radioStateValid ? static_cast<uint32_t>(now - radioStateUpdate) : 0;
    if (static_cast<uint32_t>(now - cloudLastReport) >= 3000u) {
        cloudLastReport = now;
        CloudTelemetry telemetry = {heaterStatus.voltage / 10.0f, static_cast<float>(heaterStatus.ambientTemp),
            static_cast<float>(heaterStatus.caseTemp), static_cast<float>(heaterStatus.setpoint),
            heaterStatus.pumpFreq / 10.0f, heaterStatus.autoMode ? "AUTO" : "MANUAL",
            heaterVersion.c_str(), getErrorName(heaterStatus.errorCode),
            HEATER_VERSION, HEATER_BUILD, heaterPaired, !heater_ota::active() && heater_ota::safe(), !heater_ota::trial};
        if (cloudChannel.reportDetailed(getStateName(heaterStatus.state), radioStateValid, age, radioStateSequence, telemetry)) {
            cloudExecutor.observed(radioStateValid, age, cloudHeaterState(), radioStateSequence);
            cloudAdjustment.observed(radioStateValid, age, radioStateSequence, heaterStatus.autoMode,
                                     heaterStatus.setpoint, heaterStatus.pumpFreq / 10.0f);
        }
    }
    CloudPowerCommand command;
    if (!cloudChannel.take(command)) return;
    if (heater_ota::active()) { cloudChannel.reject(command); return; }
    const uint64_t baseline = radioStateSequence;
    if (command.action == CloudAction::Reconcile) {
        const auto state = cloudHeaterState();
        const bool matches = command.desiredOn ? state == heater_remote::HeaterState::Running : state == heater_remote::HeaterState::Off;
        if (cloudChannel.isCurrent(command) && heaterPaired && radioStateValid && age < 30000u && matches &&
            cloudStore.reconcile(command.id)) cloudChannel.reconciled(command);
        else cloudChannel.reject(command);
        return;
    }
    if (command.action == CloudAction::Power) {
        if (cloudExecutor.attempt(command.id, command.desiredOn, command.expiresAt, static_cast<uint64_t>(time(nullptr)),
                                  cloudChannel.isCurrent(command), heaterPaired, radioStateValid, age,
                                  cloudHeaterState(), baseline, cloudSendPower)) {
            if (cloudChannel.acknowledgeSent(command, baseline)) cloudExecutor.acknowledged(command.id);
        } else cloudChannel.reject(command);
    } else if (cloudAdjustment.attempt(command, static_cast<uint64_t>(time(nullptr)), cloudChannel.isCurrent(command),
                                       heaterPaired, radioStateValid, age, cloudHeaterState(), baseline,
                                       heaterVersion == "V2", heaterStatus.autoMode, heaterStatus.setpoint,
                                       heaterStatus.pumpFreq / 10.0f, cloudSendAdjustment)) {
        if (cloudChannel.acknowledgeSent(command, baseline)) cloudAdjustment.acknowledged(command.id);
    } else cloudChannel.reject(command);
}
