#include "../wifi_recovery.h"
#include <cassert>

using heater_wifi::Recovery;
using Action = Recovery::Action;

int main() {
    heater_wifi::CloudRecovery cloud;
    assert(!cloud.shouldRestart(34000, true));
    assert(cloud.shouldRestart(35000, true));
    assert(!cloud.shouldRestart(59000, false));
    assert(cloud.shouldRestart(60000, false));
    assert(!cloud.fresh(1, 4));
    cloud.observeSession(1, 4);
    assert(!cloud.fresh(1, 4));
    cloud.observeSession(1, 5);
    assert(cloud.fresh(1, 5));
    assert(!cloud.fresh(2, 5));
    cloud.observeSession(2, 5);
    assert(!cloud.fresh(2, 5));
    assert(cloud.fresh(2, 6));
    Recovery r;
    assert(r.poll(0, true, true, false, false, false) == Action::Wait);
    assert(r.poll(1, true, false, false, false, false) == Action::Wait);
    assert(r.poll(15000, true, false, false, false, false) == Action::Wait);
    assert(r.poll(15001, true, false, false, false, false) == Action::Retry);
    assert(r.poll(30001, true, false, false, false, false) == Action::Retry);
    assert(r.poll(45001, true, false, false, false, false) == Action::Setup);
    assert(r.poll(45002, true, false, true, false, false) == Action::Wait);
    assert(r.poll(75002, true, false, true, false, false) == Action::Retry);
    assert(r.poll(105002, true, false, true, false, false) == Action::Retry);
    assert(r.poll(106000, true, true, true, false, false) == Action::Restored);
    assert(r.poll(106001, true, true, false, false, false) == Action::Wait);

    // Stay in station mode during an update, even after 45 seconds.
    for (unsigned i = 0; i <= 5; ++i)
        assert(r.poll(110000 + i*15000, true, false, false, false, true)
               == (i == 0 ? Action::Wait : Action::Retry));
    assert(r.poll(186000, true, true, false, false, true) == Action::Restored);
    assert(r.poll(186001, true, true, false, false, true) == Action::Wait);

    // Never disturb a phone connected to the provisioning AP or a new board.
    assert(r.poll(200000, true, false, true, false, false) == Action::Wait);
    assert(r.poll(240000, true, false, true, true, false) == Action::Wait);
    assert(r.poll(270000, true, true, true, true, false) == Action::Wait);
    assert(r.poll(300000, true, false, true, false, false) == Action::Wait);
    assert(r.poll(340000, false, false, true, false, false) == Action::Wait);
    assert(r.poll(440000, false, false, true, false, false) == Action::Wait);

    // Reconnect across the 32-bit uptime wrap.
    assert(r.poll(UINT32_MAX-4999u, true, false, false, false, false) == Action::Wait);
    assert(r.poll(10000u, true, false, false, false, false) == Action::Retry);
    assert(r.poll(10001u, true, true, false, false, false) == Action::Restored);
}
