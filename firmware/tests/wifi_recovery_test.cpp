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
    heater_wifi::GatewayRecovery gateway;
    // A router that always filters ICMP, a healthy cloud, a responding router,
    // or a blocked interval (OTA, provisioning) must not trigger Wi-Fi reset.
    assert(!gateway.poll(0, true, false, 0, 0));
    assert(!gateway.poll(25000, true, false, 0, 5));
    assert(!gateway.poll(26000, true, false, 1, 5));
    assert(!gateway.poll(51000, true, false, 2, 9));
    assert(!gateway.poll(76000, true, true, 2, 14));
    assert(!gateway.poll(77000, true, false, 2, 14));
    assert(!gateway.poll(99000, false, false, 2, 18));
    assert(!gateway.poll(100000, true, false, 2, 18));
    assert(!gateway.poll(119999, true, false, 2, 22));
    assert(gateway.poll(120000, true, false, 2, 22));
    assert(!gateway.poll(160000, true, false, 2, 30));
    assert(!gateway.poll(299999, true, false, 2, 58));
    assert(!gateway.poll(300000, true, false, 3, 60));
    assert(!gateway.poll(321000, true, false, 3, 63));
    assert(gateway.poll(325000, true, false, 3, 64));
    heater_wifi::GatewayRecovery wrap;
    assert(!wrap.poll(UINT32_MAX-9999u, true, false, 1, 0));
    assert(wrap.poll(10000, true, false, 1, 4));

    heater_wifi::CompatibilityWindow profile;
    assert(!profile.fallback(true, true, 1, 0));
    assert(!profile.fallback(true, true, 10, 11)); // Live server despite lost probes
    assert(!profile.fallback(true, false, 29, 12)); // Healthy local network
    assert(!profile.fallback(false, false, 32, 29)); // Update in progress
    assert(!profile.fallback(true, true, 32, 29));
    assert(!profile.fallback(true, false, 40, 32));
    assert(profile.fallback(true, true, 48, 33));
    assert(!profile.fallback(true, false, 59, 42)); // No oscillation
    heater_wifi::CompatibilityWindow filtered;
    assert(!filtered.fallback(true, true, 0, 0));
    assert(!filtered.fallback(true, false, 0, 20));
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
