// The HAL host cannot use the client-side CoreAudio API. The real-time
// callback only touches preallocated memory and never waits for a writer.
#include "Transport.h"
#include "SenderPublic.h"
#include <Security/Security.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <sched.h>
#include <time.h>

enum { kHeader = 16, kWireSamples = 1920, kCapacity = 14400, kCycle = 16384 };
static const uint64_t kExpiryNS = 300000000;
static struct {
    Float32 ring[kCapacity], previous[kCycle];
    UInt32 read, count, previousCount;
    Float64 previousTime;
    uint64_t stamp;
} q;
static atomic_flag gate = ATOMIC_FLAG_INIT;

// Only the control thread can wait. The renderer uses a single try.
static void enter(void) {
    while (atomic_flag_test_and_set_explicit(&gate, memory_order_acquire)) sched_yield();
}
static void leave(void) { atomic_flag_clear_explicit(&gate, memory_order_release); }
static void discard(void) {
    q.read = q.count = q.previousCount = 0;
    memset(q.ring, 0, sizeof q.ring);
    memset(q.previous, 0, sizeof q.previous);
}
void DFResetReader(void) {
    enter();
    discard();  // Keep the signed high-water mark across IO restarts.
    leave();
}

// No filesystem, network, Keychain or Bluetooth access in the plug-in.
// Do not rely on a PID alone: the HAL host may forward requests as pid 0.
static bool authentic(const UInt8 *bytes, CFIndex length, CFIndex bodySize) {
    if (length < bodySize + 8 || length > bodySize + 72) return false;
    const void *names[] = { kSecAttrKeyType, kSecAttrKeyClass };
    const void *values[] = { kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClassPublic };
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, names, values, 2, NULL, NULL);
    CFDataRef pk = CFDataCreate(NULL, kSenderPublic, sizeof kSenderPublic);
    SecKeyRef key = SecKeyCreateWithData(pk, attrs, NULL);
    CFRelease(pk);
    CFRelease(attrs);
    if (!key) return false;
    CFDataRef body = CFDataCreate(NULL, bytes, bodySize);
    CFDataRef signature = CFDataCreate(NULL, bytes + bodySize, length - bodySize);
    bool ok = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
                                    body, signature, NULL);
    CFRelease(signature);
    CFRelease(body);
    CFRelease(key);
    return ok;
}

OSStatus DFWritePacket(pid_t pid, CFDataRef packet) {
    (void)pid;
    if (!packet || CFGetTypeID(packet) != CFDataGetTypeID()) return kAudioHardwareIllegalOperationError;
    const CFIndex size = CFDataGetLength(packet);
    if (size < kHeader || size > kHeader + 2*kWireSamples + 72) return kAudioHardwareBadPropertySizeError;
    const UInt8 *p = CFDataGetBytePtr(packet);
    if (!p || memcmp(p, "DFM1", 4) || p[4] > 1 || p[5] || p[6] || p[7])
        return kAudioHardwareIllegalOperationError;
    const bool audio = p[4] == 1;
    const CFIndex body = kHeader + (audio ? kWireSamples * 2 : 0);
    if (!authentic(p, size, body)) return kAudioDevicePermissionsError;
    uint64_t sent;
    memcpy(&sent, p + 8, sizeof sent);
    sent = CFSwapInt64LittleToHost(sent);
    // Convert outside the critical section. Interpolate 16 kHz -> 48 kHz.
    Float32 block[kWireSamples*3];
    if (audio) {
        for (int i = 0; i < kWireSamples; i++) {
            const UInt8 *s = p + kHeader + i*2;
            const float a = (int16_t)(s[0] | s[1]<<8) / 32768.0f;
            const float b = i+1 < kWireSamples ? (int16_t)(s[2] | s[3]<<8) / 32768.0f : a;
            block[3*i] = a;
            block[3*i+1] = (a + a + b) / 3;
            block[3*i+2] = (a + b + b) / 3;
        }
    }
    enter();
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (sent <= q.stamp || sent > now || now - sent >= kExpiryNS) {
        leave();
        return kAudioHardwareIllegalOperationError;
    }
    if (!audio || now - q.stamp >= kExpiryNS) discard();
    q.stamp = sent;
    if (audio) {
        const UInt32 n = 3 * kWireSamples;
        if (q.count + n > kCapacity) {
            q.read = (q.read + q.count + n - kCapacity) % kCapacity;
            q.count = kCapacity - n;
        }
        const UInt32 tail = (q.read + q.count) % kCapacity;
        const UInt32 first = n < kCapacity - tail ? n : kCapacity - tail;
        memcpy(q.ring + tail, block, first * sizeof(Float32));
        memcpy(q.ring, block + first, (n - first) * sizeof(Float32));
        q.count += n;
    }
    leave();
    return noErr;
}

void DFReadInput(Float32 *out, UInt32 frames, Float64 sampleTime) {
    if (!out || frames == 0) return;
    memset(out, 0, (size_t)frames * sizeof *out);
    if (!isfinite(sampleTime) || frames > kCycle ||
        atomic_flag_test_and_set_explicit(&gate, memory_order_acquire)) return;
    const uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (now - q.stamp >= kExpiryNS) {
        if (q.count || q.previousCount) discard();
    } else if (q.previousCount == frames && q.previousTime == sampleTime) {
        memcpy(out, q.previous, frames * sizeof *out);
    } else {
        const UInt32 n = frames < q.count ? frames : q.count;
        const UInt32 first = n < kCapacity - q.read ? n : kCapacity - q.read;
        memcpy(out, q.ring + q.read, first * sizeof *out);
        memcpy(out + first, q.ring, (n - first) * sizeof *out);
        q.read = (q.read + n) % kCapacity;
        q.count -= n;
        q.previousCount = frames;
        q.previousTime = sampleTime;
        memcpy(q.previous, out, frames * sizeof *out);
    }
    leave();
}
