#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

namespace heater_v1 {
// Local diagnostics only. No addresses, outgoing commands, credentials,
// persistent storage or cloud export. Keep the 12 most recent distinct pages.
struct Page {
    uint8_t fields[5] = {};
    uint32_t last = 0;
    uint16_t count = 0;
};
struct Pages {
    static constexpr unsigned capacity = 12;
    static constexpr uint32_t lifetime = 120000;
    Page rows[capacity];
    unsigned used = 0;
    void clear() {
        for (auto& row : rows) row = Page{};
        used = 0;
    }
    void expire(uint32_t now) {
        while (used && uint32_t(now - rows[used - 1].last) >= lifetime)
            rows[--used] = Page{};
    }
    void observe(const uint8_t* frame, size_t n, const uint8_t* paired, uint32_t now) {
        if ((n != 10 && n != 12) || memcmp(frame + 2, paired, 3) != 0 ||
            frame[5] < 0x30 || frame[5] > 0x3B) return;
        expire(now);
        unsigned i = 0;
        while (i < used && memcmp(rows[i].fields, frame + 5, 5) != 0) ++i;
        uint16_t count = 0;
        if (i < used) count = rows[i].count;
        else if (used < capacity) ++used;
        else --i;
        for (; i > 0; --i) rows[i] = rows[i - 1];
        memcpy(rows[0].fields, frame + 5, 5);
        rows[0].last = now;
        rows[0].count = count == 65535 ? count : count + 1;
    }
    void line(unsigned i, uint32_t now, char (&out)[48]) const {
        out[0] = 0;
        if (i >= used || uint32_t(now - rows[i].last) >= lifetime) return;
        const auto& row = rows[i];
        const auto* f = row.fields;
        snprintf(out, sizeof(out), "%02X %02X   %02X %02X %02X  %5u  %3u\n",
                 unsigned(f[0]), unsigned(f[1]), unsigned(f[2]), unsigned(f[3]), unsigned(f[4]),
                 unsigned(row.count), unsigned(uint32_t(now - row.last) / 1000));
    }
};
} // namespace heater_v1
