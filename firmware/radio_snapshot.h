#pragma once
#include "radio_policy.h"
#include <stdio.h>

namespace radio_policy {
struct Snapshot {
    Chip chip;
    uint8_t revision;
    bool paired, searching;
    int signal, wifi;
    uint32_t drops, recoveries, repairs, restarts;
    uint8_t disconnect;
    // No addresses, network names or credentials go to the relay.
    void json(char (&out)[288], bool fresh) const {
        char rf[12] = "null", station[12] = "null";
        if (fresh && paired && chip == Chip::Ready && !searching && signal >= -138 && signal < 0)
            snprintf(rf, sizeof(rf), "%d", signal);
        if (wifi >= -127 && wifi < 0) snprintf(station, sizeof(station), "%d", wifi);
        const int n = snprintf(out, sizeof(out),
            "\"radio\":{\"chip\":\"%s\",\"revision\":%u,\"paired\":%s,\"searching\":%s,"
            "\"rssi\":%s,\"wifiRssi\":%s,\"drops\":%u,\"recoveries\":%u,\"repairs\":%u,"
            "\"restarts\":%u,\"reason\":%u},",
            health(chip), unsigned(revision), paired ? "true" : "false", searching ? "true" : "false",
            rf, station, unsigned(drops), unsigned(recoveries), unsigned(repairs),
            unsigned(restarts), unsigned(disconnect));
        if (n < 0 || size_t(n) >= sizeof(out)) out[0] = 0;
    }
};
}
