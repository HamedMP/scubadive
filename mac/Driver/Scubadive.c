// One fixed-format duplex virtual audio device. No filesystem, network,
// client-side HAL calls or allocations in the render path.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include "Loopback.h"

typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectID ID;
typedef AudioObjectPropertyAddress Address;
typedef AudioServerPlugInIOCycleInfo Cycle;

enum { Plugin = kAudioObjectPlugInObject, Device = 2, Input = 3, Output = 4 };
#define MIC_UID CFSTR("dev.scubadive.mic")
static AudioServerPlugInDriverInterface callbacks;
static AudioServerPlugInDriverInterface *interface = &callbacks;
static _Atomic UInt32 references;
static _Atomic UInt32 clients;
static pthread_mutex_t lifecycle = PTHREAD_MUTEX_INITIALIZER;
static UInt64 epoch;
static double ticksPerFrame;
static AudioServerPlugInHostRef host;
static _Atomic UInt32 streamEnabled[] = {1, 1};

static ULONG retainDriver(void *driver) {
    return atomic_fetch_add(&references, 1) + 1;
}

static ULONG releaseDriver(void *driver) {
    // All state is static. A later factory request can reuse the interface.
    return atomic_fetch_sub(&references, 1) - 1;
}

static HRESULT query(void *driver, REFIID requested, LPVOID *result) {
    if (!result) return E_POINTER;
    *result = NULL;
    CFUUIDRef uuid = CFUUIDCreateFromUUIDBytes(NULL, requested);
    if (!uuid) return E_NOINTERFACE;
    bool supported = CFEqual(uuid, IUnknownUUID) || CFEqual(uuid, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(uuid);
    if (!supported) return E_NOINTERFACE;
    retainDriver(driver);
    *result = &interface;
    return S_OK;
}

__attribute__((visibility("default")))
void *ScubadiveFactory(CFAllocatorRef allocator, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    retainDriver(&interface);
    return &interface;
}

static OSStatus initialize(Driver driver, AudioServerPlugInHostRef server) {
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.numer || !timebase.denom)
        return kAudioHardwareUnspecifiedError;
    ticksPerFrame = (1e9 * timebase.denom) / ((double)SampleRate * timebase.numer);
    epoch = mach_absolute_time();
    host = server;
    return noErr;
}

static OSStatus createDevice(Driver driver, CFDictionaryRef description,
                             const AudioServerPlugInClientInfo *client, ID *result) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus destroyDevice(Driver driver, ID id) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus clientChange(Driver driver, ID id, const AudioServerPlugInClientInfo *client) {
    return id == Device ? noErr : kAudioHardwareBadDeviceError;
}

static OSStatus configuration(Driver driver, ID id, UInt64 action, void *info) {
    return kAudioHardwareUnsupportedOperationError;
}

static const AudioStreamBasicDescription format = {
    .mSampleRate = SampleRate, .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
    .mBytesPerPacket = FrameBytes, .mFramesPerPacket = 1, .mBytesPerFrame = FrameBytes,
    .mChannelsPerFrame = 2, .mBitsPerChannel = 32
};

// Size queries and reads share the same property definitions. A null result
// buffer means the caller is probing, including for qualified properties.
static OSStatus copyValue(const void *src, UInt32 bytes, UInt32 cap, UInt32 *used, void *out) {
    if (out && cap < bytes) return kAudioHardwareBadPropertySizeError;
    if (out && bytes) memcpy(out, src, bytes);
    *used = bytes;
    return noErr;
}

