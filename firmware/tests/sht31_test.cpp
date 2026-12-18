#include "../sht31.h"
#include <cassert>
#include <cmath>
#include <cstring>
using namespace heater_climate;
struct Bus {
    uint8_t device = 0, target = 0;
    int writes = 0, attempts = 0, reads = 0, length = 6, index = 0;
    uint8_t bytes[6] = {0x66, 0x66, 0x93, 0x80, 0, 0xa2};
    void beginTransmission(uint8_t addr) { target = addr; ++attempts; writes = 0; }
    void write(uint8_t b) { assert(b == (writes++ ? 0 : 0x24)); }
    int endTransmission() { assert(writes == 2); return target == device ? 0 : 2; }
    int requestFrom(uint8_t addr, size_t count, bool stop) {
        assert(addr == device && count == 6 && stop);
        ++reads; index = 0; return length;
    }
    int read() { return bytes[index++]; }
};
int main() {
    const uint8_t reference[] = {0xbe, 0xef};
    assert(crc(reference) == 0x92);
    Sensor sensor;
    Bus bus;
    char out[96];
    sensor.tick(bus, 0);
    sensor.tick(bus, 50);
    sensor.tick(bus, 30000);
    sensor.current(30000).json(out);
    assert(!out[0] && bus.attempts == 2 && !bus.reads);
    bus.device = 0x45;
    sensor.tick(bus, 30050);
    sensor.tick(bus, 30100);
    sensor.tick(bus, 30119);
    assert(!bus.reads);
    sensor.tick(bus, 30120);
    const auto value = sensor.current(30200);
    assert(value.valid && value.age == 100 && std::abs(value.temperature-25) < 0.01 && std::abs(value.humidity-50) < 0.01);
    value.json(out);
    assert(!strcmp(out, "\"sht31\":{\"temperature\":25.00,\"humidity\":50.00,\"ageMs\":100},"));
    assert(!sensor.current(45100).valid);
    bus.bytes[5] ^= 1;
    sensor.tick(bus, 33120);
    sensor.tick(bus, 33140);
    assert(!sensor.current(33140).valid);
    bus.bytes[5] ^= 1;
    bus.bytes[2] ^= 1;
    assert(!decode(bus.bytes).valid);
    bus.bytes[2] ^= 1;
    bus.device = 0x44;
    bus.length = 5;
    sensor.tick(bus, 63140);
    sensor.tick(bus, 63160);
    assert(!sensor.current(63160).valid);
    bus.length = 6;
    Sensor rollover;
    rollover.tick(bus, UINT32_MAX-10);
    rollover.tick(bus, 11);
    assert(rollover.current(11).valid && rollover.current(11).age == 22);
    bus.device = 0;
    rollover.tick(bus, 3020);
    assert(!rollover.current(3020).valid);
}
