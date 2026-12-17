#pragma once

#include <stddef.h>
#include <stdint.h>
#include <string.h>

// Reassembles chunks of a single small text frame. Rejects malformed offsets,
// oversized frames and continuation frames that cannot be safely associated.
class CloudFrameAssembler {
public:
    void reset() { received_ = 0; expected_ = 0; }
    bool feed(uint8_t opcode, size_t offset, size_t total, const char* data, size_t length) {
        if (!data || total == 0 || total >= sizeof(buffer_) || length == 0 || length > total ||
            (opcode != 1 && !(opcode == 0 && received_ > 0))) { reset(); return false; }
        if (offset == 0) {
            if (opcode != 1) { reset(); return false; }
            received_ = 0;
            expected_ = total;
        }
        if (total != expected_ || offset != received_ || length > expected_ - received_) {
            reset(); return false;
        }
        memcpy(buffer_ + received_, data, length);
        received_ += length;
        if (received_ != expected_) return false;
        buffer_[received_] = '\0';
        return true;
    }
    const char* data() const { return buffer_; }
    size_t size() const { return received_; }
private:
    char buffer_[512] = {};
    size_t received_ = 0;
    size_t expected_ = 0;
};
