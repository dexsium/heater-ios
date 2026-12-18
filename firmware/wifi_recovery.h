#pragma once

#include <stdint.h>

namespace heater_wifi {

// Called by the Arduino loop only. Manual provisioning always has priority.
class Recovery {
public:
    enum class Action { Wait, Retry, Setup, Restored };
    void reset() { waiting = false; }

    Action poll(uint32_t now, bool saved, bool online, bool setup,
                bool provisioning, bool updating) {
        if (!saved || provisioning) {
            reset();
            return Action::Wait;
        }
        if (online) {
            bool restored = waiting || setup;
            reset();
            return restored ? Action::Restored : Action::Wait;
        }
        if (!waiting) {
            waiting = true;
            since = lastTry = now;
            return Action::Wait;
        }
        // Never switch an active OTA to AP mode. The receiver has its own
        // bounded deadline and may still have the open update partition.
        if (!setup && !updating && uint32_t(now - since) >= 45000u) {
            reset();
            return Action::Setup;
        }
        const uint32_t interval = setup && !updating ? 30000u : 15000u;
        if (uint32_t(now - lastTry) < interval) return Action::Wait;
        lastTry = now;
        return Action::Retry;
    }

private:
    bool waiting = false;
    uint32_t since = 0, lastTry = 0;
};
}
