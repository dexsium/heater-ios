#include "../cloud_frame_assembler.h"
#include <cassert>
#include <cstring>

int main() {
    CloudFrameAssembler frames;
    assert(!frames.feed(1, 0, 5, "he", 2));
    assert(frames.feed(0, 2, 5, "llo", 3));
    assert(frames.size() == 5 && strcmp(frames.data(), "hello") == 0);
    frames.reset();
    assert(!frames.feed(1, 0, 5, "he", 2));
    assert(!frames.feed(0, 3, 5, "llo", 3));
    assert(!frames.feed(0, 2, 5, "llo", 3));
    assert(!frames.feed(1, 0, 512, "x", 1));
    assert(frames.feed(1, 0, 2, "ok", 2));
    frames.reset();
    assert(!frames.feed(0, 0, 2, "ok", 2));
}
