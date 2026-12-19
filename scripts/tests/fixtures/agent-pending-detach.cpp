#include "DJAgentBridge.hpp"
#include "DJAgentReadLoop.hpp"
#include "DJVirtualDiskUserClientDispatch.h"
#include <cassert>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>

using Dispatch = DJUserClientDispatch<2>;

static unsigned descriptors() {
    unsigned count = 0;
    for (int fd = 0; fd < 256; ++fd) count += fcntl(fd, F_GETFD) >= 0;
    return count;
}

struct Pending {
    unsigned calls = 0;
    DJReadResult result = DJReadResult::Success;
    size_t count = 99;
    unsigned char bytes[512] = {};
    static void done(void *context, DJReadResult result, const void *data, size_t size) {
        auto &p = *static_cast<Pending *>(context);
        ++p.calls; p.result = result; p.count = size;
        assert((result == DJReadResult::Success) == (data != nullptr));
        if (size) { assert(size == sizeof(p.bytes)); memcpy(p.bytes, data, size); }
    }
};

struct Reader {
    int fd = -1;
    unsigned closes = 0;
};

struct Integration {
    uint64_t now = 100, deadline = 0;
    void (*fire)(void *) = nullptr;
    void *timerContext = nullptr;
    DJReadIdentities identities;
    Reader reader;
    struct Delivered { DJReadRequest request; void *endpoint; };
    Delivered delivered[8] = {};
    unsigned sends = 0, releases = 0, readerCloses = 0, mountCalls = 0;
    unsigned unmountCalls = 0, serviceReleases = 0;
    void *released = nullptr;
    int token = 0;
    Dispatch dispatch;
    DJAgentReadLoop loop;
    DJAgentAttachment *attachment = nullptr;
    unsigned mounts = 0, unmounts = 0, closes = 0;
    DJAttachmentResult attachResult = DJAttachmentResult::Detached;
    char device[32] = {};

    Integration() : dispatch(identities, dispatchPlatform()), loop(loopHooks()) {}

    void *endpointToken() { return &token; }
    static uint64_t clock(void *p) { return static_cast<Integration *>(p)->now; }
    static bool arm(void *p, uint64_t deadline, void (*fire)(void *), void *argument) {
        auto &s = *static_cast<Integration *>(p);
        s.deadline = deadline; s.fire = fire; s.timerContext = argument;
        return true;
    }
    static void cancel(void *p) { static_cast<Integration *>(p)->deadline = 0; }
    static bool deliver(void *p, void *endpoint, const DJReadRequest &request) {
        auto &s = *static_cast<Integration *>(p);
        if (s.sends < 8) s.delivered[s.sends] = {request, endpoint};
        ++s.sends;
        return true;
    }
    static void release(void *p, void *endpoint) {
        auto &s = *static_cast<Integration *>(p);
        ++s.releases; s.released = endpoint;
    }
    Dispatch::Platform dispatchPlatform() {
        return {this, clock, arm, cancel, deliver, release};
    }

    static bool authorizeHook(const char *, int proof) { return proof >= 0; }
    static DJAgentImageReader *open(void *p, int proof, DJAgentImageGeometry *geometry) {
        auto &s = *static_cast<Integration *>(p);
        s.reader.fd = dup(proof);
        assert(s.reader.fd >= 0);
        *geometry = {65536, 512, 0};
        return reinterpret_cast<DJAgentImageReader *>(&s.reader);
    }
    static int read(const DJAgentImageReader *reader, uint64_t offset, void *out, size_t size) {
        (void)reader;
        auto *bytes = static_cast<unsigned char *>(out);
        for (size_t i = 0; i < size; ++i) bytes[i] = (offset + i) % 251;
        return 0;
    }
    static void closeReader(DJAgentImageReader *reader) {
        auto *r = reinterpret_cast<Reader *>(reader);
        assert(r->fd >= 0 && close(r->fd) == 0);
        r->fd = -1;
        ++r->closes;
    }
    static bool connect(void *p, DJAgentReadLoop *, uint64_t version, uint64_t identity,
                        uint64_t virtualSize) {
        auto &s = *static_cast<Integration *>(p);
        const uint64_t scalars[3] = {version, identity, virtualSize};
        DJDispatchArguments a = {};
        a.scalarInput = scalars; a.scalarInputCount = 3;
        a.completion = s.endpointToken();
        return s.dispatch.externalMethod(kDJSelectorConnectReadEndpoint, a) ==
               DJDispatchResult::Success;
    }
    static bool reply(void *p, const uint64_t *scalars, uint32_t count,
                      const void *bytes, size_t size) {
        auto &s = *static_cast<Integration *>(p);
        DJDispatchArguments a = {};
        a.scalarInput = scalars; a.scalarInputCount = count;
        a.payload = bytes; a.payloadSize = size;
        return s.dispatch.externalMethod(kDJSelectorDeliverReadReply, a) ==
               DJDispatchResult::Success;
    }
    static void disconnect(void *p) {
        auto &s = *static_cast<Integration *>(p);
        DJDispatchArguments a = {};
        assert(s.dispatch.externalMethod(kDJSelectorDisconnectReadEndpoint, a) ==
               DJDispatchResult::Success);
    }
    DJAgentReadHooks loopHooks() {
        return {this, authorizeHook, open, read, closeReader, clock, connect, reply, disconnect};
    }

