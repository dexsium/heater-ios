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
    uint8_t level;
    void json(char (&out)[128], bool enabled) const {
        out[0] = 0;
        if (!enabled) return;
        char power[24] = {};
        if (control < limit && level >= 1 && level <= 6)
            snprintf(power, sizeof(power), "\"powerLevel\":%u,", unsigned(level));
        snprintf(out, sizeof(out),
                 "\"v1AgeMs\":{\"ambient\":%u,\"heat\":%u,\"voltage\":%u,\"control\":%u},%s",
                 unsigned(ambient), unsigned(heat), unsigned(voltage), unsigned(control), power);
    }
};

struct Readings {
    Stamp ambient, heat, voltage, control;
    uint8_t level = 0;
    void standby() {
        ambient.valid = voltage.valid = control.valid = false;
        level = 0;
    }
    void expire(uint32_t now) {
        ambient.expire(now); heat.expire(now); voltage.expire(now); control.expire(now);
    }
    Snapshot snapshot(uint32_t now) const {
        return {ambient.age(now), heat.age(now), voltage.age(now), control.age(now), level};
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
    // Called only for an addressed 31/20 reply. Preserve the upstream
    // conversion but don't reuse an earlier level on an unknown code.
    template<typename Status>
    void running(Status& s, uint8_t b7, uint8_t b8, uint32_t now) {
        s.autoMode = b7 > 3;
        level = 0;
        s.setpoint = 0;
        if (s.autoMode) {
            const int target = (int(b7) - 32) * 2 + (b8 >> 7);
            if (target > 0 && target <= 127) s.setpoint = target;
            control.record(now, s.setpoint > 0);
        } else {
            const int code = b7 * 2 + (b8 >> 7);
            if ((b8 & 0x70) == 0x10 && code >= 1 && code <= 6) level = code;
            control.record(now, level != 0);
        }
        s.power = level;
        s.pumpFreq = 0; // V1 H1…H6 is not pump frequency.
        s.ambientTemp = (b8 & 0x0F) + 10;
        ambient.record(now);
    }
    void exchanger(uint8_t& value, uint8_t b7, uint32_t now) {
        heat.record(now, b7 <= 127);
        if (heat.valid) value = b7 * 2;
    }
};
} // namespace heater_v1
