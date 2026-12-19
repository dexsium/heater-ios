#include "../meter_policy.h"
#include <cassert>
#include <cstring>
using namespace meter_policy;

static Result simulate(int pulses, int bin, int level, int other=-1, bool constant=false) {
    Meter m;
    for (unsigned ms = 0; ms < totalMs; ms += 125) {
        for (int i = 0; i < int(bins); ++i) {
            const bool pulse = ms >= quietMs && (constant ||
                ((ms-quietMs)/1500 < unsigned(pulses) && ms%1500 < 350));
            const int signal = (i == bin || i == other) && pulse ? level : -103;
            m.sample(i, ms, i == 2 ? -40 : signal);
        }
    }
    return m.finish();
}
int main() {
    static_assert(khz(17) == 433920 && khz(34) == 434770, "fixed band");
    assert(dbm(0) == -74 && dbm(200) == -102 && dbm(80) == -34);
    assert(word(17) == 1093745u);
    assert(simulate(3, 17, -48).index == 17);
    assert(simulate(8, 24, -45).index == 24);
    assert(!strcmp(simulate(0, 17, -45).phase, "no_signal"));
    assert(!strcmp(simulate(1, 17, -45).phase, "weak"));
    assert(!strcmp(simulate(2, 17, -45).phase, "weak"));
    assert(simulate(9, 17, -95).index < 0);
    assert(simulate(9, 17, -45, -1, true).index < 0);
    assert(!strcmp(simulate(7, 17, -43, 9).phase, "ambiguous"));
    assert(!strcmp(simulate(7, 17, -20).phase, "overload"));
    assert(!strcmp(simulate(7, 0, -55).phase, "edge"));
    Meter empty;
    assert(!strcmp(empty.finish().phase, "insufficient"));
}
