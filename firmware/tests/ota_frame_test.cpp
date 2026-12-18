#include "../ota_frame.h"
#include <cassert>
#include <cstring>

int main() {
    OtaFrame frame;
    char packet[4104] = {};
    packet[3] = 5;
    packet[6] = 16;
    packet[4103] = 12;
    assert(!frame.feed(2, 0, 4105, packet, 512));
    assert(!frame.feed(2, 0, 4104, packet, 512));
    assert(!frame.feed(2, 513, 4104, packet + 512, 512));
    assert(!frame.feed(2, 0, 4104, packet, 512));
    assert(!frame.feed(3, 512, 4104, packet + 512, 512));
    for (unsigned i = 0; i < 4096; i += 512)
        assert(!frame.feed(4, i, 4104, packet + i, 512));
    assert(frame.feed(4, 4096, 4104, packet + 4096, 8));
    assert(frame.available() && frame.generation() == 4);
    assert(frame.word(0) == 5 && frame.word(4) == 4096);
    assert(frame.length() == 4096 && frame.payload()[4095] == 12);
    assert(!frame.feed(5, 0, 9, packet, 9));
    assert(frame.length() == 4096);
    frame.release();
    assert(!frame.available());
    assert(frame.feed(5, 0, 9, packet, 9));
    assert(frame.length() == 1);
}
