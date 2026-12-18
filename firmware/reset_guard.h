#pragma once
#include <stdint.h>
#include <stddef.h>

namespace heater_reset {
inline bool permitted(bool paired, bool valid, uint32_t age, bool off,
                      bool pending, bool switchingWiFi) {
    return !pending && !switchingWiFi && (!paired || (valid && age < 30000u && off));
}

inline bool challengeValid(bool issued, uint32_t since, uint32_t now) {
    return issued && uint32_t(now - since) < 30000u;
}

inline bool equalProof(const char* expected, const char* actual, size_t length) {
    if (!expected || !actual || length != 64) return false;
    volatile unsigned char diff = 0;
    for (size_t i = 0; i < 64; ++i) diff |= expected[i] ^ actual[i];
    return diff == 0;
}

// Keep the pending marker through every step, including a failed SDK reset.
// No completion receipt can be read by the app until all steps succeed.
template <typename Journal, typename Clear, typename Restore>
bool completeJournal(Journal& journal, Clear clear, Restore restore) {
    if (!journal.isKey("pending")) return true;
    const auto receipt = journal.getString("pending", "");
    if (receipt.length() == 0 || !clear("diesel") || !clear("heater-cloud") ||
        !clear("heater-cloudcfg") || !restore()) return false;
    if (journal.putString("done", receipt) != receipt.length() ||
        journal.getString("done", "") != receipt) return false;
    return journal.remove("pending");
}
}
