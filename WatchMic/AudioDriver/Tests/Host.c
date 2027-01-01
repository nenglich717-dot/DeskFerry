// The entire host is this process. No client HAL API, system device or real microphone.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "Sign.h"

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Host.c:%d: check failed: %s\n", __LINE__, #expr); exit(1); \
} } while (0)

enum {
    plugin = kAudioObjectPlugInObject, device = 2, stream = 3, clientID = 44,
    global = kAudioObjectPropertyScopeGlobal, input = kAudioObjectPropertyScopeInput,
    output = kAudioObjectPropertyScopeOutput, packetKey = 'dfpc',
    readInput = kAudioServerPlugInIOOperationReadInput, frames = 480,
    header = 16, packetSize = header + 3840
};
static AudioServerPlugInDriverRef driver;
static AudioServerPlugInDriverInterface *api;

static OSStatus changed(AudioServerPlugInHostRef host, AudioObjectID object,
                        UInt32 count, const AudioObjectPropertyAddress *properties) {
    (void)host;
    (void)object;
    (void)count;
    (void)properties;
    return noErr;
}
static const AudioServerPlugInHostInterface host = { .PropertiesChanged = changed };

static CFPlugInRef loadDriver(const char *path) {
    CHECK(path[0] == '/');
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), true);
    CHECK(url);
    CFPlugInRef bundle = CFPlugInCreate(NULL, url);
    CFRelease(url);
    CHECK(bundle);
    CFBundleRef code = CFPlugInGetBundle(bundle);
    CHECK(code && CFBundleGetIdentifier(code) &&
          CFEqual(CFBundleGetIdentifier(code), CFSTR("local.deskferry.watchmic.driver")));
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, bundle);
    CHECK(factories && CFArrayGetCount(factories) == 1);
    CHECK(CFBundleGetFunctionPointerForName(code, CFSTR("DeskFerryInputFactory")));
    CFUUIDRef factory = CFArrayGetValueAtIndex(factories, 0);
    IUnknownVTbl **unknown = CFPlugInInstanceCreate(NULL, factory, kAudioServerPlugInTypeUUID);
    CFRelease(factories);
    CHECK(unknown && *unknown);
    void *interface = NULL;
    CHECK((*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID),
                                    &interface) == S_OK);
    (*unknown)->Release(unknown);
    driver = interface;
    CHECK(driver && *driver);
    api = *driver;
    CHECK(api->Initialize(driver, &host) == noErr);
    return bundle;
}

static AudioObjectPropertyAddress address(UInt32 key, UInt32 scope) {
    return (AudioObjectPropertyAddress){ key, scope, kAudioObjectPropertyElementMain };
}

static void get(AudioObjectID obj, UInt32 key, UInt32 scope, void *value, UInt32 bytes) {
    AudioObjectPropertyAddress a = address(key, scope);
    UInt32 size = 0, used = 0;
    CHECK(api->HasProperty(driver, obj, getpid(), &a));
    CHECK(api->GetPropertyDataSize(driver, obj, getpid(), &a, 0, NULL, &size) == noErr);
    CHECK(size == bytes);
    CHECK(api->GetPropertyData(driver, obj, getpid(), &a, 0, NULL, bytes, &used, value) == noErr);
    CHECK(used == bytes);
}

static UInt32 number(AudioObjectID obj, UInt32 key, UInt32 scope) {
    UInt32 value = UINT32_MAX;
    get(obj, key, scope, &value, sizeof(value));
    return value;
}

