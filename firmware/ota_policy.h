#pragma once
#include <stdint.h>

namespace ota_policy {
// A live install requires explicit approval for that mode. Never change
// modes silently if the heater is started or stopped by another remote.
inline bool permit(bool live, bool paired, bool valid, uint32_t age, bool off,
                   bool running, bool healthy) {
    if (!paired) return !live;
    if (!valid) return false;
    return live ? running && healthy && age < 10000u : off && age < 30000u;
}
inline bool confirmBoot(bool paired, bool valid, uint32_t age) {
    return !paired || (valid && age < 10000u);
}
}
