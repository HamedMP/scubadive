// Exercise the built bundle's actual HAL entry points in this process only.
// No device registration, system audio APIs or hardware access.
#include <CoreAudio/AudioServerPlugIn.h>
#include <assert.h>
#include <CoreFoundation/CFPlugIn.h>
#include <stdio.h>
#include <string.h>

static unsigned changes;
static OSStatus changed(AudioServerPlugInHostRef host, AudioObjectID id,
                        UInt32 count, const AudioObjectPropertyAddress *addresses) {
    assert(count == 1 && addresses->mSelector == kAudioStreamPropertyIsActive);
    ++changes;
    return noErr;
}

static void fetch(AudioServerPlugInDriverRef driver, AudioObjectID id,
                  AudioObjectPropertySelector key, AudioObjectPropertyScope scope,
                  void *data, UInt32 bytes) {
    AudioObjectPropertyAddress addr = {key, scope, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    assert((*driver)->HasProperty(driver, id, 0, &addr));
    assert(!(*driver)->GetPropertyDataSize(driver, id, 0, &addr, 0, NULL, &size));
    assert(size == bytes);
    assert(!(*driver)->GetPropertyData(driver, id, 0, &addr, 0, NULL, bytes, &size, data));
    assert(size == bytes);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    // Use Core Foundation discovery so a wrong UUID or missing factory in
    // Info.plist fails this test even when the binary exports the symbol.
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)argv[1], strlen(argv[1]), true);
    assert(url);
    CFPlugInRef plugin = CFPlugInCreate(NULL, url);
    assert(plugin);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugin);
    assert(factories && CFArrayGetCount(factories) == 1);
    AudioServerPlugInDriverRef d = CFPlugInInstanceCreate(NULL, CFArrayGetValueAtIndex(factories, 0),
                                                          kAudioServerPlugInTypeUUID);
    assert(d);
    void *queried = NULL;
    assert((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &queried) == 0);
    assert(queried == d);
    AudioServerPlugInHostInterface fakeHost = {.PropertiesChanged = changed};
    assert(!(*d)->Initialize(d, &fakeHost));
    const UInt32 global = kAudioObjectPropertyScopeGlobal;
    AudioObjectID device, input, output;
    fetch(d, kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, global, &device, sizeof(device));
    fetch(d, device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, &input, sizeof(input));
    fetch(d, device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, &output, sizeof(output));
    assert(input != output);
    UInt32 value;
    fetch(d, device, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput,
          &value, sizeof(value));
    assert(value == 1);
    fetch(d, device, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput,
          &value, sizeof(value));
    assert(value == 0);
    fetch(d, device, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeOutput,
          &value, sizeof(value));
    assert(value == 0);
    AudioObjectPropertyAddress owned = {kAudioObjectPropertyOwnedObjects, global, 0};
    AudioClassID classes[] = {kAudioDeviceClassID, kAudioStreamClassID};
    AudioObjectID children[2];
    assert(!(*d)->GetPropertyDataSize(d, device, 0, &owned, sizeof(classes[0]), classes, &value));
    assert(value == 0);
    assert(!(*d)->GetPropertyData(d, device, 0, &owned, sizeof(classes), classes,
                                  sizeof(children), &value, children));
    assert(value == sizeof(children) && children[0] == input && children[1] == output);
    owned.mScope = kAudioObjectPropertyScopePlayThrough;
    assert(!(*d)->HasProperty(d, device, 0, &owned));
    CFStringRef uid;
    fetch(d, device, kAudioDevicePropertyDeviceUID, global, &uid, sizeof(uid));
    assert(CFEqual(uid, CFSTR("dev.scubadive.mic")));
    CFRelease(uid);
    AudioStreamBasicDescription fmt;
    fetch(d, input, kAudioStreamPropertyPhysicalFormat, global, &fmt, sizeof(fmt));
    assert(fmt.mSampleRate == 48000 && fmt.mChannelsPerFrame == 2 && fmt.mBytesPerFrame == 8);
    UInt32 delay, period;
    fetch(d, device, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput, &delay, sizeof(delay));
    fetch(d, device, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, &value, sizeof(value));
    assert(value == 0);
    fetch(d, input, kAudioStreamPropertyLatency, global, &value, sizeof(value));
    assert(value == 0);
    fetch(d, device, kAudioDevicePropertyZeroTimeStampPeriod, global, &period, sizeof(period));
    assert(delay > 0 && delay < 4800 && period >= 10923);
    assert(!(*d)->StartIO(d, device, 1));
    Float64 sample;
    UInt64 time, seed;
    assert(!(*d)->GetZeroTimeStamp(d, device, 1, &sample, &time, &seed));
    assert(time && seed && sample >= 0 && (UInt64)sample % period == 0);
    AudioServerPlugInIOCycleInfo cycle = {0};
    float mix[256][2], mic[256][2], silence[256][2] = {0};
    for (int i = 0; i < 256; ++i) {
        mix[i][0] = (float)i / 256;
        mix[i][1] = -mix[i][0];
    }
#define READ(frame) do { \
    cycle.mInputTime.mSampleTime = (frame); \
    memset(mic, 0xff, sizeof(mic)); \
    assert(!(*d)->DoIOOperation(d, device, input, 1, kAudioServerPlugInIOOperationReadInput, \
                                256, &cycle, mic, NULL)); \
} while(0)
    READ(0);
    assert(!memcmp(mic, silence, sizeof(mic)));
    cycle.mOutputTime.mSampleTime = period - 64;
    assert(!(*d)->DoIOOperation(d, device, output, 1, kAudioServerPlugInIOOperationWriteMix,
                                256, &cycle, mix, NULL));
    assert(!(*d)->StartIO(d, device, 2));
    READ(period - 64 + delay - 256);
    assert(!memcmp(mic, silence, sizeof(mic)));
    READ(period - 64 + delay);
    assert(!memcmp(mic, mix, sizeof(mic)));
    READ(2 * period - 64 + delay);
    assert(!memcmp(mic, silence, sizeof(mic)));
    assert(!(*d)->StopIO(d, device, 2));
    assert(!(*d)->StopIO(d, device, 1));
    assert(!(*d)->StartIO(d, device, 1));
    READ(period - 64 + delay);
    assert(!memcmp(mic, silence, sizeof(mic)));
    assert(!(*d)->DoIOOperation(d, device, output, 1, kAudioServerPlugInIOOperationWriteMix,
                                256, &cycle, mix, NULL));
    AudioObjectPropertyAddress active = {kAudioStreamPropertyIsActive, global, 0};
    for (UInt32 enabled = 0; enabled <= 1; ++enabled) {
        assert(!(*d)->SetPropertyData(d, input, 0, &active, 0, NULL, sizeof(enabled), &enabled));
        READ(period - 64 + delay);
        assert(!memcmp(mic, silence, sizeof(mic)));
    }
    assert(changes == 2);
    assert(!(*d)->StopIO(d, device, 1));
    (*d)->Release(d);
    (*d)->Release(d);
    CFRelease(factories);
    CFRelease(plugin);
    CFRelease(url);
    puts("PASS Scubadive Mic factory, properties, timing, stereo wrap, stale silence and restart");
    return 0;
}
