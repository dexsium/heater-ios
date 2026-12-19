#include "../v1_telemetry.h"
#include "../v1_pages.h"
#include <cassert>
#include <initializer_list>
#include <cstring>

struct Status {
    bool autoMode;
    int8_t ambientTemp, setpoint;
    uint8_t power, pumpFreq;
    uint16_t voltage;
};

int main() {
    heater_v1::Pages pages;
    uint8_t address[] = {7, 8, 9};
    uint8_t frame[] = {0, 0, 7, 8, 9, 0x31, 0, 6, 0, 1, 0, 0};
    pages.observe(frame, 11, address, 0);
    frame[2] = 8; pages.observe(frame, 12, address, 0);
    frame[2] = 7; frame[5] = 0x2B; pages.observe(frame, 12, address, 0);
    assert(pages.used == 0);
    frame[5] = 0x31;
    pages.observe(frame, 12, address, 0xFFFFFF00);
    pages.observe(frame, 10, address, 0);
    assert(pages.used == 1 && pages.rows[0].count == 2);
    char line[48];
    pages.line(0, 3500, line);
    assert(!strcmp(line, "31 00   06 00 01      2    3\n"));
    for (unsigned i = 1; i < 80; ++i) {
        frame[9] = i; pages.observe(frame, 10, address, i);
    }
    assert(pages.used == 12 && pages.rows[0].fields[4] == 79 && pages.rows[11].fields[4] == 68);
    pages.expire(120078);
    assert(pages.used == 1);
    pages.expire(120079);
    assert(pages.used == 0);
    heater_v1::Readings r;
    Status s{};
    char out[128];
    for (uint8_t sub : {0x2a, 0x2e, 0x2c}) {
        for (unsigned noise = 0; noise < 128; ++noise) {
            r.running(s, 0x31, 0x8f, 20, sub, noise);
            assert(s.setpoint == 35 && s.autoMode && !s.power && !s.pumpFreq);
            assert(s.ambientTemp == 0 && r.snapshot(21).ambient == 1);
            r.running(s, 0x31, 0x8f, 22, sub, 0x80 | noise);
            assert(s.setpoint == 35 && s.ambientTemp == 1);
            assert(r.snapshot(24).page == sub);
        }
        r.snapshot(23).json(out, true);
        assert(strstr(out, "\"v1Page\":") && !strstr(out, "powerLevel"));
        r.snapshot(23).json(out, false);
        assert(out[0] == 0);
    }
    r.running(s, 0x31, 0xff, 24, 0x2c, 0x86);
    assert(r.snapshot(25).ambient == 30000);
    r.running(s, 0x31, 0x8e, 26, 0x2c, 0x0f);
    assert(s.ambientTemp == -2);
    r.standby();
    r.snapshot(27).json(out, true);
    assert(!strstr(out, "v1Page"));
    r.snapshot(0).json(out, true);
    assert(strstr(out, "\"heat\":30000") && !strstr(out, "powerLevel"));
    for (int level = 1; level <= 6; ++level) {
        r.running(s, level / 2, level % 2 ? 0x99 : 0x19, 100);
        assert(!s.autoMode && s.power == level && s.ambientTemp == 19 && !s.pumpFreq);
        assert(r.snapshot(105).control == 5);
    }
    r.snapshot(1000).json(out, true);
    assert(strstr(out, "\"powerLevel\":6,"));
    r.running(s, 0, 0x10, 1200);
    assert(!s.power && r.snapshot(1201).control == 30000);
    r.running(s, 49, 0x89, 1800);
    assert(s.autoMode && s.setpoint == 35 && !s.power);
    r.voltage.record(2100);
    uint8_t heat = 0;
    r.exchanger(heat, 63, 2200);
    assert(heat == 126);
    r.expire(31800);
    auto a = r.snapshot(31800);
    assert(a.ambient == 30000 && a.control == 30000 && a.heat == 29600 && a.voltage == 29700);
    r.standby();
    assert(r.snapshot(31801).voltage == 30000 && r.snapshot(31801).heat == 29601);
    r.exchanger(heat, 255, 32000);
    assert(r.snapshot(32001).heat == 30000);
    r.exchanger(heat, 0, 0xfffffff0);
    assert(heat == 0 && r.snapshot(0).heat == 16);
    r.expire(30000);
    assert(r.snapshot(0xfffffff1).heat == 30000);
    // Real standby pages (31/00). The last seven bits varied with no
    // change in the temperature reported by the original remote.
    for (unsigned noise = 0; noise < 128; ++noise) {
        r.idlePage(s, 6, 0x8e, noise, 41000);
        assert(s.ambientTemp == -2 && s.voltage == 130);
        r.idlePage(s, 6, 0x90, noise, 42000);
        assert(s.ambientTemp == 3 && s.voltage == 130);
        r.idlePage(s, 6, 0x90, noise | 0x80, 43000);
        assert(s.ambientTemp == 4 && s.voltage == 130);
        // Confirmed on both the stock remote and the build 24 diagnostics page.
        r.idlePage(s, 6, 0x93, noise | 0x80, 43000);
        assert(s.ambientTemp == 10 && s.voltage == 130);
    }
    auto fresh = r.snapshot(43005);
    assert(fresh.ambient == 5 && fresh.voltage == 5);
    assert(fresh.control == 30000 && fresh.heat == 30000);
    assert(r.snapshot(73000).ambient == 30000 && r.snapshot(73000).voltage == 30000);
    for (uint8_t code : {0x61, 0x62, 0x63, 0x64, 0xff, 0x00}) {
        r.idlePage(s, code, 0x90, 0x0f, 74000);
        assert(r.snapshot(74001).ambient == 30000 && r.snapshot(74001).voltage == 30000);
    }
    r.idlePage(s, 6, 0xff, 0xff, 75000);
    assert(r.snapshot(75000).ambient == 30000);
    r.idlePage(s, 6, 0x8e, 0x0f, 76000);
    assert(r.snapshot(76000).ambient == 0 && r.snapshot(76000).voltage == 0);
    r.standby();
    assert(r.snapshot(76001).ambient == 30000 && r.snapshot(76001).voltage == 30000);
    r.snapshot(0).json(out, false);
    assert(!*out);
}