static void checkDevice(void) {
    CHECK(number(plugin, kAudioPlugInPropertyDeviceList, global) == device);
    CHECK(number(device, kAudioObjectPropertyClass, global) == kAudioDeviceClassID);
    CHECK(number(device, kAudioObjectPropertyOwner, global) == plugin);
    CHECK(number(stream, kAudioObjectPropertyClass, global) == kAudioStreamClassID);
    CHECK(number(stream, kAudioObjectPropertyOwner, global) == device);
    CFStringRef uid = NULL;
    get(device, kAudioDevicePropertyDeviceUID, global, &uid, sizeof(uid));
    CHECK(uid && CFEqual(uid, CFSTR("local.deskferry.watchmic.input")));
    AudioObjectPropertyAddress map = address(kAudioPlugInPropertyTranslateUIDToDevice, global);
    AudioObjectID translated = 0;
    UInt32 used = 0;
    CHECK(api->GetPropertyData(driver, plugin, getpid(), &map, sizeof(uid), &uid, sizeof(translated),
                               &used, &translated) == noErr);
    CHECK(used == sizeof(translated) && translated == device);
    CFRelease(uid);
    CHECK(number(device, kAudioDevicePropertyDeviceIsAlive, global) == 1);
    CHECK(number(device, kAudioDevicePropertyIsHidden, global) == 0);
    CHECK(number(device, kAudioDevicePropertyTransportType, global) == kAudioDeviceTransportTypeVirtual);
    CHECK(number(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, input) == 1);
    CHECK(number(device, kAudioDevicePropertyStreams, input) == stream);
    CHECK(number(stream, kAudioStreamPropertyDirection, global) == 1);
    CHECK(number(stream, kAudioStreamPropertyTerminalType, global) == kAudioStreamTerminalTypeMicrophone);
    AudioChannelLayout layout;
    get(device, kAudioDevicePropertyPreferredChannelLayout, input, &layout, sizeof(layout));
    CHECK(layout.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelDescriptions &&
          layout.mNumberChannelDescriptions == 1 && layout.mChannelDescriptions[0].mChannelLabel == kAudioChannelLabel_Mono);
    AudioObjectPropertyAddress out = address(kAudioDevicePropertyStreams, output);
    if (api->HasProperty(driver, device, getpid(), &out)) {
        UInt32 size = UINT32_MAX;
        CHECK(api->GetPropertyDataSize(driver, device, getpid(), &out, 0, NULL, &size) == noErr && size == 0);
    }
    out = address(kAudioDevicePropertyDeviceCanBeDefaultDevice, output);
    if (api->HasProperty(driver, device, getpid(), &out)) {
        CHECK(number(device, out.mSelector, output) == 0);
    }
    Float64 rate = 0;
    get(device, kAudioDevicePropertyNominalSampleRate, global, &rate, sizeof(rate));
    CHECK(rate == 48000);
    const UInt32 formats[] = { kAudioStreamPropertyVirtualFormat, kAudioStreamPropertyPhysicalFormat };
    for (size_t i = 0; i < sizeof(formats) / sizeof(*formats); ++i) {
        AudioStreamBasicDescription f = {0};
        get(stream, formats[i], global, &f, sizeof(f));
        CHECK(f.mSampleRate == rate && f.mFormatID == kAudioFormatLinearPCM);
        CHECK((f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && f.mChannelsPerFrame == 1);
        CHECK(f.mBitsPerChannel == 32 && f.mFramesPerPacket == 1 &&
              f.mBytesPerFrame == sizeof(float) && f.mBytesPerPacket == sizeof(float));
    }
    AudioServerPlugInCustomPropertyInfo info;
    get(device, kAudioObjectPropertyCustomPropertyInfoList, global, &info, sizeof(info));
    CHECK(info.mSelector == packetKey && info.mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFPropertyList &&
          info.mQualifierDataType == kAudioServerPlugInCustomPropertyDataTypeNone);
    AudioObjectPropertyAddress custom = address(packetKey, global);
    Boolean settable = false;
    CHECK(api->IsPropertySettable(driver, device, getpid(), &custom, &settable) == noErr && settable);
    AudioObjectPropertyAddress missing = address('dfzz', global);
    CHECK(!api->HasProperty(driver, device, getpid(), &missing));
    AudioObjectPropertyAddress a = address(kAudioDevicePropertyNominalSampleRate, global);
    UInt64 guard = UINT64_MAX;
    CHECK(api->GetPropertyData(driver, device, getpid(), &a, 0, NULL, 1, &used, &guard) != noErr);
    CHECK(guard == UINT64_MAX);
    puts("Host: bundle factory, fixed public UID, default-eligible input only, float32 mono 48 kHz OK");
}

static void checkClock(void) {
    UInt32 period = number(device, kAudioDevicePropertyZeroTimeStampPeriod, global);
    CHECK(period > 0 && period <= 48000);
    Float64 s1 = 0, s2 = 0;
    UInt64 t1 = 0, t2 = 0, seed1 = 0, seed2 = 0;
    CHECK(api->GetZeroTimeStamp(driver, device, clientID, &s1, &t1, &seed1) == noErr);
    usleep(3000 + (unsigned)(period * 1000000.0 / 48000.0));
    CHECK(api->GetZeroTimeStamp(driver, device, clientID, &s2, &t2, &seed2) == noErr);
    CHECK(t1 > 0 && t2 > t1 && isfinite(s1) && s2 > s1 && seed2 == seed1);
    CHECK(fmod(s2 - s1, period) == 0);
    mach_timebase_info_data_t info;
    CHECK(mach_timebase_info(&info) == KERN_SUCCESS);
    double elapsed = (double)(t2 - t1) * info.numer / info.denom / 1e9;
    CHECK(fabs(elapsed * 48000 - (s2 - s1)) < 1);
}

static OSStatus deliver(CFDataRef data) {
    AudioObjectPropertyAddress a = address(packetKey, global);
    return api->SetPropertyData(driver, device, getpid(), &a, 0, NULL, sizeof(data), &data);
}

static OSStatus writeData(const UInt8 *bytes, size_t size) {
    CFDataRef data = CFDataCreate(NULL, bytes, size);
    CHECK(data);
    CFDataRef signedData = DFSign(data);
    CFRelease(data);
    CHECK(signedData);
    OSStatus result = deliver(signedData);
    CFRelease(signedData);
    return result;
}

static void stamp(UInt8 *packet, uint64_t time) {
    time = CFSwapInt64HostToLittle(time);
    memcpy(packet + 8, &time, 8);
}

static void readFrames(unsigned index, float samples[frames]) {
    AudioServerPlugInIOCycleInfo cycle = {0};
    cycle.mIOCycleCounter = index;
    cycle.mNominalIOBufferFrameSize = frames;
    cycle.mInputTime.mFlags = kAudioTimeStampSampleTimeValid;
    cycle.mInputTime.mSampleTime = (double)index * frames;
    float block[frames + 2];
    for (int i = 0; i < frames + 2; ++i) { block[i] = -19.0f; }
    CHECK(api->BeginIOOperation(driver, device, clientID, readInput, frames, &cycle) == noErr);
    CHECK(api->DoIOOperation(driver, device, stream, clientID, readInput, frames, &cycle, block + 1, NULL) == noErr);
    CHECK(api->EndIOOperation(driver, device, clientID, readInput, frames, &cycle) == noErr);
    CHECK(block[0] == -19.0f && block[frames + 1] == -19.0f);
    for (int i = 0; i < frames; ++i) {
        samples[i] = block[i + 1];
        CHECK(isfinite(samples[i]) && fabsf(samples[i]) <= 1);
    }
}

static void checkSilent(unsigned index) {
    float samples[frames];
    readFrames(index, samples);
    for (int i = 0; i < frames; ++i) CHECK(samples[i] == 0);
}

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); }

