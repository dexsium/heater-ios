#pragma once

#include <stdint.h>
#include <stddef.h>
#include <atomic>
#include <string.h>

// One producer (WS task), one consumer (loop). A published packet is
// immutable until release(). Never parse partial or cross-session images.
class OtaFrame {
    uint8_t bytes_[4096 + 8];
    size_t used_ = 0, total_ = 0;
    uint32_t session_ = 0;
    std::atomic<bool> ready_{false};
public:
    bool feed(uint32_t generation, size_t offset, size_t total, const char* data, size_t count) {
        if (ready_.load()) return false;
        if (offset == 0) {
            used_ = 0;
            total_ = total;
            session_ = generation;
        }
        if (!data || !count || total < 9 || total > sizeof(bytes_) || total != total_ ||
            offset != used_ || session_ != generation || offset > total || count > total - offset) {
            total_ = 0;
            return false;
        }
        memcpy(bytes_ + offset, data, count);
        used_ += count;
        if (used_ == total_) { ready_.store(true); return true; }
        return false;
    }
    bool available() const { return ready_.load(); }
    void release() { ready_.store(false); }
    uint32_t generation() const { return session_; }
    uint32_t word(size_t i) const {
        return (uint32_t(bytes_[i]) << 24) | (uint32_t(bytes_[i+1]) << 16) |
               (uint32_t(bytes_[i+2]) << 8) | uint32_t(bytes_[i+3]);
    }
    const uint8_t* payload() const { return bytes_ + 8; }
    size_t length() const { return total_ - 8; }
};
