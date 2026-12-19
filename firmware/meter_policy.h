#pragma once
#include <stdint.h>

// CC1101, 26 MHz crystal. Fixed local diagnostic only. No packet data.
namespace meter_policy {
constexpr unsigned bins = 35;
constexpr uint32_t quietMs = 6000, totalMs = quietMs + 36000;
constexpr uint32_t khz(unsigned index) { return 433070u + 50u * index; }
constexpr uint32_t word(unsigned index) {
    return uint32_t((uint64_t(khz(index)) * 65536u + 13000u) / 26000u);
}
inline int dbm(uint8_t raw) {
    return (raw < 128 ? int(raw) : int(raw) - 256) / 2 - 74;
}
struct Bin {
    int floor = -150, peak = -150, repeat = -150, third = -150;
    unsigned quiet = 0, count = 0, bursts = 0, hits = 0;
    uint32_t last = 0;
    int current = -150;
    void sample(bool background, uint32_t ms, int level) {
        if (background) {
            ++quiet;
            if (level > floor) floor = level;
            return;
        }
        ++count;
        if (quiet < 6 || level < -90 || level - floor < 14) return;
        ++hits;
        // A continuous carrier is only one burst, regardless of duration.
        if (!bursts || ms - last >= 500) {
            ++bursts;
            current = -150;
        }
        last = ms;
        if (level > current) current = level;
    }
    void closeBurst() {
        if (current > peak) { third = repeat; repeat = peak; peak = current; }
        else if (current > repeat) { third = repeat; repeat = current; }
        else if (current > third) third = current;
        current = -150;
    }
};
struct Result {
    const char* phase;
    int index;
};
struct Meter {
    Bin channels[bins];
    void sample(unsigned index, uint32_t ms, int level) {
        if (index >= bins || ms >= totalMs || level < -138 || level > -10) return;
        Bin& b = channels[index];
        if (b.current > -150 && ms - b.last >= 500) b.closeBurst();
        b.sample(ms < quietMs, ms, level);
    }
    Result finish() {
        int best = -1;
        bool hit = false;
        for (unsigned i = 0; i < bins; ++i) {
            Bin& b = channels[i];
            b.closeBurst();
            if (b.quiet < 6 || b.count < 30) return {"insufficient", -1};
            if (b.hits) hit = true;
            if (b.bursts < 3 || b.hits * 4 > b.count * 3) continue;
            if (best < 0 || b.third > channels[best].third ||
                (b.third == channels[best].third && b.bursts > channels[best].bursts)) best = int(i);
        }
        if (best < 0) return {hit ? "weak" : "no_signal", -1};
        if (best == 0 || best == int(bins)-1) return {"edge", -1};
        const int strength = channels[best].third;
        if (strength >= -22) return {"overload", -1};
        for (int i = 0; i < int(bins); ++i) {
            if ((i < best - 3 || i > best + 3) && channels[i].third >= strength - 6)
                return {"ambiguous", -1};
        }
        return {"done", best};
    }
};
}
