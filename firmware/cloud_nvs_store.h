#pragma once

#include <Preferences.h>
#include "cloud_power_executor.h"

// Device-side command reservation. One record is committed to NVS before RF.
// Full replay protection also requires the authenticated server's durable ledger.
class NvsRemoteCommandStore final : public RemoteCommandStore {
public:
    bool begin() { ready_ = preferences_.begin("heater-cloud", false); return ready_; }

    bool blockedOrDuplicate(const char* id) override {
        if (!ready_ || !id || !*id) return true;
        if (!preferences_.isKey("command")) return false;
        String old = preferences_.getString("command", "");
        if (old.length() < 5 || old[1] != ':' || old[3] != ':' || (old[0] != 'P' && old[0] != 'D') ||
            (old[2] != '0' && old[2] != '1')) return true;
        return old[0] == 'P' || old.substring(4) == id;
    }

    bool reserve(const char* id, bool desiredOn) override {
        if (blockedOrDuplicate(id)) return false;
        String record = String("P:") + (desiredOn ? "1:" : "0:") + id;
        return preferences_.putString("command", record) == record.length() &&
               preferences_.getString("command", "") == record;
    }

    bool resolve(const char* id) override {
        if (!ready_ || !id) return false;
        String record = preferences_.getString("command", "");
        if (record.length() < 5 || record[0] != 'P' || record[1] != ':' || record[3] != ':' ||
            record.substring(4) != id) return false;
        record.setCharAt(0, 'D');
        return preferences_.putString("command", record) == record.length() &&
               preferences_.getString("command", "") == record;
    }

    bool reconcile(const char* id) {
        if (!ready_ || !id) return false;
        if (!preferences_.isKey("command")) return true;
        String record = preferences_.getString("command", "");
        if (record.length() < 5 || record[1] != ':' || record[3] != ':' || (record[2] != '0' && record[2] != '1')) return false;
        if (record[0] == 'D') return true;
        return record[0] == 'P' && record.substring(4) == id && resolve(id);
    }

private:
    Preferences preferences_;
    bool ready_ = false;
};
