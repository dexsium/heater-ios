#include "../reset_guard.h"
#include <cassert>
#include <string>
#include <map>

struct Journal {
    std::map<std::string, std::string> records;
    bool writeFails = false;
    bool isKey(const char* key) { return records.count(key) > 0; }
    std::string getString(const char* key, const char* fallback) {
        return isKey(key) ? records[key] : fallback;
    }
    size_t putString(const char* key, const std::string& value) {
        if (writeFails) return 0;
        records[key] = value;
        return value.size();
    }
    bool remove(const char* key) { return records.erase(key) == 1; }
};

static void testJournal() {
    using heater_reset::completeJournal;
    for (int failAt = 0; failAt < 5; ++failAt) {
        Journal journal;
        int failure = failAt;
        int step = 0;
        auto clear = [&](const char* name) {
            const char* names[] = {"diesel", "heater-cloud", "heater-cloudcfg"};
            assert(step < 3 && std::string(name) == names[step]);
            return step++ != failure;
        };
        auto restore = [&] { return step++ != failure; };
        assert(completeJournal(journal, clear, restore) && step == 0);
        journal.records["pending"] = "receipt";
        journal.writeFails = failAt == 4;
        assert(!completeJournal(journal, clear, restore));
        assert(journal.isKey("pending") && !journal.isKey("done"));
        failure = -1;
        step = 0;
        journal.writeFails = false;
        assert(completeJournal(journal, clear, restore));
        assert(step == 4 && !journal.isKey("pending") && journal.records["done"] == "receipt");
        assert(completeJournal(journal, clear, restore) && step == 4);
    }
}

int main() {
    testJournal();
    using namespace heater_reset;
    // The bench module has never been radio-paired.
    assert(permitted(false, false, 0, false, false, false));
    assert(!permitted(false, false, 0, false, true, false));
    assert(!permitted(false, false, 0, false, false, true));
    assert(permitted(true, true, 29999, true, false, false));
    assert(!permitted(true, true, 30000, true, false, false));
    assert(!permitted(true, false, 0, true, false, false));
    assert(!permitted(true, true, 0, false, false, false));
    assert(!permitted(true, true, 0, true, true, false));
    assert(!permitted(true, true, 0, true, false, true));
    assert(!challengeValid(false, 0, 50));
    assert(challengeValid(true, UINT32_MAX - 49, 29949));
    assert(!challengeValid(true, UINT32_MAX - 49, 29950));
    std::string proof(64, 'a');
    assert(equalProof(proof.c_str(), proof.c_str(), 64));
    assert(!equalProof(proof.c_str(), proof.c_str(), 63));
    for (size_t i = 0; i < 64; ++i) {
        std::string invalid = proof;
        invalid[i] = 'b';
        assert(!equalProof(proof.c_str(), invalid.c_str(), 64));
    }
}
