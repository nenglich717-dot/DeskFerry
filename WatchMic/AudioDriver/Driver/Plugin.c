// Fixed, input-only AudioServerPlugIn. No client HAL calls or speaker path.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include "Transport.h"

enum {
    PlugIn = kAudioObjectPlugInObject, Device = 2, Stream = 3,
    Packet = 'dfpc', Rate = 48000, Period = 12000
};
#define INPUT_UID CFSTR("local.deskferry.watchmic.input")
#define INPUT_NAME CFSTR("屏渡 · Apple Watch 麦克风")
typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectID Object;
typedef AudioObjectPropertyAddress Address;
typedef AudioServerPlugInIOCycleInfo Cycle;

static AudioServerPlugInDriverInterface api;
static AudioServerPlugInDriverInterface *interface = &api;
static AudioServerPlugInHostRef host;
static _Atomic UInt32 references;
static _Atomic UInt32 readers;
static _Atomic bool active = true;
static _Atomic UInt64 anchor;
static Float64 ticksPerPeriod;
static pthread_mutex_t control = PTHREAD_MUTEX_INITIALIZER;

static ULONG retainDriver(void *driver) {
    if (driver != &interface) return 0;
    UInt32 old = atomic_load(&references);
    while (old < UINT32_MAX) {
        if (atomic_compare_exchange_weak(&references, &old, old + 1)) return old + 1;
    }
    return old;
}

static ULONG releaseDriver(void *driver) {
    if (driver != &interface) return 0;
    UInt32 old = atomic_load(&references);
    while (old > 0) {
        if (atomic_compare_exchange_weak(&references, &old, old - 1)) return old - 1;
    }
    return 0;
}

__attribute__((visibility("default")))
void *DeskFerryInputFactory(CFAllocatorRef allocator, CFUUIDRef type) {
    (void)allocator;
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    retainDriver(&interface);
    return &interface;
}

static HRESULT queryInterface(void *driver, REFIID requested, LPVOID *out) {
    if (!out) return E_POINTER;
    *out = NULL;
    if (driver != &interface) return E_NOINTERFACE;
    CFUUIDRef uuid = CFUUIDCreateFromUUIDBytes(NULL, requested);
    if (!uuid) return E_OUTOFMEMORY;
    bool ok = CFEqual(uuid, IUnknownUUID) || CFEqual(uuid, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(uuid);
    if (!ok) return E_NOINTERFACE;
    retainDriver(driver);
    *out = driver;
    return S_OK;
}

static OSStatus initialize(Driver driver, AudioServerPlugInHostRef h) {
    if (driver != &interface || !h) return kAudioHardwareBadObjectError;
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.numer || !tb.denom)
        return kAudioHardwareUnspecifiedError;
    ticksPerPeriod = ((Float64)Period * 1e9 / Rate) * tb.denom / tb.numer;
    atomic_store(&anchor, mach_absolute_time());
    host = h;
    return 0;
}

