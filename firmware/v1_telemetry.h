#pragma once
#include <stdint.h>
#include <stdio.h>

namespace heater_v1 {
// Each V1 page only refreshes the measurements it carries. The age
// sentinel 30000 denotes an absent or expired measurement.
constexpr uint32_t limit = 30000;
struct Stamp {
    uint32_t time = 0;
    bool valid = false;
    void record(uint32_t now, bool ok = true) { time = now; valid = ok; }
    uint32_t age(uint32_t now) const {
        const uint32_t ms = now - time;
        return valid && ms < limit ? ms : limit;
    }
    void expire(uint32_t now) { if (age(now) == limit) valid = false; }
};

struct Snapshot {
    uint32_t ambient, heat, voltage, control;
    uint8_t level, page;
    void json(char (&out)[128], bool enabled) const {
        out[0] = 0;
        if (!enabled) return;
        char type[20] = {};
        if (page == 0x2a || page == 0x2e || page == 0x2c)
            snprintf(type, sizeof(type), "\"v1Page\":%u,", unsigned(page));
        char power[24] = {};
        if (control < limit && level >= 1 && level <= 6)
            snprintf(power, sizeof(power), "\"powerLevel\":%u,", unsigned(level));
        snprintf(out, sizeof(out),
                 "\"v1AgeMs\":{\"ambient\":%u,\"heat\":%u,\"voltage\":%u,\"control\":%u},%s%s",
                 unsigned(ambient), unsigned(heat), unsigned(voltage), unsigned(control), power, type);
    }
};

inline bool adjustable(bool automatic, int value, int direction = 0) {
    const int low = automatic ? 8 : 1, high = automatic ? 35 : 6;
    return value >= low && value <= high && value + direction >= low && value + direction <= high;
}

struct Readings {
    Stamp ambient, heat, voltage, control;
    uint8_t level = 0, page = 0;
    void standby() {
        ambient.valid = voltage.valid = control.valid = false;
        level = page = 0;
    }
    void expire(uint32_t now) {
        ambient.expire(now); heat.expire(now); voltage.expire(now); control.expire(now);
    }
    Snapshot snapshot(uint32_t now) const {
        return {ambient.age(now), heat.age(now), voltage.age(now), control.age(now), level, page};
    }
    // Experimental 31/00 readings for the V1 standby display only.
    // Address and frame length are checked by the V1 dispatcher. The high
    // bit of byte 8 belongs to the preceding field. Keep the low seven bits
    // of byte 9 out of the temperature: they vary at a constant reading.
    template<typename Status>
    void idlePage(Status& s, uint8_t b7, uint8_t b8, uint8_t b9, uint32_t now) {
        const int volts = (int(b7) << 1) | (b8 >> 7);
        const int code = ((b8 & 0x7f) << 1) | (b9 >> 7);
        // Empirical calibration on this V1 panel: 28 -> -2, 32 -> +3,
        // 33 -> +4. The location of the one-degree step near zero
        // is provisional. No control decision uses these measurements.
        const int degrees = code - (code > 30 ? 29 : 30);
        // Never reinterpret fault/status pages (e.g. 61, 62, 63) as sensors.
        const bool supply = volts >= 8 && volts <= 32;
        voltage.record(now, supply);
        ambient.record(now, supply && code != 0 && degrees <= 70);
        if (voltage.valid) s.voltage = uint16_t(volts * 10);
        if (ambient.valid) s.ambientTemp = int8_t(degrees);
    }
    // 31/20 uses the original mapping. On flagged pages the target and
    // room temperature share byte 8. Verify the low bit of the temperature
    // against byte 9 (31 2C 31 8F 86 = target 35, room +1).
    template<typename Status>
    void running(Status& s, uint8_t b7, uint8_t b8, uint32_t now, uint8_t sub = 0x20, uint8_t b9 = 0) {
        page = sub;
        s.autoMode = b7 > 3;
        level = 0;
        s.setpoint = 0;
        if (s.autoMode) {
            const int target = (int(b7) - 32) * 2 + (b8 >> 7);
            if (target > 0 && target <= 127) s.setpoint = target;
            control.record(now, s.setpoint > 0);
        } else {
            const int code = b7 * 2 + (b8 >> 7);
            if ((sub == 0x2c || (b8 & 0x70) == 0x10) && code >= 1 && code <= 6) level = code;
            control.record(now, level != 0);
        }
        s.power = level;
        s.pumpFreq = 0; // V1 H1…H6 is not pump frequency.
        if (sub == 0x20) {
            s.ambientTemp = (b8 & 0x0F) + 10;
            ambient.record(now);
        } else {
            const int code = ((b8 & 0x7f) << 1) | (b9 >> 7);
            ambient.record(now, code >= 1 && code <= 100);
            if (ambient.valid) s.ambientTemp = int8_t(code - 30);
        }
    }
    // On the flagged 32/xx pages the low seven bits of byte 8
    // are room data, just like 31/xx. Do not count their low bit as voltage.
    void supply(uint16_t& tenths, uint8_t sub, uint8_t b7, uint8_t b8, uint32_t now) {
        const unsigned volts = unsigned(b7) * 2 + (sub == 0x20 ? (b8 & 1) : (b8 >> 7));
        const bool ok = sub == 0x20 ? (volts > 0 && volts <= 60) : (volts >= 8 && volts <= 32);
        voltage.record(now, ok);
        if (ok) tenths = uint16_t(volts * 10);
    }
    void exchanger(uint8_t& value, uint8_t b7, uint32_t now) {
        heat.record(now, b7 <= 127);
        if (heat.valid) value = b7 * 2;
    }
};
} // namespace heater_v1
