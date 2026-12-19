#include "../cloud_power_executor.h"
#include <cassert>
#include <string>

struct FakeStore : RemoteCommandStore {
    std::string id;
    bool pending = false;
    bool fail = false;
    bool blockedOrDuplicate(const char* value) override { return pending || id == value; }
    bool reserve(const char* value, bool) override {
        if (fail) return false;
        id = value; pending = true; return true;
    }
    bool resolve(const char* value) override {
        if (fail || id != value || !pending) return false;
        pending = false; return true;
    }
};
int sends = 0;
void sendPower() { ++sends; }

int main() {
    using heater_remote::HeaterState;
    FakeStore store;
    RemotePowerExecutor executor(store);
    const uint64_t now = 1800000000;
    assert(!executor.attempt("a", true, now + 5, now, true, true, true, 30000, HeaterState::Off, 7, sendPower));
    assert(!executor.attempt("a", true, now - 1, now, true, true, true, 0, HeaterState::Off, 7, sendPower));
    store.fail = true;
    assert(!executor.attempt("a", true, now + 5, now, true, true, true, 0, HeaterState::Off, 7, sendPower));
    assert(sends == 0);
    store.fail = false;
    assert(executor.attempt("a", true, now + 5, now, true, true, true, 0, HeaterState::Off, 7, sendPower));
    assert(sends == 1 && store.pending);
    assert(!executor.attempt("a", true, now + 5, now, true, true, true, 0, HeaterState::Off, 7, sendPower));
    assert(!executor.observed(true, 0, HeaterState::Running, 8)); // No acknowledgement.
    executor.acknowledged("a");
    assert(!executor.observed(true, 0, HeaterState::Running, 7)); // No new radio frame.
    assert(!executor.observed(true, 0, HeaterState::Off, 8));
    assert(executor.observed(true, 0, HeaterState::Running, 8));
    assert(!store.pending && store.id == "a");
    assert(!executor.attempt("a", false, now + 5, now, true, true, true, 0, HeaterState::Running, 9, sendPower));
    assert(executor.attempt("b", false, now + 5, now, true, true, true, 0, HeaterState::Running, 9, sendPower));
    RemotePowerExecutor afterRestart(store);
    assert(!afterRestart.attempt("c", true, now + 5, now, true, true, true, 0, HeaterState::Off, 10, sendPower));
    assert(!afterRestart.observed(true, 0, HeaterState::Off, 10));
    executor.acknowledged("b");
    // A confirmed purge is not confirmation that the heater has stopped.
    assert(!executor.observed(true, 0, HeaterState::Transitional, 10));
    assert(!executor.observed(true, 0, HeaterState::Transitional, 11));
    assert(store.pending && sends == 2);
    assert(executor.observed(true, 0, HeaterState::Off, 12));
    assert(!store.pending && sends == 2);
}
