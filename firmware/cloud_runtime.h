#pragma once

// Experimental bridge into the pinned DieselPilot sketch. Configuration must
// be provisioned separately over a protected channel; there is deliberately no
// local HTTP endpoint accepting cloud keys. Not validated with real hardware.
#include <Preferences.h>
#include <esp_task_wdt.h>
#include <time.h>
#include "cloud_channel.h"
#include "cloud_nvs_store.h"
#include "cloud_adjustment_executor.h"
#include "isrg_root.h"
#include "cloud_pairing_v2.h"

// The pinned Arduino SDK disables task runtime statistics. Sample both
// scheduled tasks at a non-tick interval. The ISR only increments a counter.
// This estimates non-idle task occupancy, not time spent in interrupts.
#include <driver/timer.h>
#include <esp_heap_caps.h>
namespace heater_resources {
static TaskHandle_t idle[2] = {};
static volatile uint32_t buckets[4] = {};
static bool enabled = false;
static uint32_t previous[4] = {}, last = 0, lastLoop = 0, gap = 0;

static bool IRAM_ATTR sample(void*) {
    const unsigned active = (xTaskGetCurrentTaskHandleForCPU(0) != idle[0] ? 1u : 0u) |
                            (xTaskGetCurrentTaskHandleForCPU(1) != idle[1] ? 2u : 0u);
    ++buckets[active];  // single writer, aligned 32-bit reads in loop()
    return false;
}

static void begin() {
    idle[0] = xTaskGetIdleTaskHandleForCPU(0);
    idle[1] = xTaskGetIdleTaskHandleForCPU(1);
    if (!idle[0] || !idle[1]) return;
    timer_config_t cfg = {};
    cfg.divider = 80;
    cfg.counter_dir = TIMER_COUNT_UP;
    cfg.counter_en = TIMER_PAUSE;
    cfg.alarm_en = TIMER_ALARM_EN;
    cfg.auto_reload = TIMER_AUTORELOAD_EN;
    cfg.intr_type = TIMER_INTR_LEVEL;
    const timer_group_t group = TIMER_GROUP_1;
    const timer_idx_t index = TIMER_1;
    if (timer_init(group, index, &cfg) != ESP_OK) return;
    last = millis();
    if (timer_set_counter_value(group, index, 0) == ESP_OK &&
        timer_set_alarm_value(group, index, 3329) == ESP_OK &&
        timer_enable_intr(group, index) == ESP_OK &&
        timer_isr_callback_add(group, index, sample, nullptr, 0) == ESP_OK) {
        if (timer_start(group, index) == ESP_OK) { enabled = true; return; }
        timer_isr_callback_remove(group, index);
    }
    timer_deinit(group, index);
}

static void report(uint32_t now) {
    if (lastLoop && uint32_t(now - lastLoop) > gap) gap = now - lastLoop;
    lastLoop = now;
    const uint32_t duration = now - last;
    if (duration < 2000u) return;
    last = now;
    uint32_t counts[4], n = 0;
    for (unsigned i = 0; i < 4; ++i) {
        const uint32_t next = buckets[i];
        counts[i] = next - previous[i];
        previous[i] = next;
        n += counts[i];
    }
    // Per mille. A missing or severely incomplete sample is never 0% load.
    const bool valid = enabled && n >= duration / 4u && n <= duration / 2u;
    const int core0 = valid ? int(((counts[1]+counts[3])*1000ULL+n/2)/n) : -1;
    const int core1 = valid ? int(((counts[2]+counts[3])*1000ULL+n/2)/n) : -1;
    Serial.printf("[Link] cpu0_permille=%d cpu1_permille=%d n=%u ms=%u free=%u min=%u largest=%u gap=%u stack=%u\n",
        core0, core1, unsigned(n), unsigned(duration), unsigned(ESP.getFreeHeap()),
        unsigned(ESP.getMinFreeHeap()), unsigned(ESP.getMaxAllocHeap()), unsigned(gap),
        unsigned(uxTaskGetStackHighWaterMark(nullptr)));
    gap = 0;
}
}

