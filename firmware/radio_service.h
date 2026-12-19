#pragma once
#include "v1_pages.h"
// Included after the DieselPilot radio drivers. All SPI and NVS work is
// serialized by the Arduino loop. There is never a second RF task.
namespace heater_radio {
using namespace radio_policy;
static heater_v1::Pages v1Pages;
static Chip chip = Chip::Unknown;
static uint8_t revision = 0;
static uint32_t lastProbe = 0, lastFifo = 0, lastPoll = 0, lastProfile = 0;
static bool activeV1 = false;
static Search search;
static Profile mode = Profile::Auto;
static String ticket;
static const char* result = "idle";
static Binding candidate = {};
static uint32_t pendingSince = 0, lastQuery = 0, lastSend = 0;
static unsigned sent = 0;

static void probe() {
    const uint8_t part = cc1101_readReg(0xF0);
    const uint8_t ver = cc1101_readReg(0xF1);
    const uint8_t again = cc1101_readReg(0xF1);
    const uint8_t high = cc1101_readReg(0x84);
    const uint8_t low = cc1101_readReg(0x85);
    chip = radio_policy::probe(radioSpiTimeout, part, ver, again, high, low, activeV1);
    revision = ver;
    lastProbe = millis();
    if (chip != Chip::Ready) radioStateValid = false;
}
static void listen() {
    cc1101_strobe(0x36);
    cc1101_strobe(0x3A);
    cc1101_strobe(0x34);
}
static void configure(bool v1, uint32_t frequency = 0) {
    v1Pages.clear();
    activeV1 = v1;
    radioSpiTimeout = false;
    if (v1) cc1101_init_V1(); else cc1101_init();
    if (frequency) cc1101_setFrequency(frequency);
    listen();
    probe();
    lastProfile = millis();
}
static void install(const Binding& binding) {
    heaterVersion = binding.version == 1 ? "V1" : "V2";
    heaterAddress = binding.version == 1 ? 1 : binding.address;
    if (binding.version == 1) {
        for (int i = 0; i < 3; ++i) myAddrV1[i] = uint8_t(binding.address >> (16 - 8*i));
    }
    heaterPaired = true;
    customFrequency = 0;
}
static void boot() {
    // Legacy preferences are read by setup(). New pairings are one atomic
    // preferences record. Interrupted searches leave the old record intact.
    Binding binding = {};
    if (prefs.isKey("radioLink") && prefs.getBytes("radioLink", &binding, sizeof(binding)) == sizeof(binding)
        && binding.valid()) install(binding);
    configure(heaterVersion == "V1", customFrequency);
}
static void finish(const char* reason) {
    radioBusy = false;
    result = reason;
    if (strcmp(reason, "paired") != 0) {
        radioStateValid = false;
        configure(heaterVersion == "V1", customFrequency);
    }
    lastPoll = millis();
}
static bool commit() {
    if (!candidate.valid() || prefs.putBytes("radioLink", &candidate, sizeof(candidate)) != sizeof(candidate)) {
        finish("storage");
        return false;
    }
    install(candidate);
    heaterStatus = {};
    finish("paired");
    return true;
}
static void reply(const char* phase, int code = 200) {
    String json = String("{\"phase\":\"") + phase + "\",\"protocol\":\"" + (activeV1 ? "V1" : "V2") + "\"}";
    server.sendHeader("Cache-Control", "no-store");
    server.send(code, "application/json", json);
}
static void start() {
    const String requested = server.arg("version");
    const String id = server.arg("attempt");
    if (id.length() != 32 || (requested != "AUTO" && requested != "V1" && requested != "V2")) {
        reply("invalid", 400); return;
    }
    for (unsigned i = 0; i < 32; ++i) {
        const char c = id[i];
        if (!(('0' <= c && c <= '9') || ('A' <= c && c <= 'F') || ('a' <= c && c <= 'f'))) {
            reply("invalid", 400); return;
        }
    }
    if (server.arg("module") != heater_reset::module()) { reply("different_module"); return; }
    if (ticket == id) { reply(result); return; }
    if (radioBusy || heater_wifi::busy() || !heater_reset::challenge.isEmpty() ||
        otaLocked || cloudPairingActive() || heater_ota::trial || heater_reset::commandPending()) { reply("busy"); return; }
    if (heaterPaired && heaterStatus.state != STATE_OFF) { reply("running"); return; }
    if (chip != Chip::Ready) configure(heaterVersion == "V1", customFrequency);
    else probe();
    if (chip != Chip::Ready) { reply(health(chip)); return; }
    mode = requested == "AUTO" ? Profile::Auto : requested == "V1" ? Profile::V1 : Profile::V2;
    ticket = id;
    radioStateValid = false;
    radioBusy = true;
    sent = 0;
    candidate = {};
    search.begin(mode, millis());
    configure(search.v1);
    if (chip != Chip::Ready) {
        const char* error = health(chip);
        finish(error); reply(error); return;
    }
    result = "listening";
    if (mode == Profile::V1) {
        // V1 enrollment transmits only after explicitly choosing V1.
        uint32_t idV1 = 0;
        for (unsigned i = 0; i < 3; ++i) idV1 = (idV1 << 8) | (esp_random() % 253u + 1u);
        candidate = {1, idV1};
        result = "confirming";
        pendingSince = millis();
        lastSend = pendingSince - 100;
        lastQuery = pendingSince;
    }
    reply(result, 202);
}
static void status() {
    if (!ticket.length() || server.arg("attempt") != ticket) { reply("unknown_attempt"); return; }
    reply(result);
}
static void cancel() {
    if (radioBusy && ticket.length() && server.arg("attempt") == ticket) finish("cancelled");
    status();
}
static void routes() {
    server.on("/api/v1/radio/pair", HTTP_POST, start);
    server.on("/api/v1/radio/pair", HTTP_GET, status);
    server.on("/api/v1/radio/cancel", HTTP_POST, cancel);
}

static int readFrame(uint8_t (&data)[32], uint32_t now) {
    if (!elapsed(now, lastFifo, 8)) return 0;
    lastFifo = now;
    const uint8_t n = cc1101_readReg(0xFB);
    if (!n || radioSpiTimeout || n != cc1101_readReg(0xFB)) return 0;
    // Wait for the entire packet. A partial RX FIFO is not a signal sample.
    const bool overflow = (n & 0x80) != 0;
    const bool ready = activeV1 ? n >= 12 : n >= 26;
    if (!overflow && !ready && !elapsed(now, lastProfile, 160)) return 0;
    static uint32_t partialSince = 0;
    static uint8_t partial = 0;
    if (!overflow && !ready && n != partial) { partialSince = now; partial = n; return 0; }
    if (!overflow && !ready && !elapsed(now, partialSince, 65)) return 0;
    partial = 0;
    if (overflow || (activeV1 ? n < 10 : (n < 23 || n > 26))) {
        if (radioBusy) search.invalid = true;
        listen(); return 0;
    }
    const unsigned count = activeV1 && n >= 12 ? 12 : n;
    for (unsigned i = 0; i < count; ++i) data[i] = cc1101_readReg(0xBF);
    listen();
    if (radioSpiTimeout) return 0;
    if (!activeV1) {
        const uint16_t checksum = uint16_t(data[21] << 8) | data[22];
        if (!validV2(data, count, crc16_modbus(data, 21) == checksum)) {
            if (radioBusy) search.invalid = true;
            return 0;
        }
    }
    return count;
}

static void accept(uint8_t* data, int n) {
    const uint32_t id = address(data, activeV1);
    if (activeV1) {
        if (!radioBusy && heaterPaired) v1Pages.observe(data, n, myAddrV1, millis());
        if (!stateV1(data, n)) {
            if (radioBusy) search.invalid = true;
            else if (heaterPaired && radioStateValid && (n == 10 || n == 12) &&
                     memcmp(data + 2, myAddrV1, 3) == 0 &&
                     measurementV1(data[5], data[6]) != V1Measurement::None) {
                decodePacket_V1(data);
            }
            return;
        }
        if (radioBusy) {
            if (mode == Profile::Auto) { search.observeV1(id, millis()); return; }
            if (id != candidate.address || sent < 20 || !commit()) return;
        }
        if (!heaterPaired || memcmp(data+2, myAddrV1, 3) != 0) return;
        decodePacket_V1(data);
    } else {
        if (radioBusy) {
            if (data[1] == 0xAA) {
                if (!candidate.valid()) {
                    candidate = {2, id};
                    pendingSince = millis();
                    lastQuery = pendingSince - 3000u;
                    result = "confirming";
                } else if (id != candidate.address) finish("ambiguous");
                return;
            }
            if (!candidate.valid()) { search.sawStatus = true; return; }
            if (id != candidate.address) { finish("ambiguous"); return; }
            if (!sent || !commit()) return;
        }
        if (data[1] != 0 || !heaterPaired || id != heaterAddress) return;
        heaterStatus.state = data[6];
        heaterStatus.power = data[7];
        heaterStatus.errorCode = data[7];
        heaterStatus.voltage = (uint16_t(data[8]) << 8) | data[9];
        heaterStatus.ambientTemp = int8_t(data[10]);
        heaterStatus.caseTemp = data[12];
        heaterStatus.setpoint = int8_t(data[13]);
        heaterStatus.autoMode = (data[14] == 0x32);
        heaterStatus.pumpFreq = data[15];
        heaterStatus.lastUpdate = radioStateUpdate = millis();
        ++radioStateSequence;
        radioStateValid = true;
        addErrorToHistory(heaterStatus.errorCode);
    }
    heaterStatus.rssi = rssi(data, n, activeV1);
    if (mqttEnabled && mqtt.connected()) publishMQTT();
}
static void tick() {
    uint32_t now = millis();
    if (radioSpiTimeout) { chip = Chip::Timeout; radioStateValid = false; }
    if (chip != Chip::Ready) {
        if (radioBusy) finish(health(chip));
        else if (!otaLocked && elapsed(now, lastProbe, 15000)) configure(heaterVersion == "V1", customFrequency);
        return;
    }
    if (elapsed(now, lastProbe, 5000)) {
        probe();
        if (chip != Chip::Ready) return;
    }
    v1Pages.expire(now);
    if (!radioBusy && !heaterPaired) return;
    if (radioBusy && (otaLocked || heater_wifi::busy())) { finish("busy"); return; }
    if (radioBusy && (candidate.valid() ? elapsed(now, pendingSince, 18000) : search.expired(now))) {
        finish(candidate.valid() ? "no_reply" : search.reason()); return;
    }
    uint8_t data[32] = {};
    int n = readFrame(data, now);
    if (n) { accept(data, n); now = millis(); }
    if (radioSpiTimeout || chip != Chip::Ready) return;
    if (!radioBusy) {
        if (activeV1) {
            if (otaLocked || !radioStateValid || !autoMenuV1) {
                if (elapsed(now, lastPoll, 3000)) {
                    lastPoll = now;
                    sendFrame_V1(0x29, 0, 0, 0);
                }
            } else updateHeaterStatus_V1();
        }
        else if (elapsed(now, lastPoll, 3000)) {
            lastPoll = now;
            sendCommand(CMD_WAKEUP);
            listen();
        }
        return;
    }
    if (!candidate.valid()) {
        if (search.changeBand(now)) configure(search.v1);
        return;
    }
    if (activeV1 && sent < 20) {
        if (elapsed(now, lastSend, 85)) {
            sendV1Candidate(candidate.address, 0x21);
            lastSend = millis(); ++sent;
        }
    } else if (elapsed(now, lastQuery, 3000)) {
        lastQuery = now;
        if (activeV1) sendV1Candidate(candidate.address, 0x29);
        else { sendV2(candidate.address, CMD_WAKEUP); listen(); }
        ++sent;
    }
}
}
