// Small native test and audition host. The AU is registered in this process only.
#pragma once
#import <AppKit/AppKit.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMIDI/CoreMIDI.h>
#include "EditorBridge.hpp"
#include <array>
#include <stdexcept>
#include <string>
#include <cstdio>

namespace audition {
inline void check(OSStatus result, const char *action) {
    if (result != noErr) throw std::runtime_error(std::string(action) + " (" + std::to_string(result) + ")");
}
struct Event { UInt32 frame; UInt8 status, a, b; };
struct Host {
    static constexpr UInt32 maxFrames = 4096;
    AudioUnit unit = nullptr;
    __strong NSBundle *bundle = nil;
    std::array<Event, 8192> events{};
    size_t count = 0;
    bool malformed = false, playing = false, changed = true;
    double sampleRate = 48000, bpm = 112, beat = 0, timeline = 0, samples = 0;
    UInt32 frames = 0;
    std::array<float, maxFrames> silentL{}, silentR{};
    Host() = default;
    Host(const Host&) = delete;
    ~Host() { if (unit) { AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit); } }

    static OSStatus clock(void *ref, Float64 *outBeat, Float64 *outTempo) {
        auto &h = *static_cast<Host*>(ref);
        if (outBeat) *outBeat = h.beat;
        if (outTempo) *outTempo = h.bpm;
        return noErr;
    }
    static OSStatus transport(void *ref, Boolean *play, Boolean *jump, Float64 *sample,
                              Boolean *cycle, Float64 *start, Float64 *end) {
        auto &h = *static_cast<Host*>(ref);
        if (play) *play = h.playing;
        if (jump) *jump = h.changed;
        if (sample) *sample = h.timeline;
        if (cycle) *cycle = false;
        if (start) *start = 0;
        if (end) *end = 0;
        return noErr;
    }
    static OSStatus midi(void *ref, const AudioTimeStamp *stamp, UInt32 cable,
                         const MIDIPacketList *list) {
        auto &h = *static_cast<Host*>(ref);
        if (cable || !stamp || stamp->mSampleTime != h.samples) h.malformed = true;
        const MIDIPacket *packet = &list->packet[0];
        for (UInt32 i = 0; i < list->numPackets; ++i) {
            const auto frame = packet->timeStamp;
            for (size_t j = 0; j < packet->length;) {
                const auto *data = packet->data + j;
                const int kind = data[0] >> 4;
                const size_t width = kind == 12 || kind == 13 ? 2 : 3;
                if (kind < 8 || kind > 14 || j + width > packet->length ||
                    frame >= h.frames || h.count == h.events.size()) {
                    h.malformed = true; break;
                }
                h.events[h.count++] = {static_cast<UInt32>(frame), data[0], data[1],
                                       static_cast<UInt8>(width == 3 ? data[2] : 0)};
                j += width;
            }
            packet = MIDIPacketNext(packet);
        }
        return noErr;
    }
    void load(NSString *path, double rate = 48000) {
        sampleRate = rate;
        bundle = [NSBundle bundleWithPath:path.stringByStandardizingPath];
        NSError *error = nil;
        if (!bundle || ![bundle loadAndReturnError:&error])
            throw std::runtime_error(error.localizedDescription.UTF8String ?: "Cannot load component bundle");
        NSDictionary *property = bundle.infoDictionary[@"AudioComponents"][0];
        CFBundleRef cf = CFBundleGetBundleWithIdentifier((__bridge CFStringRef)bundle.bundleIdentifier);
        auto factory = reinterpret_cast<AudioComponentFactoryFunction>(
            CFBundleGetFunctionPointerForName(cf, (__bridge CFStringRef)property[@"factoryFunction"]));
        if (!factory) throw std::runtime_error("Cannot resolve component factory");
        AudioComponentDescription desc{kAudioUnitType_MIDIProcessor,'wks8','StMc',
            kAudioComponentFlag_SandboxSafe | kAudioComponentFlag_Unsearchable,0};
        static const AudioComponent component = AudioComponentRegister(&desc, (__bridge CFStringRef)property[@"name"],
                                                [property[@"version"] unsignedIntValue], factory);
        if (!component) throw std::runtime_error("Cannot register AU in audition host");
        check(AudioComponentInstanceNew(component, &unit), "Opening component");
        HostCallbackInfo callbacks{};
        callbacks.hostUserData = this;
        callbacks.beatAndTempoProc = clock;
        callbacks.transportStateProc = transport;
        set(kAudioUnitProperty_HostCallbacks, callbacks);
        AUMIDIOutputCallbackStruct out{midi, this};
        set(kAudioUnitProperty_MIDIOutputCallback, out);
        UInt32 maximum = maxFrames;
        set(kAudioUnitProperty_MaximumFramesPerSlice, maximum);
        check(AudioUnitSetProperty(unit, kAudioUnitProperty_SampleRate, kAudioUnitScope_Output,
                                   0, &sampleRate, sizeof(sampleRate)), "Setting AU sample rate");
        check(AudioUnitInitialize(unit), "Initializing component");
    }
    template<typename T> void set(AudioUnitPropertyID id, const T &value) {
        check(AudioUnitSetProperty(unit, id, kAudioUnitScope_Global, 0, &value, sizeof(value)), "Setting AU property");
    }
    template<typename T> T get(AudioUnitPropertyID id) {
        T value{};
        UInt32 bytes = sizeof(value);
        check(AudioUnitGetProperty(unit, id, kAudioUnitScope_Global, 0, &value, &bytes), "Reading AU property");
        if (bytes != sizeof(value)) throw std::runtime_error("Unexpected AU property size");
        return value;
    }
    void edit(werk::EditField field, double val = 0, int track = 0, int step = 0) {
        set(werk::kEditorEdit, werk::EditorEdit{field,track,step,val});
    }
    werk::EditorSnapshot snapshot() { return get<werk::EditorSnapshot>(werk::kEditorSnapshot); }
    void toggle(bool state) {
        if (playing != state) { playing = state; changed = true; }
    }
    void seek(double to) { beat = to; timeline = to * sampleRate * 60 / bpm; changed = true; }
    OSStatus render(UInt32 length) {
        if (length > maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
        count = 0; frames = length;
        AudioUnitRenderActionFlags flags = 0;
        AudioTimeStamp stamp{};
        stamp.mSampleTime = samples; stamp.mFlags = kAudioTimeStampSampleTimeValid;
        struct { UInt32 number; AudioBuffer buffers[2]; } io{2, {
            {1, UInt32(length * sizeof(float)), silentL.data()},
            {1, UInt32(length * sizeof(float)), silentR.data()}}};
        auto result = AudioUnitRender(unit, &flags, &stamp, 0, length, reinterpret_cast<AudioBufferList*>(&io));
        changed = false; samples += length;
        if (playing) { beat += length * bpm / (60 * sampleRate); timeline += length; }
        return result;
    }
    NSView *view() {
        auto info = get<AudioUnitCocoaViewInfo>(kAudioUnitProperty_CocoaUI);
        NSURL *location = CFBridgingRelease(info.mCocoaAUViewBundleLocation);
        NSString *className = CFBridgingRelease(info.mCocoaAUViewClass[0]);
        NSBundle *ui = [NSBundle bundleWithURL:location];
        if (!ui || ![ui load]) throw std::runtime_error("Cannot load AU editor bundle");
        id<AUCocoaUIBase> factory = [[NSClassFromString(className) alloc] init];
        NSView *v = [factory uiViewForAudioUnit:unit withSize:NSZeroSize];
        if (!v) throw std::runtime_error("Cannot open AU editor");
        return v;
    }
};
}
