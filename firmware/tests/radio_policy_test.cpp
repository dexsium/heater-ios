#include "../radio_snapshot.h"
#include <cassert>
#include <cstring>
#include <string>
#include <vector>

// The production state machine, with a deterministic clock, FIFO and NVS.
using String = std::string;
using namespace radio_policy;
static uint32_t clockMs = 0, heaterAddress = 0, customFrequency = 0, radioStateUpdate = 0;
static uint32_t millis() { return clockMs; }
static uint32_t esp_random() { return 0x22; }
static uint64_t radioStateSequence = 0;
static bool radioBusy, radioStateValid, radioSpiTimeout, heaterPaired, otaLocked, mqttEnabled;
static bool v1, dropSPI, badCRC, flashError, provisioning, pending;
static uint8_t myAddrV1[3];
static unsigned writes, polls, enrolls;
static String heaterVersion = "V2";
static std::vector<uint8_t> fifo;
static Binding saved = {};
static const int HTTP_POST = 1, HTTP_GET = 2, STATE_OFF = 0, CMD_WAKEUP = 3;
static struct {
    int state, power, errorCode, voltage, ambientTemp, caseTemp, setpoint, pumpFreq, rssi;
    bool autoMode;
    uint32_t lastUpdate;
} heaterStatus;
static struct {
    bool isKey(const char*) { return writes != 0; }
    size_t putBytes(const char*, const void* record, size_t n) {
        if (flashError) return 0;
        memcpy(&saved, record, n);
        ++writes;
        return n;
    }
    size_t getBytes(const char*, void* record, size_t n) { memcpy(record, &saved, n); return n; }
} prefs;
namespace heater_reset {
bool commandPending() { return pending; }
struct Challenge { bool isEmpty() const { return true; } } challenge;
String module() { return "112233AABBCC"; }
}
namespace heater_wifi { bool busy() { return provisioning; } }
namespace heater_ota { bool trial; }
static bool cloudPairingActive() { return false; }
static struct {
    String id, version, response, device;
    String arg(const String& k) { return k == "attempt" ? id : k == "module" ? device : version; }
    void on(const char*, int, void(*)()) {}
    void sendHeader(const char*, const char*) {}
    void send(int, const char*, const String& s) { response = s; }
} server;
static struct { bool connected() { return false; } } mqtt;
static void publishMQTT() {}
static void addErrorToHistory(int) {}
static bool autoMenuV1 = true;
static void updateHeaterStatus_V1() {}
static void sendFrame_V1(int cmd, int, int, int) { assert(cmd == 0x29); ++polls; }
static uint32_t micros() { return clockMs * 1000u; }
static void cc1101_writeReg(int, uint8_t) {}
static void cc1101_strobe(int cmd) { assert(cmd != 0x35); if (cmd == 0x3A) fifo.clear(); }
static void cc1101_setFrequency(uint32_t) {}
static void cc1101_init() { v1 = false; }
static void cc1101_init_V1() { v1 = true; }
static uint8_t cc1101_readReg(int reg) {
    if (dropSPI) { radioSpiTimeout = true; return 255; }
    switch (reg) {
        case 0xF4: return 190;
        case 0xF5: return 13;
        case 0xF0: return 0;
        case 0xF1: return 20;
        case 0x84: return v1 ? 9 : 0x7E;
        case 0x85: return v1 ? 0x1A : 0x3C;
        case 0xFB: return fifo.size();
        case 0xBF: { auto b = fifo.at(0); fifo.erase(fifo.begin()); return b; }
        default: assert(false); return 0;
    }
}
static uint16_t crc16_modbus(uint8_t*, int len) { assert(len == 21); return badCRC ? 1 : 0; }
static unsigned measurements = 0;
static void decodePacket_V1(uint8_t* f) {
    if (measurementV1(f[5], f[6]) != V1Measurement::None) ++measurements;
    if (!stateV1(f, 12)) return;
    radioStateValid = true;
    ++radioStateSequence;
}
static void sendCommand(int cmd) { assert(cmd == CMD_WAKEUP); }
static void sendV2(uint32_t, int cmd) { assert(cmd == CMD_WAKEUP); ++polls; }
static void sendV1Candidate(uint32_t, int cmd) {
    if (cmd == 0x21) ++enrolls;
    else { assert(cmd == 0x29); ++polls; }
}
#include "../radio_service.h"
#include "../remote_meter.h"
namespace rf = heater_radio;
static void beginSearch(char ticket, const char* protocol = "AUTO") {
    server.id = String(32, ticket);
    server.version = protocol;
    rf::start();
}
static void step(uint32_t ms = 10) { clockMs += ms; rf::tick(); }
static void v2Frame(bool discover, uint8_t last = 0x5B) {
    fifo.assign(26, 0);
    fifo[0] = 0x17; fifo[1] = discover ? 0xAA : 0;
    fifo[2] = 0xCA; fifo[4] = 0x44; fifo[5] = last;
    fifo[9] = 126; fifo[12] = 128; fifo[24] = 224;
    step();
}
static void v1Frame(uint8_t sub = 0) {
    fifo = {0x2B,1,0x23,0x23,0x23,0x31,sub,6,0,0,16,0};
    step(70);
}
static bool phase(const char* expected) { return strcmp(rf::result, expected) == 0; }
int main() {
    assert(probe(false,0,20,20,0x7E,0x3C,false) == Chip::Ready);
    assert(probe(false,0,0,0,0,0,false) == Chip::Identity);
    assert(probe(false,0,20,21,0,0,false) == Chip::Identity);
    assert(probe(false,0,20,20,0,0,false) == Chip::Config);
    assert(probe(true,0,20,20,9,0x1A,true) == Chip::Timeout);
    uint8_t raw[26] = {};
    assert(!validV2(raw,26,true) && !stateV1(raw,12));
    uint8_t page[12] = {0x2B,1,1,2,3,0x32,0x20,6,0,0,0,0};
    assert(!stateV1(page,12)); // voltage alone never confirms a power command
    page[5] = 0x31;
    assert(stateV1(page,12));
    for (int sub = 0; sub <= 255; ++sub) {
        page[6] = uint8_t(sub);
        bool known = sub == 0 || sub == 0x20 || sub == 0x2a ||
                     sub == 0x2e || sub == 0x2c || sub == 0x60 || sub == 0x68;
        assert(stateV1(page,10) == known && stateV1(page,12) == known);
        assert(!stateV1(page,9) && !stateV1(page,11));
        const bool heat = sub == 0xa0 || sub == 0xaa || sub == 0xae || sub == 0xac;
        const bool voltage = known && sub != 0 && sub != 0x60 && sub != 0x68;
        assert(measurementV1(0x31, sub) == (heat ? V1Measurement::Exchanger : V1Measurement::None));
        assert(measurementV1(0x32, sub) == (voltage ? V1Measurement::Voltage : V1Measurement::None));
        assert(measurementV1(0x33, sub) == V1Measurement::None);
        page[5] = 0x32;
        assert(!stateV1(page,12));
        page[5] = 0x31;
    }
    assert(phaseV1(0x2a) == V1Phase::Startup);
    assert(phaseV1(0x2e) == V1Phase::Warming);
    assert(phaseV1(0x2c) == V1Phase::Running);
    assert(phaseV1(0x60) == V1Phase::Cooling);
    assert(phaseV1(0x68) == V1Phase::Cooling);
    assert(phaseV1(0x00) == V1Phase::Off);
    page[6] = 0x20;
    raw[0] = 0x17; raw[2] = 1; raw[6] = 9;
    assert(!validV2(raw,26,true));
    raw[6] = 5;
    assert(!validV2(raw,22,true) && !validV2(raw,26,false) && validV2(raw,26,true));
    assert(rssi(raw,23,false) == 0 && rssi(raw,10,true) == 0);
    Snapshot snap{Chip::Ready,20,true,false,-71,-58,2,1,1,1,203};
    char json[288];
    snap.json(json,true);
    assert(strstr(json,"\"rssi\":-71") && strstr(json,"\"wifiRssi\":-58"));
    snap.json(json,false);
    assert(strstr(json,"\"rssi\":null") && strstr(json,"\"wifiRssi\":-58"));
    snap.searching = true; snap.json(json,true);
    assert(strstr(json,"\"rssi\":null"));
    Search wrap;
    wrap.begin(Profile::Auto, UINT32_MAX - 1999);
    assert(wrap.changeBand(600) && !wrap.expired(57999) && wrap.expired(58000));

    rf::routes(); rf::boot();
    beginSearch('a');
    assert(!radioBusy && server.response.find("different_module") != String::npos);
    server.device = heater_reset::module();
    heater_meter::routes();
    heater_meter::start();
    assert(radioBusy && heater_meter::active);
    server.id = ""; rf::cancel(); assert(radioBusy);
    beginSearch('b'); assert(heater_meter::active);
    heater_meter::stop(); assert(heater_meter::active);
    for (unsigned i = 0; i < 10501; ++i) { clockMs += 4; heater_meter::tick(); if (!heater_meter::active) break; }
    assert(!radioBusy && !writes && !strcmp(heater_meter::result.phase,"no_signal"));
    server.id = String(32,'b');
    heater_meter::start(); heater_meter::stop();
    assert(!radioBusy && !strcmp(heater_meter::result.phase,"cancelled"));
    pending = true; beginSearch('a'); assert(!radioBusy); pending = false;
    provisioning = true; beginSearch('a'); assert(!radioBusy);
    provisioning = false; otaLocked = true; beginSearch('a'); assert(!radioBusy);
    otaLocked = false; beginSearch('a');
    assert(radioBusy && !v1); step(2600); assert(v1); v1Frame(); v1Frame(); step(60000);
    assert(phase("v1_detected") && enrolls == 0 && polls == 0 && !heaterPaired);
    beginSearch('b'); step(60000); assert(phase("no_signal"));
    beginSearch('c'); badCRC = true; v2Frame(true); badCRC = false; step(60000);
    assert(phase("invalid_frame") && !writes && !polls);
    beginSearch('d'); v2Frame(false); step(60000); assert(phase("v2_normal") && !writes);
    beginSearch('e'); v2Frame(true); assert(phase("confirming") && !writes && polls == 1);
    v2Frame(false,0x5C); assert(phase("ambiguous") && !writes);
    beginSearch('f'); v2Frame(true); v2Frame(false);
    assert(phase("paired") && heaterPaired && writes == 1 && heaterAddress == 0xCA00445B);
    assert(radioStateValid && heaterStatus.rssi == -90 && heaterStatus.caseTemp == 128);
    beginSearch('f'); assert(!radioBusy && writes == 1);
    heaterStatus.state = 5; beginSearch('0'); assert(!radioBusy); heaterStatus.state = 0;
    beginSearch('0'); v2Frame(true,0x3A); step(18000);
    assert(phase("no_reply") && heaterAddress == 0xCA00445B && !radioStateValid);
    beginSearch('1'); server.id = String(32,'2'); rf::cancel(); assert(radioBusy);
    server.id = String(32,'1'); rf::cancel(); assert(!radioBusy && phase("cancelled"));
    flashError = true; beginSearch('2'); v2Frame(true,0x3A); v2Frame(false,0x3A);
    assert(phase("storage") && writes == 1 && heaterAddress == 0xCA00445B);
    flashError = false; beginSearch('3',"V1");
    for (int i=0; i<20; ++i) step(100);
    assert(enrolls == 20 && writes == 1);
    v1Frame(0xA0); assert(radioBusy && !radioStateValid);
    v1Frame(); assert(phase("paired") && writes == 2 && radioStateValid && heaterStatus.rssi == -66);
    heaterPaired = false; rf::boot(); assert(heaterPaired && heaterVersion == "V1" && myAddrV1[2] == 0x23);
    heater_meter::start(); assert(!radioBusy && server.response.find("paired") != String::npos);
    radioStateValid = false;
    otaLocked = true;
    const unsigned before = polls;
    step(3100); assert(polls == before + 1 && !radioStateValid);
    v1Frame(0x20); assert(radioStateValid && writes == 2);
    const auto oldSeq = radioStateSequence;
    v1Frame(0x2a); v1Frame(0x2e); v1Frame(0x2c);
    assert(radioStateSequence == oldSeq + 3 && writes == 2);
    v1Frame(0x2f); v1Frame(0xa0);
    assert(measurements == 1);
    v1Frame(0xac);
    fifo = {0x2B,1,0x23,0x23,0x23,0x32,0x2c,6,0x12,0x8f,16,0};
    step(70);
    assert(measurements == 3 && radioStateSequence == oldSeq + 3);
    fifo = {0x2B,1,0x23,0x23,0x24,0x32,0x2c,6,0x12,0x8f,16,0};
    step(70);
    v1Frame(0xaf);
    radioStateValid = false;
    v1Frame(0xac);
    assert(measurements == 3 && !radioStateValid && radioStateSequence == oldSeq + 3);
    // Power invalidates the old RUNNING frame. Only direct addressed replies
    // can restore freshness, even with no previous state after a reboot.
    fifo = {0x2B,1,0x23,0x23,0x24,0x31,0x68,0,0x13,0x05,16,0};
    step(70);
    v1Frame(0x69);
    assert(!radioStateValid && radioStateSequence == oldSeq + 3);
    for (uint8_t tail : {0x07,0x0e,0x8b,0x8e,0x86,0x9f,0x8f,0x0f,0x8d,0x05}) {
        fifo = {0x2B,1,0x23,0x23,0x23,0x31,0x68,0,0x13,tail,16,0};
        step(70);
        assert(radioStateValid && writes == 2 && measurements == 3);
    }
    assert(radioStateSequence == oldSeq + 13);
    v1Frame(0x00);
    assert(radioStateSequence == oldSeq + 14);
    otaLocked = false;
    dropSPI = true; step(5100); assert(!radioStateValid && rf::chip == Chip::Timeout);
    dropSPI = false; step(15001); assert(rf::chip == Chip::Ready && !radioStateValid);
}
