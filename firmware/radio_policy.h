#pragma once
#include <stdint.h>
#include <stddef.h>

namespace radio_policy {
enum class Profile : uint8_t { Auto, V1, V2 };
enum class Chip : uint8_t { Unknown, Ready, Timeout, Identity, Config };
inline const char* health(Chip chip) {
    switch (chip) {
        case Chip::Ready: return "ready";
        case Chip::Timeout: return "timeout";
        case Chip::Identity: return "identity";
        case Chip::Config: return "config";
        default: return "unknown";
    }
}
inline Chip probe(bool timedOut, uint8_t part, uint8_t version, uint8_t again,
                  uint8_t high, uint8_t low, bool v1) {
    if (timedOut) return Chip::Timeout;
    if (part != 0 || version == 0 || version == 255 || version != again) return Chip::Identity;
    if (high != (v1 ? 0x09 : 0x7E) || low != (v1 ? 0x1A : 0x3C)) return Chip::Config;
    return Chip::Ready;
}

inline uint32_t address(const uint8_t* frame, bool v1) {
    uint32_t value = (uint32_t(frame[2]) << 16) | (uint32_t(frame[3]) << 8) | frame[4];
    return v1 ? value : (value << 8) | frame[5];
}
inline bool validAddress(uint32_t value, bool v1) {
    return value > 0 && value < (v1 ? 0xFFFFFFu : 0xFFFFFFFFu);
}
inline bool validV2(const uint8_t* frame, size_t size, bool crcOK) {
    return size >= 23 && size <= 26 && crcOK && frame[0] == 0x17 &&
           ((frame[1] == 0 && frame[6] <= 8) || frame[1] == 0xAA) &&
           validAddress(address(frame, false), false);
}
// Observed addressed 31/xx pages. Only these exact subtypes establish state.
// Never let a menu reply or an arbitrary 2x byte confirm a power command.
enum class V1Phase : uint8_t { Unknown, Off, Startup, Warming, Running, Cooling };
inline V1Phase phaseV1(uint8_t sub) {
    switch (sub) {
        case 0x00: return V1Phase::Off;
        case 0x2a: return V1Phase::Startup;
        case 0x2e: return V1Phase::Warming;
        case 0x20: // original controller
        case 0x2c: return V1Phase::Running;
        case 0x60: // original controller
        case 0x68: return V1Phase::Cooling; // observed during fan run-on, never OFF
        default: return V1Phase::Unknown;
    }
}
inline bool stateV1(const uint8_t* frame, size_t size) {
    return (size == 10 || size == 12) && validAddress(address(frame, true), true) &&
           frame[5] == 0x31 && phaseV1(frame[6]) != V1Phase::Unknown;
}

// Menu replies carry the same phase flags as the main status page. They
// measure one field only and must never establish state or finish pairing.
enum class V1Measurement : uint8_t { None, Voltage, Exchanger };
inline V1Measurement measurementV1(uint8_t cmd, uint8_t sub) {
    if (cmd == 0x32 && (sub == 0x20 || sub == 0x2a || sub == 0x2e || sub == 0x2c))
        return V1Measurement::Voltage;
    if (cmd == 0x31 && (sub == 0xa0 || sub == 0xaa || sub == 0xae || sub == 0xac))
        return V1Measurement::Exchanger;
    return V1Measurement::None;
}

// Only use the two appended CC1101 status bytes, never a byte from the payload.
inline int rssi(const uint8_t* frame, size_t size, bool v1) {
    if (v1 ? size != 12 : (size < 25 || size > 26)) return 0;
    int raw = frame[size - 2];
    int dbm = (raw >= 128 ? raw - 256 : raw) / 2 - 74;
    return dbm >= -138 && dbm < 0 ? dbm : 0;
}
inline bool elapsed(uint32_t now, uint32_t start, uint32_t period) {
    return uint32_t(now - start) >= period;
}
struct Binding {
    uint32_t version;
    uint32_t address;
    bool valid() const {
        return (version == 1 || version == 2) && validAddress(address, version == 1);
    }
};

// Auto never transmits a V1 pairing sequence. Require two consistent passive
// observations and let the owner explicitly opt into V1 enrollment.
class Search {
    uint32_t start = 0, slice = 0, lastV1 = 0, lastSeen = 0;
    Profile requested = Profile::Auto;
public:
    bool v1 = false, invalid = false, sawStatus = false, v1Hint = false;
    void begin(Profile mode, uint32_t now) {
        *this = Search();
        requested = mode;
        v1 = mode == Profile::V1;
        start = slice = now;
    }
    bool changeBand(uint32_t now) {
        if (requested != Profile::Auto || !elapsed(now, slice, v1 ? 1200u : 2600u)) return false;
        v1 = !v1;
        slice = now;
        return true;
    }
    void observeV1(uint32_t id, uint32_t now) {
        if (id == lastV1 && elapsed(now, lastSeen, 50) && validAddress(id, true)) v1Hint = true;
        lastV1 = id;
        lastSeen = now;
    }
    bool expired(uint32_t now) const { return elapsed(now, start, 60000u); }
    const char* reason() const {
        if (sawStatus && v1Hint) return "ambiguous";
        if (sawStatus) return "v2_normal";
        if (v1Hint) return "v1_detected";
        return invalid ? "invalid_frame" : "no_signal";
    }
};
}
