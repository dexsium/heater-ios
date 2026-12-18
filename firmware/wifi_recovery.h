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

// A Wi-Fi association can survive a broken data path. Never act on ICMP
// silence alone, or on cloud loss while the router is still responding.
class GatewayRecovery {
    uint32_t lastRepair = 0, since = 0, previousReplies = 0, baseline = 0;
    bool cooldown = false, observing = false;
public:
    bool poll(uint32_t now, bool eligible, bool cloudAvailable,
              uint32_t replies, uint32_t missed) {
        if (cooldown && uint32_t(now - lastRepair) >= 180000u) cooldown = false;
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
        if (uint32_t(now - since) < 20000u || uint32_t(missed - baseline) < 4u) return false;
        observing = false;
        cooldown = true;
        lastRepair = now;
        return true;
    }
};

// Use the low-throughput profile only while it works. If the AP rejects
// it, or both application traffic and a responding gateway degrade, the
// station restores the full b/g/n set once. No ICMP-only disconnects.
class CompatibilityWindow {
    uint32_t received = 0, failed = 0;
    bool known = false, lost = false, done = false;
public:
    bool fallback(bool eligible, bool acknowledged, uint32_t replies, uint32_t missed) {
        if (done) return false;
        if (!eligible) {
            known = false;
            lost = false;
            return false;
        }
        if (!known) {
            if (!acknowledged) return false;
            received = replies;
            failed = missed;
            known = true;
            return false;
        }
        if (!acknowledged) lost = true;
        const uint32_t ok = replies - received, absent = missed - failed;
        if (ok + absent < 20u) return false;
        const bool bad = lost && replies > 0 && absent * 5u >= ok + absent;
        received = replies;
        failed = missed;
        lost = false;
        if (bad) done = true;
        return bad;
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