static OSStatus property(ID id, const Address *address, UInt32 qualifierSize,
                         const void *qualifier, UInt32 cap, UInt32 *used, void *out) {
    if (!address || !used) return kAudioHardwareIllegalOperationError;
    *used = 0;
    if (id < Plugin || id > Output) return kAudioHardwareBadObjectError;
    const UInt32 selector = address->mSelector;
    const UInt32 scope = address->mScope;
    const bool input = scope == kAudioObjectPropertyScopeInput;
    const bool output = scope == kAudioObjectPropertyScopeOutput;
    const bool stream = id == Input || id == Output;
    if (address->mElement != kAudioObjectPropertyElementMain ||
        (scope != kAudioObjectPropertyScopeGlobal && !(id == Device && (input || output))))
        return kAudioHardwareUnknownPropertyError;
    const ID streams[] = {Input, Output};
    const ID *selected = output ? streams + 1 : streams;
    const UInt32 streamBytes = input || output ? sizeof(ID) : sizeof(streams);
    const AudioValueRange rate = {SampleRate, SampleRate};
    const AudioStreamRangedDescription available = {format, rate};
    const UInt32 stereo[] = {1, 2};
    CFStringRef name = NULL;
    UInt32 value = 0;
#define COPY(item) return copyValue(&(item), sizeof(item), cap, used, out)
#define EMPTY() return copyValue(NULL, 0, cap, used, out)
    switch (selector) {
        case kAudioObjectPropertyBaseClass: value = kAudioObjectClassID; break;
        case kAudioObjectPropertyClass:
            value = stream ? kAudioStreamClassID : id == Device ? kAudioDeviceClassID : kAudioPlugInClassID;
            break;
        case kAudioObjectPropertyOwner:
            value = stream ? Device : id == Device ? Plugin : kAudioObjectUnknown;
            break;
        case kAudioObjectPropertyManufacturer: name = CFSTR("Scubadive"); break;
        case kAudioObjectPropertyName:
            name = id == Input ? CFSTR("Scubadive Mic Input") :
                   id == Output ? CFSTR("Scubadive Mic Output") : CFSTR("Scubadive Mic");
            break;
        case kAudioObjectPropertyOwnedObjects:
            if (stream) EMPTY();
            if (qualifierSize) {
                if (!qualifier || qualifierSize % sizeof(AudioClassID))
                    return kAudioHardwareBadPropertySizeError;
                // All direct children of any one object share the same class.
                const AudioClassID child = id == Device ? kAudioStreamClassID : kAudioDeviceClassID;
                bool matches = false;
                for (UInt32 i = 0; i < qualifierSize; i += sizeof(AudioClassID)) {
                    AudioClassID requested;
                    memcpy(&requested, (const unsigned char *)qualifier + i, sizeof(requested));
                    if (requested == child || requested == kAudioObjectClassID ||
                        requested == kAudioObjectClassIDWildcard) {
                        matches = true;
                        break;
                    }
                }
                if (!matches) EMPTY();
            }
            if (id == Device) return copyValue(selected, streamBytes, cap, used, out);
            value = Device;
            break;
        default:
            if (id == Plugin) {
                switch (selector) {
                    case kAudioPlugInPropertyBundleID: name = CFSTR("dev.scubadive.mic.driver"); break;
                    case kAudioPlugInPropertyResourceBundle: name = CFSTR(""); break;
                    case kAudioPlugInPropertyDeviceList: value = Device; break;
                    case kAudioPlugInPropertyBoxList:
                    case kAudioPlugInPropertyClockDeviceList: EMPTY();
                    case kAudioPlugInPropertyTranslateUIDToBox:
                    case kAudioPlugInPropertyTranslateUIDToClockDevice:
                    case kAudioPlugInPropertyTranslateUIDToDevice: {
                        value = kAudioObjectUnknown;
                        if (!out) break;
                        if (qualifierSize != sizeof(CFStringRef) || !qualifier)
                            return kAudioHardwareBadPropertySizeError;
                        CFStringRef uid;
                        memcpy(&uid, qualifier, sizeof(uid));
                        if (selector == kAudioPlugInPropertyTranslateUIDToDevice && uid && CFEqual(uid, MIC_UID))
                            value = Device;
                        break;
                    }
                    default: return kAudioHardwareUnknownPropertyError;
                }
            } else if (id == Device) {
                switch (selector) {
                    case kAudioDevicePropertyDeviceUID: name = MIC_UID; break;
                    case kAudioDevicePropertyModelUID: name = CFSTR("dev.scubadive.mic.stereo"); break;
                    case kAudioDevicePropertyTransportType: value = kAudioDeviceTransportTypeVirtual; break;
                    case kAudioDevicePropertyRelatedDevices: value = Device; break;
                    case kAudioDevicePropertyClockDomain:
                    case kAudioDevicePropertyIsHidden:
                    case kAudioDevicePropertySafetyOffset:
                    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: value = 0; break;
                    case kAudioDevicePropertyDeviceCanBeDefaultDevice: value = input; break;
                    case kAudioDevicePropertyDeviceIsAlive:
                    case kAudioDevicePropertyClockIsStable: value = 1; break;
                    case kAudioDevicePropertyDeviceIsRunning: value = clients != 0; break;
                    case kAudioDevicePropertyClockAlgorithm: value = kAudioDeviceClockAlgorithmRaw; break;
                    case kAudioDevicePropertyZeroTimeStampPeriod: value = Capacity; break;
                    case kAudioDevicePropertyLatency: value = input ? Delay : 0; break;
                    case kAudioDevicePropertyStreams: return copyValue(selected, streamBytes, cap, used, out);
                    case kAudioObjectPropertyControlList: EMPTY();
                    case kAudioDevicePropertyNominalSampleRate: COPY(format.mSampleRate);
                    case kAudioDevicePropertyAvailableNominalSampleRates: COPY(rate);
                    case kAudioDevicePropertyPreferredChannelsForStereo: COPY(stereo);
                    case kAudioDevicePropertyPreferredChannelLayout: {
                        AudioChannelLayout layout = {.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo};
                        return copyValue(&layout, offsetof(AudioChannelLayout, mChannelDescriptions), cap, used, out);
                    }
                    default: return kAudioHardwareUnknownPropertyError;
                }
            } else {
                switch (selector) {
                    case kAudioStreamPropertyDirection: value = id == Input; break;
                    case kAudioStreamPropertyIsActive: value = streamEnabled[id - Input]; break;
                    case kAudioStreamPropertyTerminalType:
                        value = id == Input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker;
                        break;
                    case kAudioStreamPropertyStartingChannel: value = 1; break;
                    case kAudioStreamPropertyLatency: value = 0; break;
                    case kAudioStreamPropertyVirtualFormat:
                    case kAudioStreamPropertyPhysicalFormat: COPY(format);
                    case kAudioStreamPropertyAvailableVirtualFormats:
                    case kAudioStreamPropertyAvailablePhysicalFormats: COPY(available);
                    default: return kAudioHardwareUnknownPropertyError;
                }
            }
    }
#undef EMPTY
    if (name) {
        if (out && cap >= sizeof(name)) CFRetain(name);
        COPY(name);
    }
    COPY(value);
#undef COPY
}

