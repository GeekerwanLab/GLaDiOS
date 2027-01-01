// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#include <cassert>
#include <cstdint>
#include <cstring>

namespace {
// Exercise the Darwin arm64 call boundary from a separate C++ translation
// unit. These are the prefixes of the two interfaces used by this fixture.
struct Account { uint64_t value; };
struct User {
    virtual int32_t handle() = 0;
    virtual bool online() = 0;
    virtual Account account() = 0;
};
struct Apps {
    virtual bool subscribed() = 0;
    virtual bool restricted() = 0;
    virtual bool cafe() = 0;
    virtual bool banned() = 0;
    virtual const char *language() = 0;
    virtual const char *languages() = 0;
    virtual bool subscribedTo(uint32_t app) = 0;
    virtual bool installedDLC(uint32_t app) = 0;
};
struct Stats {
    virtual bool readInt(const char *, int32_t *) = 0;
    virtual bool readFloat(const char *, float *) = 0;
    virtual bool writeInt(const char *, int32_t) = 0;
    virtual bool writeFloat(const char *, float) = 0;
    virtual bool average(const char *, float, double) = 0;
    virtual bool achievement(const char *, bool *) = 0;
    virtual bool set(const char *) = 0;
    virtual bool clear(const char *) = 0;
    virtual bool stamp(const char *, bool *, uint32_t *) = 0;
    virtual bool store() = 0;
    virtual int32_t icon(const char *) = 0;
    virtual const char *label(const char *, const char *) = 0;
    virtual bool progress(const char *, uint32_t, uint32_t) = 0;
    virtual uint32_t count() = 0;
    virtual const char *name(uint32_t) = 0;
    virtual uint64_t request(Account) = 0;
    virtual bool userInt(Account, const char *, int32_t *) = 0;
};

// The game owns the callback. Its registered flag and ID follow the vptr.
struct Listener {
    virtual void run(void *data) = 0;
    virtual void result(void *, bool, uint64_t) = 0;
    virtual int32_t size() = 0;
    uint8_t flags = 0;
    int32_t id = 0;
};
struct Connected final : Listener {
    int count = 0;
    void run(void *data) override { assert(data && id == 101); ++count; }
    void result(void *, bool, uint64_t) override { assert(false); }
    int32_t size() override { return 1; }
};
struct StatsResult final : Listener {
    uint64_t call = 0;
    int count = 0;
    void run(void *) override { assert(false); }
    void result(void *data, bool failed, uint64_t handle) override {
        assert(handle == call && !failed && data);
        ++count;
    }
    int32_t size() override { return 20; }
};
}

extern "C" void checkControlABI(void *(*resolve)(const char *), uint64_t player, uint32_t app) {
    auto handle = reinterpret_cast<int32_t (*)()>(resolve("SteamAPI_GetHSteamUser"));
    auto find = reinterpret_cast<void *(*)(int32_t, const char *)>(resolve("SteamInternal_FindOrCreateUserInterface"));
    assert(handle && handle() && find);
    auto user = static_cast<User *>(find(handle(), "SteamUser023"));
    auto apps = static_cast<Apps *>(find(handle(), "STEAMAPPS_INTERFACE_VERSION008"));
    assert(user && user->handle() == handle() && user->online() && user->account().value == player);
    assert(apps && apps->subscribed() && apps->subscribedTo(app) && !apps->subscribedTo(app + 1));
    assert(!std::strcmp(apps->language(), "english") && !apps->installedDLC(app + 1));

    auto add = reinterpret_cast<void (*)(Listener *, int32_t)>(resolve("SteamAPI_RegisterCallback"));
    auto remove = reinterpret_cast<void (*)(Listener *)>(resolve("SteamAPI_UnregisterCallback"));
    auto dispatch = reinterpret_cast<void (*)()>(resolve("SteamAPI_RunCallbacks"));
    assert(add && remove && dispatch);
    Connected receiver;
    add(&receiver, 101);
    assert(receiver.flags == 1 && receiver.id == 101);
    auto counters = static_cast<Stats *>(find(handle(), "STEAMUSERSTATS_INTERFACE_VERSION013"));
    auto watch = reinterpret_cast<void (*)(Listener *, uint64_t)>(resolve("SteamAPI_RegisterCallResult"));
    int32_t value = -7;
    assert(counters && watch && !counters->request({player + 1}));
    StatsResult reply;
    reply.id = 1101;
    reply.call = counters->request({player});
    assert(reply.call && reply.call == counters->request({player}));
    assert(!counters->userInt({player}, "sample", &value) && value == -7);
    watch(&reply, reply.call);
    dispatch();
    dispatch();
    assert(reply.count == 1 && counters->userInt({player}, "sample", &value) && value == 42);
    assert(!counters->userInt({player}, "unknown", &value) && value == 42);
    assert(receiver.count == 1);
    remove(&receiver);
    assert(!receiver.flags);
}