// Probe only the controller's own gateway in bounded batches. Resume
// after the boot diagnostic only if cloud replies go missing again.
#include <ping/ping_sock.h>
namespace heater_link {
static std::atomic<uint32_t> replies{0}, missed{0}, rtt{0};
static std::atomic<bool> probing{false};
static uint32_t previousGateway = 0;
static void probeGateway(uint32_t now, bool peer) {
    static uint32_t last = 0;
    static bool started = false, bootTest = true;
    if (now >= 900000u) bootTest = false;
    if (probing.load() || (started && uint32_t(now-last) < 5000u) ||
        (!bootTest && peer) || !heater_wifi::connected() || useAP || heater_wifi::busy()) return;
    const IPAddress gateway = WiFi.gatewayIP();
    if (!uint32_t(gateway)) return;
    last = now;
    started = true;
    if (previousGateway != uint32_t(gateway)) {
        previousGateway = uint32_t(gateway);
        replies.store(0);
        missed.store(0);
    }
    esp_ping_config_t options = ESP_PING_DEFAULT_CONFIG();
    options.count = 8;
    options.interval_ms = 5000;
    options.timeout_ms = 1200;
    options.data_size = 16;
    if (!ipaddr_aton(gateway.toString().c_str(), &options.target_addr)) return;
    esp_ping_callbacks_t cb = {};
    cb.on_ping_success = [](esp_ping_handle_t h, void*) {
        uint32_t ms = 0;
        esp_ping_get_profile(h, ESP_PING_PROF_TIMEGAP, &ms, sizeof(ms));
        rtt.store(ms);
        ++replies;
    };
    cb.on_ping_timeout = [](esp_ping_handle_t, void*) { ++missed; };
    cb.on_ping_end = [](esp_ping_handle_t h, void*) {
        esp_ping_delete_session(h);
        probing.store(false);
    };
    esp_ping_handle_t h = nullptr;
    if (esp_ping_new_session(&options, &cb, &h) == ESP_OK) {
        probing.store(true);
        if (esp_ping_start(h) != ESP_OK) {
            esp_ping_delete_session(h);
            probing.store(false);
        }
    }
}
}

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

static void cloudSendPower() {
    // A validated stop during boot verification is the only permitted
    // power command with the OTA lock held. Never replay a command.
    const bool locked = otaLocked;
    if (locked && heaterStatus.state != STATE_RUNNING) return;
    otaLocked = false;
    sendCommand(CMD_POWER);
    otaLocked = locked;
}
static void cloudSendAdjustment(CloudAction action) {
    if (action == CloudAction::Up) sendCommand(CMD_UP);
    else if (action == CloudAction::Down) sendCommand(CMD_DOWN);
    else if (action == CloudAction::ModeAuto || action == CloudAction::ModeManual) sendCommand(CMD_MODE);
}

#include "factory_reset.h"
#include "ota_update.h"
#include "lan_control.h"

static float manualReading() {
    return heaterVersion == "V1" ? v1Readings.level : heaterStatus.pumpFreq / 10.0f;
}
static bool adjustmentMatches(const CloudPowerCommand& command) {
    if (heaterVersion == "V2") return command.expectedV1 == 0;
    const int delta = command.action == CloudAction::Up ? 1 : (command.action == CloudAction::Down ? -1 : 0);
    return v1CanControl(delta) && command.expectedAuto == heaterStatus.autoMode &&
        command.expectedV1 == (heaterStatus.autoMode ? heaterStatus.setpoint : v1Readings.level);
}