static void checkAudio(void) {
    Boolean willDo = false, inPlace = false;
    CHECK(api->WillDoIOOperation(driver, device, clientID, readInput, &willDo, &inPlace) == noErr);
    CHECK(willDo && inPlace);
    CHECK(api->WillDoIOOperation(driver, device, clientID, kAudioServerPlugInIOOperationWriteMix,
                                &willDo, &inPlace) == noErr && !willDo);
    AudioServerPlugInClientInfo client = {clientID, getpid(), true, CFSTR("local.deskferry.test")};
    CHECK(api->AddDeviceClient(driver, device, &client) == noErr);
    CHECK(api->StartIO(driver, device, clientID) == noErr);
    CHECK(number(device, kAudioDevicePropertyDeviceIsRunning, global) == 1);
    checkClock();
    checkSilent(0);

    UInt8 packet[packetSize] = {'D','F','M','1',1};
    for (size_t i = 0; i < (packetSize - header) / 2; ++i) {
        uint16_t value = CFSwapInt16HostToLittle((uint16_t)(int16_t)(8192 * sin(2 * M_PI * 500 * i / 16000)));
        memcpy(packet + header + i * 2, &value, 2);
    }
    stamp(packet, now());
    CFDataRef unsignedData = CFDataCreate(NULL, packet, sizeof(packet));
    CHECK(unsignedData && deliver(unsignedData) != noErr);
    CFRelease(unsignedData);
    stamp(packet, now() + 10000000000ULL);
    CHECK(writeData(packet, sizeof(packet)) != noErr);
    stamp(packet, now() - 600000000);
    CHECK(writeData(packet, sizeof(packet)) != noErr);
    stamp(packet, now());
    CHECK(writeData(packet, header - 1) != noErr);
    CHECK(writeData(packet, sizeof(packet) - 1) != noErr);
    packet[0] = 'X';
    CHECK(writeData(packet, sizeof(packet)) != noErr);
    packet[0] = 'D';
    packet[5] = 1;
    CHECK(writeData(packet, sizeof(packet)) != noErr);
    packet[5] = 0;
    checkSilent(1);
    stamp(packet, now());
    CHECK(writeData(packet, sizeof(packet)) == noErr);
    CHECK(writeData(packet, sizeof(packet)) != noErr);
    CFDataRef echo = NULL;
    get(device, packetKey, global, &echo, sizeof(echo));
    CHECK(echo && CFGetTypeID(echo) == CFDataGetTypeID() && CFDataGetLength(echo) == 0);
    CFRelease(echo);
    float samples[frames], duplicate[frames];
    readFrames(2, samples);
    readFrames(2, duplicate);
    CHECK(memcmp(samples, duplicate, sizeof(samples)) == 0);
    double power = 0;
    unsigned crossings = 0;
    for (int i = 0; i < frames; ++i) {
        power += samples[i] * samples[i];
        if (i > 0 && samples[i - 1] <= 0 && samples[i] > 0) ++crossings;
    }
    CHECK(power / frames > 0.02 && power / frames < 0.04 && crossings >= 4 && crossings <= 6);
    packet[4] = 0;
    stamp(packet, now());
    CHECK(writeData(packet, header) == noErr);
    checkSilent(3);
    packet[4] = 1;
    stamp(packet, now());
    CHECK(writeData(packet, sizeof(packet)) == noErr);
    usleep(350000);
    checkSilent(4);
    // Three separate 120 ms buffers overflow the 300 ms ring by 60 ms.
    // Only the newest 300 ms should be readable, including across a wrap.
    for (int level = 1; level <= 3; ++level) {
        uint16_t sample = CFSwapInt16HostToLittle((uint16_t)(level * 4096));
        for (size_t i = header; i < sizeof(packet); i += 2) memcpy(packet + i, &sample, 2);
        stamp(packet, now());
        CHECK(writeData(packet, sizeof(packet)) == noErr);
    }
    for (unsigned block = 0; block < 30; ++block) {
        readFrames(5 + block, samples);
        const float expected = block < 6 ? 0.125f : block < 18 ? 0.25f : 0.375f;
        for (int i = 0; i < frames; ++i) CHECK(samples[i] == expected);
    }
    checkSilent(35);
    stamp(packet, now());
    CHECK(writeData(packet, sizeof(packet)) == noErr);
    CHECK(api->StopIO(driver, device, clientID) == noErr);
    CHECK(number(device, kAudioDevicePropertyDeviceIsRunning, global) == 0);
    CHECK(api->StartIO(driver, device, clientID) == noErr);
    checkSilent(0);
    CHECK(api->StopIO(driver, device, clientID) == noErr);
    CHECK(api->RemoveDeviceClient(driver, device, &client) == noErr);
    puts("Host: clock, unsigned/malformed/stale/duplicate packets, 500 Hz PCM, bounds, repeated read, clear, expiry, overflow, restart OK");
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
    CFPlugInRef bundle = loadDriver(argv[1]);
    checkDevice();
    checkAudio();
    api->Release(driver);
    CFRelease(bundle);
    return 0;
}

#ifdef DF_BRIDGE_TEST
#include "ProcessHost.h"
// Swift integration test, same plug-in entry points, no system devices.
static CFPlugInRef processBundle;
static unsigned renderCounter;
void TestOpen(const char *path) {
    processBundle = loadDriver(path);
    checkDevice();
    CHECK(api->StartIO(driver, device, clientID) == noErr);
}
int TestReceive(CFDataRef packet) { return deliver(packet); }
void TestRead(float *out) { readFrames(renderCounter++, out); }
void TestClose(void) {
    CHECK(api->StopIO(driver, device, clientID) == noErr);
    api->Release(driver);
    CFRelease(processBundle);
}
#endif