static OSStatus createDevice(Driver d, CFDictionaryRef desc, const AudioServerPlugInClientInfo *info,
                             Object *out) {
    (void)d; (void)desc; (void)info;
    if (out) *out = kAudioObjectUnknown;
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus destroyDevice(Driver d, Object dev) {
    (void)d; (void)dev;
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus clientChanged(Driver d, Object dev, const AudioServerPlugInClientInfo *info) {
    (void)info;
    return d == &interface && dev == Device ? 0 : kAudioHardwareBadObjectError;
}
static OSStatus configurationChange(Driver d, Object dev, UInt64 action, void *info) {
    (void)d; (void)dev; (void)action; (void)info;
    // No request can change the device's fixed format or stream inventory.
    return kAudioHardwareUnsupportedOperationError;
}

static const AudioStreamBasicDescription format = {
    .mSampleRate = Rate, .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
    .mBytesPerPacket = sizeof(Float32), .mFramesPerPacket = 1,
    .mBytesPerFrame = sizeof(Float32), .mChannelsPerFrame = 1, .mBitsPerChannel = 32
};

// An immutable topology. Size and get share all scope, element and qualifier
// checks. CF results gain a caller-owned reference only on a successful get.
typedef struct {
    UInt32 size;
    bool settable;
    bool string;
    union {
        UInt32 number;
        UInt32 channels[2];
        CFStringRef text;
        Float64 rate;
        AudioValueRange range;
        AudioChannelLayout layout;
        AudioStreamBasicDescription format;
        AudioStreamRangedDescription ranged;
        AudioServerPlugInCustomPropertyInfo custom;
    } value;
} Property;

static OSStatus number(Property *p, UInt32 v) {
    p->size = sizeof(UInt32);
    p->value.number = v;
    return 0;
}
static OSStatus string(Property *p, CFStringRef s) {
    p->size = sizeof(s);
    p->value.text = s;
    p->string = true;
    return 0;
}

static OSStatus ownedObjects(Object object, AudioObjectPropertyScope scope, UInt32 bytes,
                             const void *qualifier, Property *p) {
    if (object == Stream || scope == kAudioObjectPropertyScopeOutput) return 0;
    Object child = object == PlugIn ? Device : Stream;
    AudioClassID type = child == Device ? kAudioDeviceClassID : kAudioStreamClassID;
    if (bytes == 0) return number(p, child);
    if (!qualifier || bytes % sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
    for (size_t i = 0; i < bytes; i += sizeof(AudioClassID)) {
        AudioClassID filter;
        memcpy(&filter, (const char *)qualifier + i, sizeof(filter));
        if (filter == type || filter == kAudioObjectClassID || filter == kAudioObjectClassIDWildcard)
            return number(p, child);
    }
    return 0;
}

static OSStatus lookup(Driver d, Object obj, const Address *a, UInt32 qSize, const void *qualifier,
                       Property *p) {
    if (d != &interface || obj < PlugIn || obj > Stream) return kAudioHardwareBadObjectError;
    if (!a || a->mElement != kAudioObjectPropertyElementMain) return kAudioHardwareUnknownPropertyError;
    *p = (Property){0};
    const UInt32 selector = a->mSelector;
    const bool global = a->mScope == kAudioObjectPropertyScopeGlobal;
    const bool input = a->mScope == kAudioObjectPropertyScopeInput;
    const bool output = a->mScope == kAudioObjectPropertyScopeOutput;
    if (!global && !(obj == Device && (input || output))) return kAudioHardwareUnknownPropertyError;

    if (selector == kAudioObjectPropertyOwnedObjects)
        return ownedObjects(obj, a->mScope, qSize, qualifier, p);
    if (obj == Device) {
        switch (selector) {
            case kAudioDevicePropertyStreams: return output ? 0 : number(p, Stream);
            case kAudioObjectPropertyControlList: return 0;
            case kAudioDevicePropertyDeviceCanBeDefaultDevice: return number(p, input);
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset: return number(p, 0);
            case kAudioDevicePropertyPreferredChannelLayout:
                if (!input) return kAudioHardwareUnknownPropertyError;
                p->size = sizeof(AudioChannelLayout);
                p->value.layout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
                p->value.layout.mNumberChannelDescriptions = 1;
                p->value.layout.mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Mono;
                return 0;
            case kAudioDevicePropertyPreferredChannelsForStereo:
                if (!input) return kAudioHardwareUnknownPropertyError;
                p->size = sizeof(p->value.channels);
                p->value.channels[0] = p->value.channels[1] = 1;
                return 0;
        }
    }
    if (!global) return kAudioHardwareUnknownPropertyError;
    switch (selector) {
        case kAudioObjectPropertyBaseClass: return number(p, kAudioObjectClassID);
        case kAudioObjectPropertyClass:
            return number(p, obj == PlugIn ? kAudioPlugInClassID :
                        obj == Device ? kAudioDeviceClassID : kAudioStreamClassID);
        case kAudioObjectPropertyOwner:
            return number(p, obj == PlugIn ? kAudioObjectUnknown : obj == Device ? PlugIn : Device);
        case kAudioObjectPropertyManufacturer: return string(p, CFSTR("DeskFerry"));
        case kAudioObjectPropertyName:
            return string(p, obj == PlugIn ? CFSTR("DeskFerryInput") : INPUT_NAME);
    }
    if (obj == PlugIn) {
        switch (selector) {
            case kAudioPlugInPropertyBundleID: return string(p, CFSTR("local.deskferry.watchmic.driver"));
            case kAudioPlugInPropertyResourceBundle: return string(p, CFSTR(""));
            case kAudioPlugInPropertyDeviceList: return number(p, Device);
            case kAudioPlugInPropertyBoxList:
            case kAudioPlugInPropertyClockDeviceList: return 0;
            case kAudioPlugInPropertyTranslateUIDToDevice:
            case kAudioPlugInPropertyTranslateUIDToBox:
            case kAudioPlugInPropertyTranslateUIDToClockDevice: {
                // HasProperty does not supply a qualifier.
                if (!qSize) return number(p, kAudioObjectUnknown);
                if (!qualifier || qSize != sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                CFStringRef uid;
                memcpy(&uid, qualifier, sizeof(uid));
                if (!uid || CFGetTypeID(uid) != CFStringGetTypeID())
                    return kAudioHardwareIllegalOperationError;
                return number(p, selector == kAudioPlugInPropertyTranslateUIDToDevice &&
                                 CFEqual(uid, INPUT_UID) ? Device : kAudioObjectUnknown);
            }
        }
    } else if (obj == Device) {
        switch (selector) {
            case kAudioObjectPropertyModelName: return string(p, INPUT_NAME);
            case kAudioDevicePropertyDeviceUID: return string(p, INPUT_UID);
            case kAudioDevicePropertyModelUID: return string(p, CFSTR("local.deskferry.watchmic.model"));
            case kAudioDevicePropertyTransportType: return number(p, kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyRelatedDevices: return number(p, Device);
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyWantsStreamFormatsRestored:
            case kAudioDevicePropertyWantsControlsRestored:
            case kAudioDevicePropertyIsHidden: return number(p, 0);
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyClockIsStable: return number(p, 1);
            case kAudioDevicePropertyClockAlgorithm: return number(p, kAudioDeviceClockAlgorithmRaw);
            case kAudioDevicePropertyDeviceIsRunning: return number(p, atomic_load(&readers) != 0);
            case kAudioDevicePropertyNominalSampleRate:
                p->size = sizeof(Float64);
                p->value.rate = Rate;
                return 0;
            case kAudioDevicePropertyAvailableNominalSampleRates:
                p->size = sizeof(AudioValueRange);
                p->value.range = (AudioValueRange){Rate, Rate};
                return 0;
            case kAudioDevicePropertyZeroTimeStampPeriod: return number(p, Period);
            case kAudioObjectPropertyCustomPropertyInfoList:
                p->size = sizeof(AudioServerPlugInCustomPropertyInfo);
                p->value.custom = (AudioServerPlugInCustomPropertyInfo){
                    Packet, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
                    kAudioServerPlugInCustomPropertyDataTypeNone
                };
                return 0;
            case Packet:
                p->size = sizeof(CFPropertyListRef);
                p->settable = true;
                return 0;
        }
    } else {
        switch (selector) {
            case kAudioStreamPropertyIsActive:
                p->settable = true;
                return number(p, atomic_load(&active));
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyStartingChannel: return number(p, 1);
            case kAudioStreamPropertyTerminalType: return number(p, kAudioStreamTerminalTypeMicrophone);
            case kAudioStreamPropertyLatency: return number(p, 0);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                p->size = sizeof(format);
                p->value.format = format;
                return 0;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                p->size = sizeof(AudioStreamRangedDescription);
                p->value.ranged.mFormat = format;
                p->value.ranged.mSampleRateRange = (AudioValueRange){Rate, Rate};
                return 0;
        }
    }
    return kAudioHardwareUnknownPropertyError;
}

static Boolean has(Driver d, Object obj, pid_t pid, const Address *a) {
    (void)pid;
    Property p;
    return lookup(d, obj, a, 0, NULL, &p) == 0;
}
static OSStatus writable(Driver d, Object obj, pid_t pid, const Address *a, Boolean *out) {
    (void)pid;
    if (!out) return kAudioHardwareIllegalOperationError;
    Property p;
    OSStatus status = lookup(d, obj, a, 0, NULL, &p);
    *out = status == 0 && p.settable;
    return status;
}
static OSStatus sizeOf(Driver d, Object obj, pid_t pid, const Address *a, UInt32 qs,
                       const void *q, UInt32 *bytes) {
    (void)pid;
    if (!bytes) return kAudioHardwareIllegalOperationError;
    Property p;
    OSStatus status = lookup(d, obj, a, qs, q, &p);
    *bytes = status == 0 ? p.size : 0;
    return status;
}
static OSStatus get(Driver d, Object obj, pid_t pid, const Address *a, UInt32 qs,
                    const void *q, UInt32 capacity, UInt32 *bytes, void *out) {
    (void)pid;
    if (!bytes) return kAudioHardwareIllegalOperationError;
    *bytes = 0;
    Property p;
    OSStatus status = lookup(d, obj, a, qs, q, &p);
    if (status || !p.size) return status;
    if (!out || capacity < p.size) return kAudioHardwareBadPropertySizeError;
    if (a->mSelector == Packet) {
        CFDataRef empty = CFDataCreate(NULL, NULL, 0);
        if (!empty) return kAudioHardwareUnspecifiedError;
        memcpy(out, &empty, sizeof(empty));
    } else {
        if (p.string) CFRetain(p.value.text);
        memcpy(out, &p.value, p.size);
    }
    *bytes = p.size;
    return 0;
}
static OSStatus set(Driver d, Object obj, pid_t pid, const Address *a, UInt32 qs,
                    const void *q, UInt32 bytes, const void *data) {
    Property p;
    OSStatus status = lookup(d, obj, a, qs, q, &p);
    if (status) return status;
    if (!p.settable) return kAudioHardwareUnsupportedOperationError;
    if (!data || bytes != p.size || qs != 0) return kAudioHardwareBadPropertySizeError;
    if (a->mSelector == Packet) {
        CFDataRef value;
        memcpy(&value, data, sizeof(value));
        if (!value || CFGetTypeID(value) != CFDataGetTypeID()) return kAudioHardwareIllegalOperationError;
        return DFWritePacket(pid, value);
    }
    if (a->mSelector == kAudioStreamPropertyIsActive) {
        UInt32 value;
        memcpy(&value, data, sizeof(value));
        bool next = value != 0;
        pthread_mutex_lock(&control);
        bool changed = atomic_load(&active) != next;
        if (changed) {
            // Never expose samples accumulated while the stream was disabled.
            atomic_store(&active, false);
            DFResetReader();
            atomic_store(&active, next);
        }
        pthread_mutex_unlock(&control);
        if (changed && host && host->PropertiesChanged) host->PropertiesChanged(host, Stream, 1, a);
        return 0;
    }
    return kAudioHardwareUnknownPropertyError;
}

// Start/stop are serialized on the control side. The render and timestamp
// callbacks only read immutable configuration and lock-free atomic scalars.
static OSStatus startIO(Driver d, Object dev, UInt32 client) {
    (void)client;
    if (d != &interface || dev != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&control);
    const UInt32 n = atomic_load(&readers);
    if (n == 0) {
        DFResetReader();
        atomic_store(&anchor, mach_absolute_time());
    }
    if (n != UINT32_MAX) atomic_store(&readers, n + 1);
    pthread_mutex_unlock(&control);
    return n == UINT32_MAX ? kAudioHardwareIllegalOperationError : 0;
}

static OSStatus stopIO(Driver d, Object dev, UInt32 client) {
    (void)client;
    if (d != &interface || dev != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&control);
    const UInt32 n = atomic_load(&readers);
    if (n) atomic_store(&readers, n - 1);
    if (n == 1) DFResetReader();
    pthread_mutex_unlock(&control);
    return n ? 0 : kAudioHardwareIllegalOperationError;
}

static OSStatus CA_REALTIME_API zeroTime(Driver d, Object dev, UInt32 client,
                                         Float64 *samples, UInt64 *ticks, UInt64 *seed) {
    (void)client;
    if (d != &interface || dev != Device) return kAudioHardwareBadDeviceError;
    if (!samples || !ticks || !seed || ticksPerPeriod <= 0) return kAudioHardwareIllegalOperationError;
    const UInt64 start = atomic_load(&anchor);
    const UInt64 now = mach_absolute_time();
    const Float64 periods = floor((Float64)(now - start) / ticksPerPeriod);
    *samples = periods * Period;
    *ticks = start + (UInt64)(periods * ticksPerPeriod);
    *seed = start;
    return 0;
}

static OSStatus willDo(Driver d, Object dev, UInt32 client, UInt32 op,
                       Boolean *will, Boolean *inPlace) {
    (void)client;
    if (d != &interface || dev != Device) return kAudioHardwareBadDeviceError;
    if (!will || !inPlace) return kAudioHardwareIllegalOperationError;
    *will = op == kAudioServerPlugInIOOperationReadInput;
    *inPlace = *will;
    return 0;
}

static OSStatus CA_REALTIME_API boundary(Driver d, Object dev, UInt32 client, UInt32 op,
                                         UInt32 frames, const Cycle *cycle) {
    (void)client; (void)op; (void)frames; (void)cycle;
    return d == &interface && dev == Device ? 0 : kAudioHardwareBadDeviceError;
}

static OSStatus CA_REALTIME_API render(Driver d, Object dev, Object stream, UInt32 client,
                                       UInt32 op, UInt32 frames, const Cycle *cycle,
                                       void *mainBuffer, void *secondaryBuffer) {
    (void)client; (void)secondaryBuffer;
    if (d != &interface || dev != Device) return kAudioHardwareBadDeviceError;
    if (stream != Stream) return kAudioHardwareBadStreamError;
    if (op != kAudioServerPlugInIOOperationReadInput) return kAudioHardwareUnsupportedOperationError;
    if (!cycle || !mainBuffer || frames > 16384) return kAudioHardwareIllegalOperationError;
    if (!atomic_load(&readers) || !atomic_load(&active) ||
        !(cycle->mInputTime.mFlags & kAudioTimeStampSampleTimeValid)) {
        memset(mainBuffer, 0, (size_t)frames * sizeof(Float32));
        return 0;
    }
    DFReadInput(mainBuffer, frames, cycle->mInputTime.mSampleTime);
    return 0;
}

static AudioServerPlugInDriverInterface api = {
    .QueryInterface = queryInterface,
    .AddRef = retainDriver,
    .Release = releaseDriver,
    .Initialize = initialize,
    .CreateDevice = createDevice,
    .DestroyDevice = destroyDevice,
    .AddDeviceClient = clientChanged,
    .RemoveDeviceClient = clientChanged,
    .PerformDeviceConfigurationChange = configurationChange,
    .AbortDeviceConfigurationChange = configurationChange,
    .HasProperty = has,
    .IsPropertySettable = writable,
    .GetPropertyDataSize = sizeOf,
    .GetPropertyData = get,
    .SetPropertyData = set,
    .StartIO = startIO,
    .StopIO = stopIO,
    .GetZeroTimeStamp = zeroTime,
    .WillDoIOOperation = willDo,
    .BeginIOOperation = boundary,
    .DoIOOperation = render,
    .EndIOOperation = boundary
};
