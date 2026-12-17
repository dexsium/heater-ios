#include "../remote_power_guard.h"
#include <cassert>

using namespace heater_remote;

int main() {
    assert(decidePower(true, true, 0, HeaterState::Off, true, false) == PowerDecision::SendToggle);
    assert(decidePower(true, true, 0, HeaterState::Running, false, false) == PowerDecision::SendToggle);
    assert(decidePower(true, true, 0, HeaterState::Running, true, false) == PowerDecision::AlreadySet);
    assert(decidePower(true, true, 0, HeaterState::Off, false, false) == PowerDecision::AlreadySet);
    assert(decidePower(false, true, 0, HeaterState::Off, true, false) == PowerDecision::Reject);
    assert(decidePower(true, false, 0, HeaterState::Off, true, false) == PowerDecision::Reject);
    assert(decidePower(true, true, 30000, HeaterState::Off, true, false) == PowerDecision::Reject);
    assert(decidePower(true, true, 29999, HeaterState::Off, true, true) == PowerDecision::Reject);
    assert(decidePower(true, true, 0, HeaterState::Transitional, true, false) == PowerDecision::Reject);
    assert(decidePower(true, true, 0, HeaterState::Unknown, true, false) == PowerDecision::Reject);
}