    static bool authorizeBridge(void *, const char *, int) { return true; }
    static uint32_t discover(void *) { return 1; }
    static void releaseService(void *p, uint32_t service) {
        assert(service == 1);
        ++static_cast<Integration *>(p)->serviceReleases;
    }
    static void *openBridge(void *p, uint32_t service, const DJMountRequest *mount,
                            int proof, uint64_t identity) {
        auto &s = *static_cast<Integration *>(p);
        assert(service == 1);
        return s.loop.start(*mount, proof, identity) ? &s : nullptr;
    }
    static void closeBridge(void *p, void *) { static_cast<Integration *>(p)->loop.stop(); }
    static int32_t callBridge(void *p, void *, uint64_t selector, const uint64_t *input,
                              uint32_t inputCount, const void *structure, size_t,
                              uint64_t *output, uint32_t *outputCount) {
        auto &s = *static_cast<Integration *>(p);
        if (selector == kDJSelectorMountImage) {
            assert(inputCount == 1 && input[0] == 7 && structure);
            ++s.mountCalls;
            if (!output || !outputCount || *outputCount < 1) return int32_t(0xe00002c2);
            output[0] = input[0]; *outputCount = 1;
            return 0;
        }
        assert(selector == kDJSelectorUnmountImage);
        assert(inputCount == 1 && input[0] == 7);
        ++s.unmountCalls;
        return 0;
    }
    DJAgentBridgePlatform bridgePlatform() {
        return {this, authorizeBridge, discover, releaseService, openBridge, closeBridge, callBridge};
    }

    static uint64_t attachClock(void *p) { return static_cast<Integration *>(p)->now; }
    static bool attachArm(void *p, uint64_t deadline, void (*fire)(void *), void *argument) {
        return arm(p, deadline, fire, argument);
    }
    static void attachCancel(void *p) { cancel(p); }
    static bool unmount(void *p, uint64_t id, uint64_t attempt, const char *device) {
        auto &s = *static_cast<Integration *>(p);
        assert(id == 7);
        assert(device && std::strcmp(device, "/dev/disk42") == 0);
        s.unmounts++;
        s.attachment->unmounted(id, attempt, true);
        return true;
    }
    DJAgentAttachment::Hooks attachmentHooks() {
        return {this, attachClock, attachArm, attachCancel, nullptr, unmount, nullptr, nullptr};
    }
    static void attached(void *p, DJAttachmentResult result, const char *device) {
        auto &s = *static_cast<Integration *>(p);
        s.attachResult = result;
        s.device[0] = '\0';
        if (device) std::strcpy(s.device, device);
    }

    void appear(uint64_t identity = 7) {
        static const char name[] = "/dev/disk42";
        attachment->appeared(identity, name, sizeof(name));
    }
    bool submitRead(Pending &pending, uint64_t mediaOffset, uint64_t deadlineNow) {
        const DJMountGeometry geometry = {0, 65536, 512};
        return dispatch.submit(geometry, 7, mediaOffset, 512, deadlineNow,
                               Pending::done, &pending);
    }
    void stopTimers() {
        fire = nullptr;
        timerContext = nullptr;
        deadline = 0;
    }
};