static heater_wifi::CloudRecovery cloudRecovery;
static void cloudSetup() {
    // Subscribe after boot-time Wi-Fi setup. A live loop keeps feeding the
    // watchdog regardless of internet availability, including during OTA.
    heater_wifi::watchdog = esp_task_wdt_init(40, true) == ESP_OK &&
        (esp_task_wdt_status(nullptr) == ESP_OK || esp_task_wdt_add(nullptr) == ESP_OK);
    Serial.printf("[Link] watchdog=%d reset=%d\n", int(heater_wifi::watchdog), int(esp_reset_reason()));
    heater_reset::routes();
    heater_lan::routes();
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
        // Existing enrollment remains valid after the database move. Map only
        // our retired origins, never a user-configured third-party server.
        if ((cloudHost == "heater-162-35-229-162.sslip.io" && cloudPort == 10444) ||
            (cloudHost == "162.35.229.162" && cloudPort == 10443)) {
            cloudHost = "heater-45-92-160-227.sslip.io";
            cloudPort = 10444;
        }
        if (cloudHost == "heater-45-92-160-227.sslip.io" && cloudPort == 10444)
            Serial.println("[Link] destination=RU");
    }
    cJSON_Delete(root);
    if (cloudHost.isEmpty() || cloudID.isEmpty() || cloudKey.isEmpty() || !cloudStore.begin()) return;
    cloudConfigured = true;
    configTime(0, 0, "pool.ntp.org", "time.cloudflare.com");
}

static void linkHealth() {
    if (heater_wifi::watchdog) esp_task_wdt_reset();
    heater_resources::report(millis());
    static uint32_t last = 0, previousDrops = 0;
    static bool wifi = false, cloud = false;
    uint32_t now = millis();
    uint32_t drops = heater_wifi::drops.load();
    bool online = heater_wifi::connected();
    bool peer = online && !useAP && cloudChannel.acknowledged();
    heater_wifi::cloudOnline = peer;
    if (cloudConfigured) heater_link::probeGateway(now, peer);
    heater_wifi::silenceMs = cloudStarted ? cloudChannel.silenceMs() : 0;
    if (now - last < 15000u && drops == previousDrops && wifi == online && cloud == peer) return;
    previousDrops = drops;
    wifi = online;
    cloud = peer;
    last = now;
    if (online) {
        wifi_ps_type_t power = WIFI_PS_NONE;
        wifi_bandwidth_t width = WIFI_BW_HT20;
        if (esp_wifi_get_ps(&power) == ESP_OK && esp_wifi_get_bandwidth(WIFI_IF_STA, &width) == ESP_OK)
            Serial.printf("[Link] channel=%d ht20=%d power_save=%d repairs=%u\n",
                WiFi.channel(), int(width == WIFI_BW_HT20), int(power), unsigned(heater_wifi::linkRepairs));
    }
    Serial.printf("[Link] gateway_ok=%u gateway_missed=%u last_ms=%u\n",
        unsigned(heater_link::replies.load()), unsigned(heater_link::missed.load()), unsigned(heater_link::rtt.load()));
    Serial.printf("[Link] t=%u sta=%u ap=%u rssi=%d drops=%u why=%u cloud=%u quiet=%u heap=%u\n",
        unsigned(now/1000), unsigned(online), unsigned(useAP), online ? int(WiFi.RSSI()) : 0,
        unsigned(drops), unsigned(heater_wifi::disconnectReason.load()), unsigned(peer),
        unsigned(heater_wifi::silenceMs/1000), unsigned(ESP.getFreeHeap()));
}

