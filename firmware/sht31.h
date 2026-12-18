#pragma once
#include <stdint.h>
#include <stdio.h>

namespace heater_climate {
struct Sample {
    float temperature, humidity;
    uint32_t age;
    bool valid;

    // Same optional JSON member on LAN and WSS.
    void json(char (&out)[96]) const {
        out[0] = 0;
        if (!valid || age >= 15000u || !(temperature >= -40 && temperature <= 125 &&
            humidity >= 0 && humidity <= 100)) return;
        const int n = snprintf(out, sizeof(out),
            "\"sht31\":{\"temperature\":%.2f,\"humidity\":%.2f,\"ageMs\":%u},",
            temperature, humidity, unsigned(age));
        if (n <= 0 || n >= int(sizeof(out))) out[0] = 0;
    }
};

inline uint8_t crc(const uint8_t* word) {
    uint8_t value = 0xff;
    for (int i = 0; i < 2; ++i) {
        value ^= word[i];
        for (int bit = 0; bit < 8; ++bit)
            value = uint8_t((value << 1) ^ ((value & 0x80) ? 0x31 : 0));
    }
    return value;
}

inline Sample decode(const uint8_t* data) {
    if (crc(data) != data[2] || crc(data + 3) != data[5]) return {};
    const float t = -45.f + 175.f * ((data[0] << 8) | data[1]) / 65535.f;
    const float rh = 100.f * ((data[3] << 8) | data[4]) / 65535.f;
    return {t, rh, 0, t >= -40 && t <= 125};
}

class Sensor {
    uint32_t lastAttempt = 0, interval = 0, started = 0, measured = 0;
    uint8_t address = 0;
    bool waiting = false;
    Sample reading = {};

    void missed(uint32_t now) {
        reading.valid = false;
        address = address == 0x44 ? 0x45 : 0x44;
        lastAttempt = now;
        interval = address == 0x44 ? 30000u : 50u;
    }
public:
    Sample current(uint32_t now) const {
        Sample result = reading;
        result.age = now - measured;
        if (result.age >= 15000u) result.valid = false;
        return result;
    }

    template <typename Bus>
    void tick(Bus& bus, uint32_t now) {
        if (!current(now).valid) reading.valid = false;
        if (waiting) {
            const uint32_t elapsed = now - started;
            if (elapsed < 20u) return;  // high repeatability, no clock stretching
            waiting = false;
            if (elapsed >= 15000u || bus.requestFrom(address, size_t(6), true) != 6) {
                missed(now);
                return;
            }
            uint8_t frame[6];
            for (auto& byte : frame) {
                const int next = bus.read();
                if (next < 0) { missed(now); return; }
                byte = uint8_t(next);
            }
            reading = decode(frame);
            if (!reading.valid) { missed(now); return; }
            measured = started;
            lastAttempt = now;
            interval = 3000u;
            return;
        }
        if (uint32_t(now - lastAttempt) < interval) return;
        if (!address) address = 0x44;
        bus.beginTransmission(address);
        bus.write(uint8_t(0x24));
        bus.write(uint8_t(0x00));
        if (bus.endTransmission() != 0) { missed(now); return; }
        started = now;
        waiting = true;
    }
};
}