static Boolean hasProperty(Driver driver, ID id, pid_t pid, const Address *address) {
    UInt32 size;
    return property(id, address, 0, NULL, 0, &size, NULL) == noErr;
}

static OSStatus settable(Driver driver, ID id, pid_t pid, const Address *address, Boolean *result) {
    if (!result) return kAudioHardwareIllegalOperationError;
    if (!hasProperty(driver, id, pid, address)) return kAudioHardwareUnknownPropertyError;
    *result = (id == Input || id == Output) && address->mSelector == kAudioStreamPropertyIsActive;
    return noErr;
}

static OSStatus dataSize(Driver driver, ID id, pid_t pid, const Address *address, UInt32 bytes,
                         const void *qualifier, UInt32 *size) {
    return property(id, address, bytes, qualifier, 0, size, NULL);
}

static OSStatus readData(Driver driver, ID id, pid_t pid, const Address *address, UInt32 bytes,
                         const void *qualifier, UInt32 cap, UInt32 *used, void *out) {
    if (!out) return kAudioHardwareIllegalOperationError;
    return property(id, address, bytes, qualifier, cap, used, out);
}

static OSStatus writeData(Driver driver, ID id, pid_t pid, const Address *address, UInt32 bytes,
                          const void *qualifier, UInt32 size, const void *data) {
    Boolean allowed;
    OSStatus status = settable(driver, id, pid, address, &allowed);
    if (status) return status;
    if (!allowed) return kAudioHardwareUnsupportedOperationError;
    if (!data || size != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
    UInt32 active;
    memcpy(&active, data, size);
    active = !!active;
    if (atomic_exchange(&streamEnabled[id - Input], active) != active) {
        clearTimeline();
        host->PropertiesChanged(host, id, 1, address);
    }
    return noErr;
}

// Serialize client count changes outside the render path. In particular,
// opening another reader must not discard an existing speaker's audio.
static OSStatus start(Driver driver, ID device, UInt32 client) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    if (!clients) clearTimeline();
    ++clients;
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}