static int makeFileAndPipe(int &borrowed) {
    int descriptors[2];
    assert(pipe(descriptors) == 0);
    borrowed = descriptors[0];
    return descriptors[1];
}

int main() {
    // Closing the backend while reads are pending fails them once, then closes
    // the reader and its duplicated backing descriptor within the deadline.
    {
        int borrowed = -1;
        const int keep = makeFileAndPipe(borrowed);
        const unsigned baseline = descriptors();
        Integration i;
        DJMountRequest mount = {};
        std::strcpy(mount.path, "/image.qcow2");
        mount.blockSize = 512;
        assert(i.loop.start(mount, borrowed, 7));
        assert(i.reader.fd >= 0 && descriptors() == baseline + 1);
        Pending first, second;
        assert(i.submitRead(first, 0, 1000));
        assert(i.submitRead(second, 512, 2000));
        assert(i.dispatch.pendingCount() == 2 && i.sends == 2);
        assert(first.calls == 0 && second.calls == 0);
        const uint64_t deadline = i.deadline;
        i.loop.stop();
        assert(first.calls == 1 && first.result == DJReadResult::Disconnected && first.count == 0);
        assert(second.calls == 1 && second.result == DJReadResult::Disconnected && second.count == 0);
        assert(first.bytes[0] == 0 && second.bytes[0] == 0);
        assert(i.dispatch.pendingCount() == 0 && i.releases == 1 && i.released == i.endpointToken());
        assert(i.reader.closes == 1 && i.reader.fd == -1);
        assert(descriptors() == baseline);
        assert(i.now <= (deadline ? deadline : i.now));
        i.stopTimers();
        assert(close(borrowed) == 0 && close(keep) == 0);
    }

    // Detaching through the owned bridge lifecycle while reads are pending
    // completes each with an error, releases the reader and backing descriptor,
    // and keeps the caller's own descriptor open.
    {
        int borrowed = -1;
        const int keep = makeFileAndPipe(borrowed);
        const unsigned baseline = descriptors();
        Integration i;
        DJAgentBridge bridge(3, 7, i.bridgePlatform(), i.attachmentHooks());
        i.attachment = &bridge.lifecycle();
        DJMountRequest mount = {};
        std::strcpy(mount.path, "/image.qcow2");
        mount.blockSize = 512;
        assert(bridge.attach(mount, borrowed, 50, Integration::attached, &i));
        i.appear();
        assert(i.attachResult == DJAttachmentResult::Attached);
        assert(std::strcmp(i.device, "/dev/disk42") == 0);
        assert(i.reader.fd >= 0 && descriptors() == baseline + 1);
        Pending first, second;
        assert(i.submitRead(first, 0, 1000));
        assert(i.submitRead(second, 512, 2000));
        assert(i.dispatch.pendingCount() == 2 && i.sends == 2);
        struct Detach {
            unsigned calls = 0;
            DJAttachmentResult result = DJAttachmentResult::Attached;
            static void done(void *p, DJAttachmentResult result, const char *device) {
                auto &d = *static_cast<Detach *>(p);
                ++d.calls; d.result = result;
                assert(!device);
            }
        } detached;
        const uint64_t detachDeadline = i.now + DJAgentAttachment::maxWaitNanoseconds;
        assert(bridge.lifecycle().detach(3, 7, Detach::done, &detached));
        assert(detached.calls == 1 && detached.result == DJAttachmentResult::Detached);
        assert(first.calls == 1 && first.result == DJReadResult::Disconnected && first.count == 0);
        assert(second.calls == 1 && second.result == DJReadResult::Disconnected && second.count == 0);
        assert(i.dispatch.pendingCount() == 0 && i.releases == 1);
        assert(i.reader.closes == 1 && i.reader.fd == -1);
        assert(descriptors() == baseline);
        assert(i.mountCalls == 1 && i.unmountCalls == 1 && i.serviceReleases == 1);
        assert(i.now <= detachDeadline);
        assert(fcntl(borrowed, F_GETFD) >= 0);
        i.stopTimers();
        assert(close(borrowed) == 0 && close(keep) == 0);
    }
    return 0;
}
