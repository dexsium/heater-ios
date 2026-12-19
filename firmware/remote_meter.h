#pragma once
#include "meter_policy.h"

// Runs on the same loop as heater_radio. During a measurement the normal
// packet handler is suspended and the radio is never strobed into TX.
namespace heater_meter {
using namespace meter_policy;
static bool active = false;
static Meter meter;
static String ticket;
static Result result = {"idle", -1};
static uint32_t started = 0, tunedAt = 0;
static unsigned channel = 0, sweeps = 0;

static void tune() {
    cc1101_strobe(0x36); // SIDLE
    const uint32_t f = word(channel);
    cc1101_writeReg(0x0D, uint8_t(f >> 16));
    cc1101_writeReg(0x0E, uint8_t(f >> 8));
    cc1101_writeReg(0x0F, uint8_t(f));
    cc1101_strobe(0x34); // SRX, FS_AUTOCAL on IDLE -> RX
    tunedAt = micros();
}
static void finish(Result outcome) {
    active = false;
    result = outcome;
    heater_radio::configure(heaterVersion == "V1", customFrequency);
    if (heater_radio::chip != radio_policy::Chip::Ready) result = {"chip", -1};
    radioBusy = false;
}
static void tick() {
    const uint32_t ms = millis() - started;
    if (radioSpiTimeout) { finish({"chip", -1}); return; }
    if (ms >= totalMs) { finish(meter.finish()); return; }
    const uint32_t dwell = micros() - tunedAt;
    if (dwell < 3000u) return;
    if ((cc1101_readReg(0xF5) & 31) == 0x0D) {
        const int power = dbm(cc1101_readReg(0xF4));
        if (!radioSpiTimeout) meter.sample(channel, ms, power);
    } else if (dwell < 10000u) return;
    if (++channel == bins) { channel = 0; ++sweeps; }
    tune();
}
static void status() {
    if (!ticket.length() || server.arg("attempt") != ticket) {
        heater_radio::reply("unknown_attempt"); return;
    }
    const uint32_t ms = millis() - started;
    const bool quiet = active && ms < quietMs;
    const uint32_t end = quiet ? quietMs : totalMs;
    const char* phase = active ? (quiet ? "quiet" : "listen") : result.phase;
    const unsigned seconds = active && ms < end ? (end - ms + 999u) / 1000u : 0;
    char data[220], reading[115] = {};
    if (result.index >= 0) {
        const Bin& b = meter.channels[result.index];
        snprintf(reading, sizeof(reading), ",\"khz\":%u,\"peak\":%d,\"floor\":%d,\"bursts\":%u",
                 unsigned(khz(result.index)), b.peak, b.floor, b.bursts);
    }
    snprintf(data, sizeof(data), "{\"phase\":\"%s\",\"seconds\":%u,\"sweeps\":%u%s}",
             phase, seconds, sweeps, reading);
    server.sendHeader("Cache-Control", "no-store");
    server.send(200, "application/json", data);
}
static void start() {
    const String id = server.arg("attempt");
    if (id.length() != 32 || strspn(id.c_str(), "0123456789abcdefABCDEF") != 32) {
        heater_radio::reply("invalid", 400); return;
    }
    if (server.arg("module") != heater_reset::module()) { heater_radio::reply("different_module"); return; }
    if (id == ticket) { status(); return; }
    if (heaterPaired) { heater_radio::reply("paired"); return; }
    if (radioBusy || heater_wifi::busy() || !heater_reset::challenge.isEmpty() ||
        otaLocked || cloudPairingActive() || heater_ota::trial || heater_reset::commandPending()) {
        heater_radio::reply("busy"); return;
    }
    heater_radio::configure(false);
    if (heater_radio::chip != radio_policy::Chip::Ready) {
        heater_radio::configure(heaterVersion == "V1", customFrequency);
        heater_radio::reply("chip"); return;
    }
    ticket = id;
    heater_radio::ticket = "";
    radioBusy = true;
    active = true;
    radioStateValid = false;
    for (auto& b : meter.channels) b = Bin{};
    channel = sweeps = 0;
    result = {"idle", -1};
    cc1101_strobe(0x36);
    cc1101_strobe(0x3A);       // Flush any previous RX data.
    cc1101_writeReg(0x08, 0x30); // Async RX, no packet FIFO
    cc1101_writeReg(0x10, 0xD8); // 81 kHz filter
    cc1101_writeReg(0x12, 0x00); // No sync detection, continuous RSSI
    cc1101_writeReg(0x19, 0x14); // No frequency offset compensation
    started = millis();
    tune();
    status();
}
static void stop() {
    if (active && ticket.length() && server.arg("attempt") == ticket) finish({"cancelled", -1});
    status();
}
static void routes() {
    server.on("/api/v1/radio/meter", HTTP_POST, start);
    server.on("/api/v1/radio/meter", HTTP_GET, status);
    server.on("/api/v1/radio/meter/stop", HTTP_POST, stop);
}
}
