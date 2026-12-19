#pragma once

#include <stdint.h>

namespace heater_wifi {

// Called by the Arduino loop only. Manual provisioning always has priority.
class CloudRecovery {
public:
    bool shouldRestart(uint32_t silenceMs, bool updating) const {
        return silenceMs >= (updating ? 35000u : 60000u);
    }
    void observeSession(uint32_t generation, uint64_t sequence) {
        if (!known || generation != current) {
            known = true;
            current = generation;
            baseline = sequence;
        }
    }
    bool fresh(uint32_t generation, uint64_t sequence) const {
        return known && current == generation && sequence > baseline;
    }
private:
    bool known = false;
    uint32_t current = 0;
    uint64_t baseline = 0;
};

// Reconnecting to an AP can take minutes when the channel is impaired.
// Give the transport time to recover without tearing down the association.
// After a failed repair, require ten minutes of backoff and a whole new loss window.
class GatewayRecovery {
    uint32_t since = 0, previousReplies = 0, baseline = 0;
    uint32_t healthySince = 0, lastRepair = 0;
    bool observing = false, latched = false, healthy = false, cooldown = false;
public:
    bool poll(uint32_t now, bool eligible, bool cloudAvailable,
              uint32_t replies, uint32_t missed) {
        if (cooldown && uint32_t(now - lastRepair) >= 180000u) cooldown = false;
        if (latched && uint32_t(now - lastRepair) >= 600000u) {
            latched = healthy = observing = false;
        }
        if (latched) {
            if (!eligible || !cloudAvailable) healthy = false;
            else if (!healthy) { healthy = true; healthySince = now; }
            else if (uint32_t(now - healthySince) >= 60000u) latched = false;
            return false;
        }
        if (!eligible || cloudAvailable || !replies || cooldown) {
            observing = false;
            return false;
        }
        if (!observing || previousReplies != replies) {
            previousReplies = replies;
            observing = true;
            baseline = missed;
            since = now;
            return false;
        }
        if (uint32_t(now - since) < 90000u || uint32_t(missed - baseline) < 16u) return false;
        observing = healthy = false;
        cooldown = latched = true;
        lastRepair = now;
        return true;
    }
};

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