static OSStatus stop(Driver driver, ID device, UInt32 client) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    if (clients && --clients == 0) clearTimeline();
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}

// One continuous timeline across starts. Recompute from the original epoch
// to avoid accumulating rounded mach ticks over a long-running session.
static OSStatus timestamp(Driver driver, ID device, UInt32 client, Float64 *sample,
                          UInt64 *time, UInt64 *seed) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    if (!sample || !time || !seed) return kAudioHardwareIllegalOperationError;
    UInt64 now = mach_absolute_time();
    *sample = floor((now - epoch) / (ticksPerFrame * Capacity)) * Capacity;
    *time = epoch + (UInt64)(*sample * ticksPerFrame);
    *seed = 1;
    return noErr;
}

static OSStatus supports(Driver driver, ID device, UInt32 client, UInt32 op,
                         Boolean *enabled, Boolean *inPlace) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    if (!enabled || !inPlace) return kAudioHardwareIllegalOperationError;
    *enabled = op == kAudioServerPlugInIOOperationReadInput || op == kAudioServerPlugInIOOperationWriteMix;
    *inPlace = true;
    return noErr;
}

static OSStatus boundary(Driver driver, ID device, UInt32 client, UInt32 op,
                         UInt32 count, const Cycle *cycle) {
    return device == Device ? noErr : kAudioHardwareBadDeviceError;
}

static OSStatus render(Driver driver, ID device, ID stream, UInt32 client, UInt32 op,
                       UInt32 count, const Cycle *cycle, void *buffer, void *secondary) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    if (!cycle || !buffer) return kAudioHardwareIllegalOperationError;
    bool reading = op == kAudioServerPlugInIOOperationReadInput;
    if (!reading && op != kAudioServerPlugInIOOperationWriteMix) return kAudioHardwareUnsupportedOperationError;
    if (stream != (reading ? Input : Output)) return kAudioHardwareBadObjectError;
    double sample = reading ? cycle->mInputTime.mSampleTime : cycle->mOutputTime.mSampleTime;
    if (!clients || !streamEnabled[0] || !streamEnabled[1] ||
        !isfinite(sample) || fabs(sample) >= 0x1p53 || count > Capacity) {
        if (reading) memset(buffer, 0, (size_t)count * FrameBytes);
    } else if (reading) {
        readFrames((int64_t)sample, count, buffer);
    } else {
        writeFrames((int64_t)sample, count, buffer);
    }
    return noErr;
}

static AudioServerPlugInDriverInterface callbacks = {
    .QueryInterface = query, .AddRef = retainDriver, .Release = releaseDriver,
    .Initialize = initialize, .CreateDevice = createDevice, .DestroyDevice = destroyDevice,
    .AddDeviceClient = clientChange, .RemoveDeviceClient = clientChange,
    .PerformDeviceConfigurationChange = configuration, .AbortDeviceConfigurationChange = configuration,
    .HasProperty = hasProperty, .IsPropertySettable = settable,
    .GetPropertyDataSize = dataSize, .GetPropertyData = readData, .SetPropertyData = writeData,
    .StartIO = start, .StopIO = stop, .GetZeroTimeStamp = timestamp,
    .WillDoIOOperation = supports, .BeginIOOperation = boundary,
    .DoIOOperation = render, .EndIOOperation = boundary,
};
