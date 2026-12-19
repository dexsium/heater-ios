#include "../v1_telemetry.h"
#include <cassert>
#include <cstring>

struct Status {
    bool autoMode;
    int8_t ambientTemp, setpoint;
    uint8_t power, pumpFreq;
};

int main() {
    heater_v1::Readings r;
    Status s{};
    char out[128];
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
    r.snapshot(0).json(out, false);
    assert(!*out);
}
