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
    // Replay of build 16. Four misses in 20s used to force a slow rejoin.
    assert(!gateway.poll(120000, true, false, 2, 22));
    assert(!gateway.poll(180000, true, false, 2, 34));
    assert(!gateway.poll(189999, true, false, 2, 36));
    // A reply or an OTA / provisioning window resets the whole streak.
    assert(!gateway.poll(190000, true, false, 3, 36));
    assert(!gateway.poll(280000, false, false, 3, 54));
    assert(!gateway.poll(290000, true, false, 3, 54));
    assert(!gateway.poll(380000, true, false, 3, 69));
    assert(gateway.poll(385000, true, false, 3, 70));
    // No repeated forced disconnect after cooldown, including brief recovery.
    assert(!gateway.poll(600000, true, false, 3, 111));
    assert(!gateway.poll(700000, true, false, 3, 131));
    assert(!gateway.poll(701000, true, true, 4, 131));
    assert(!gateway.poll(760999, true, true, 5, 132));
    assert(!gateway.poll(761000, true, false, 5, 132));
    assert(!gateway.poll(861000, true, false, 5, 152));
    assert(!gateway.poll(862000, true, true, 6, 152));
    assert(!gateway.poll(922000, true, true, 7, 152));
    assert(!gateway.poll(923000, true, false, 7, 152));
    assert(gateway.poll(1013000, true, false, 7, 170));
    // The AP comes back quickly, but the cooldown still protects it.
    heater_wifi::GatewayRecovery quick;
    assert(!quick.poll(0, true, false, 5, 0));
    assert(quick.poll(90000, true, false, 5, 18));
    assert(!quick.poll(91000, true, true, 6, 18));
    assert(!quick.poll(151000, true, true, 18, 18));
    assert(!quick.poll(152000, true, false, 18, 18));
    assert(!quick.poll(269999, true, false, 18, 41));
    assert(!quick.poll(270000, true, false, 18, 42));
    assert(!quick.poll(360000, true, true, 18, 60));
    assert(!quick.poll(361000, true, false, 18, 60));
    assert(quick.poll(451000, true, false, 18, 78));

    heater_wifi::GatewayRecovery wrap;
    assert(!wrap.poll(UINT32_MAX-49999u, true, false, 1, 0));
    assert(wrap.poll(40000u, true, false, 1, 18));

    heater_wifi::GatewayRecovery retry;
    assert(!retry.poll(0, true, false, 3, 0));
    assert(retry.poll(90000, true, false, 3, 18));
    assert(!retry.poll(689999, true, false, 3, 138));
    assert(!retry.poll(690000, true, false, 3, 138));
    assert(!retry.poll(779999, true, false, 3, 156));
    assert(retry.poll(780000, true, false, 3, 156));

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
