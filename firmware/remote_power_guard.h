#pragma once

// Device-side decision primitive for future remote control. This header does
// not authenticate traffic, persist deduplication across reboot, or send RF.
// It must not be used to enable physical control without those protections.
#include <stdint.h>

namespace heater_remote {
enum class HeaterState { Off, Running, Transitional, Unknown };
enum class PowerDecision { Reject, AlreadySet, SendToggle };

inline PowerDecision decidePower(bool paired, bool radioValid, uint32_t radioAgeMs,
                                 HeaterState state, bool desiredOn, bool unresolved) {
    if (!paired || !radioValid || radioAgeMs >= 30000u || unresolved)
        return PowerDecision::Reject;
    if (state != HeaterState::Off && state != HeaterState::Running)
        return PowerDecision::Reject;
    const bool running = state == HeaterState::Running;
    return running == desiredOn ? PowerDecision::AlreadySet : PowerDecision::SendToggle;
}
}
