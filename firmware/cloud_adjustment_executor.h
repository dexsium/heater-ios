#pragma once

#include "cloud_channel.h"
#include "cloud_power_executor.h"

class RemoteAdjustmentExecutor {
public:
    using SendAdjustment = void (*)(CloudAction);
    explicit RemoteAdjustmentExecutor(RemoteCommandStore& store) : store_(store) {}

    bool attempt(const CloudPowerCommand& command, uint64_t now, bool connected, bool paired, bool radioValid,
                 uint32_t radioAge, heater_remote::HeaterState state, uint64_t radioSequence,
                 bool controlsReady, bool autoMode, float setpoint, float pump, SendAdjustment send) {
        const auto action = command.action;
        if ((action != CloudAction::Up && action != CloudAction::Down && action != CloudAction::ModeAuto && action != CloudAction::ModeManual) ||
            !send || !connected || !paired || !radioValid || radioAge >= 30000u ||
            !controlsReady || now < 1700000000ULL || now > command.expiresAt || command.expiresAt - now > 6 ||
            (state != heater_remote::HeaterState::Off && state != heater_remote::HeaterState::Running) ||
            store_.blockedOrDuplicate(command.id)) return false;
        if ((action == CloudAction::ModeAuto && autoMode) || (action == CloudAction::ModeManual && !autoMode)) return false;
        if (!store_.reserve(command.id, action == CloudAction::ModeAuto)) return false;
        strncpy(id_, command.id, sizeof(id_) - 1);
        id_[sizeof(id_) - 1] = '\0';
        action_ = action;
        initialMode_ = autoMode;
        initialValue_ = autoMode ? setpoint : pump;
        baseline_ = radioSequence;
        exactStep_ = command.expectedV1 != 0;
        issued_ = millis();
        tracked_ = true;
        acknowledged_ = false;
        send(action);
        return true;
    }

    void acknowledged(const char* id) {
        if (tracked_ && id && strcmp(id_, id) == 0) acknowledged_ = true;
    }

    // A settings change cannot toggle power. Release its reservation only
    // after a fresh stable response beyond the delivery/confirmation window.
    void retire(bool stable, uint64_t sequence) {
        if (tracked_ && acknowledged_ && stable && sequence > baseline_ &&
            uint32_t(millis() - issued_) >= 15000u && store_.resolve(id_)) tracked_ = false;
    }

    bool observed(bool valid, uint32_t age, uint64_t sequence, bool autoMode, float setpoint, float pump) {
        if (!tracked_ || !acknowledged_ || !valid || age >= 30000u || sequence <= baseline_) return false;
        bool confirmed = false;
        if (action_ == CloudAction::ModeAuto) confirmed = autoMode;
        else if (action_ == CloudAction::ModeManual) confirmed = !autoMode;
        else if (autoMode == initialMode_) {
            const float value = autoMode ? setpoint : pump;
            confirmed = exactStep_ ? value == initialValue_ + (action_ == CloudAction::Up ? 1 : -1)
                                   : (action_ == CloudAction::Up ? value > initialValue_ : value < initialValue_);
        }
        if (!confirmed || !store_.resolve(id_)) return false;
        tracked_ = false;
        return true;
    }

private:
    RemoteCommandStore& store_;
    char id_[129] = {};
    CloudAction action_ = CloudAction::Up;
    uint64_t baseline_ = 0;
    float initialValue_ = 0;
    bool initialMode_ = false;
    bool exactStep_ = false;
    uint32_t issued_ = 0;
    bool tracked_ = false;
    bool acknowledged_ = false;
};