static void cloudTick() {
    heater_reset::expire();
    const bool pairing = cloudPairingActive(); // Also discards an expired setup key.
    static heater_wifi::GatewayRecovery gateway;
    static bool stopping = false;
    const bool station = cloudConfigured && !useAP && heater_wifi::connected();
    static uint32_t lastNTP = 0;
    if (station && time(nullptr) < 1700000000 && uint32_t(millis() - lastNTP) >= 90000u) {
        lastNTP = millis();
        configTime(0, 0, "pool.ntp.org", "time.cloudflare.com");
    }
    const bool canRepair = station && !radioBusy && !heater_wifi::busy() && !heater_ota::active() &&
        !pairing &&
        heater_reset::challenge.isEmpty() && heater_link::previousGateway == uint32_t(WiFi.gatewayIP());
    if (gateway.poll(millis(), canRepair, cloudChannel.acknowledged(),
                     heater_link::replies.load(), heater_link::missed.load())) {
        ++heater_wifi::linkRepairs;
        stopping = cloudStarted;
        const bool accepted = WiFi.reconnect();
        if (!accepted && staSSID.length()) {
            WiFi.disconnect(false, false);
            WiFi.begin(staSSID.c_str(), staPassword.c_str());
        }
        Serial.printf("[WiFi] link_repair=%u accepted=%d\n", unsigned(heater_wifi::linkRepairs), int(accepted));
        if (stopping) cloudChannel.end();
        return;
    }
    if (cloudStarted && (stopping || !station ||
        cloudRecovery.shouldRestart(cloudChannel.silenceMs(), heater_ota::active()))) {
        if (!stopping) Serial.println("[Link] restarting transport");
        stopping = true;
        if (!cloudChannel.end()) return;
        stopping = false;
        cloudStarted = false;
        ++heater_wifi::cloudRestarts;
    }
    if (!station) return;
    if (!cloudStarted) {
        static uint32_t lastAttempt = 0;
        if (lastAttempt && millis() - lastAttempt < 5000u) return;
        lastAttempt = millis();
        if (time(nullptr) < 1700000000) return;
        cloudStarted = cloudChannel.begin(cloudHost, cloudPort, cloudID, cloudKey, ISRG_ROOT_X1);
        if (!cloudStarted) return;
    }
    if (!cloudChannel.connected()) return;
    const uint32_t generation = cloudChannel.generation();
    cloudRecovery.observeSession(generation, radioStateSequence);
    const bool fresh = radioStateValid && cloudRecovery.fresh(generation, radioStateSequence);
    const uint32_t now = millis();
    const uint32_t age = radioStateValid ? static_cast<uint32_t>(now - radioStateUpdate) : 0;
    if (static_cast<uint32_t>(now - cloudLastReport) >= 3000u) {
        cloudLastReport = now;
        CloudTelemetry telemetry = {heaterStatus.voltage / 10.0f, static_cast<float>(heaterStatus.ambientTemp),
            static_cast<float>(heaterStatus.caseTemp), static_cast<float>(heaterStatus.setpoint),
            heaterStatus.pumpFreq / 10.0f, heaterStatus.autoMode ? "AUTO" : "MANUAL",
            heaterVersion.c_str(), getErrorName(heaterStatus.errorCode),
            HEATER_VERSION, HEATER_BUILD, heaterPaired, heater_ota::ready(), !heater_ota::trial,
            controllerSensor.current(now), radioSnapshot(), v1Readings.snapshot(now)};
        if (cloudChannel.reportDetailed(getStateName(heaterStatus.state), fresh, age, radioStateSequence, telemetry)) {
            cloudExecutor.observed(fresh, age, cloudHeaterState(), radioStateSequence);
            cloudAdjustment.observed(fresh && (heaterVersion == "V2" || v1CanControl(0)), age, radioStateSequence,
                                     heaterStatus.autoMode, heaterStatus.setpoint, manualReading());
            cloudAdjustment.retire(fresh && age < 30000u && cloudHeaterState() != heater_remote::HeaterState::Transitional,
                                   radioStateSequence);
        }
    }
    CloudPowerCommand command;
    if (!cloudChannel.take(command)) return;
    // Only an explicit, fresh stop can interrupt a running-heater transfer.
    // The usual deduplication and power state checks still run below.
    const bool stop = command.action == CloudAction::Power && !command.desiredOn &&
                      fresh && age < 10000u && heaterStatus.state == STATE_RUNNING &&
                      command.generation == generation && cloudChannel.isCurrent(command);
    if (stop && heater_ota::handle && heater_ota::live) {
        heater_ota::fail("stopped");
        otaLocked = false;
    }
    if ((heater_ota::active() && !(stop && heater_ota::trial)) || command.generation != generation || !fresh ||
        radioBusy || radioSpiTimeout || (!stop && heater_lan::busy())) {
        cloudChannel.reject(command);
        return;
    }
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
                                       adjustmentMatches(command), heaterStatus.autoMode, heaterStatus.setpoint,
                                       manualReading(), cloudSendAdjustment)) {
        if (cloudChannel.acknowledgeSent(command, baseline)) cloudAdjustment.acknowledged(command.id);
    } else cloudChannel.reject(command);
}
