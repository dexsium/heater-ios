#pragma once

#include <stdint.h>
#include <string.h>
#include "remote_power_guard.h"

// Persistence must atomically record unresolved command IDs before RF sends.
// Recovered unresolved entries remain blocked until an explicit safe recovery.
class RemoteCommandStore {
public:
    virtual ~RemoteCommandStore() = default;
    virtual bool blockedOrDuplicate(const char* id) = 0;
    virtual bool reserve(const char* id, bool desiredOn) = 0;
    virtual bool resolve(const char* id) = 0;
};

class RemotePowerExecutor {
public:
    using SendPower = void (*)();
    explicit RemotePowerExecutor(RemoteCommandStore& store) : store_(store) {}

    bool attempt(const char* id, bool desiredOn, uint64_t expiresAt, uint64_t now,
                 bool connected, bool paired, bool radioValid, uint32_t radioAge,
                 heater_remote::HeaterState state, uint64_t radioSequence, SendPower sendPower) {
        if (!id || !*id || strlen(id) > 128 || !sendPower || !connected || now < 1700000000ULL ||
            now > expiresAt || expiresAt - now > 6 || store_.blockedOrDuplicate(id)) return false;
        if (heater_remote::decidePower(paired, radioValid, radioAge, state, desiredOn, false) !=
            heater_remote::PowerDecision::SendToggle) return false;
        if (!store_.reserve(id, desiredOn)) return false;
        strncpy(id_, id, sizeof(id_) - 1);
        id_[sizeof(id_) - 1] = '\0';
        desiredOn_ = desiredOn;
        baseline_ = radioSequence;
        tracked_ = true;
        acknowledged_ = false;
        sendPower();
        return true; // Only means RF transmission was attempted.
    }

    void acknowledged(const char* id) {
        if (tracked_ && id && strcmp(id_, id) == 0) acknowledged_ = true;
    }

    bool observed(bool valid, uint32_t age, heater_remote::HeaterState state, uint64_t sequence) {
        if (!tracked_ || !acknowledged_ || !valid || age >= 30000u || sequence <= baseline_) return false;
        if ((desiredOn_ && state != heater_remote::HeaterState::Running) ||
            (!desiredOn_ && state != heater_remote::HeaterState::Off)) return false;
        if (!store_.resolve(id_)) return false;
        tracked_ = false;
        return true;
    }

private:
    RemoteCommandStore& store_;
    char id_[129] = {};
    uint64_t baseline_ = 0;
    bool tracked_ = false;
    bool desiredOn_ = false;
    bool acknowledged_ = false;
};
