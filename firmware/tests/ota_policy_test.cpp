#include "../ota_policy.h"
#include <cassert>
int main() {
    using namespace ota_policy;
    assert(permit(true, true, true, 9999, false, true, true));
    assert(!permit(true, true, true, 10000, false, true, true));
    assert(!permit(true, true, true, 0, false, true, false));
    assert(!permit(true, true, false, 0, false, true, true));
    assert(!permit(true, true, true, 0, false, false, true));
    assert(!permit(true, true, true, 0, true, false, true));
    assert(!permit(true, false, false, 0, false, false, true));
    assert(!permit(false, true, true, 0, false, true, true));
    assert(permit(false, true, true, 29999, true, false, true));
    assert(!permit(false, true, true, 30000, true, false, true));
    assert(permit(false, false, false, 0, false, false, false));
    assert(confirmBoot(false, false, 0));
    assert(!confirmBoot(true, false, 0));
    assert(!confirmBoot(true, true, 10000));
    assert(confirmBoot(true, true, 123));
}
