// Native Audio Unit v2 MIDI processor. Hosts enter through the AudioComponent API.
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMIDI/CoreMIDI.h>
#include "EditorBridge.hpp"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <thread>
#include <vector>

namespace {
using namespace werk;
constexpr OSStatus invalid = kAudioUnitErr_InvalidPropertyValue;
constexpr uint32_t midiCapacity = 2048;
constexpr unsigned notifyCapacity = 32;

struct Listener {
    AudioUnitPropertyID property;
    AudioUnitPropertyListenerProc proc;
    void* context;
};
struct Notify {
    AURenderCallback proc{};
    void* context{};
};
struct Settings {
    HostCallbackInfo host{};
    AUMIDIOutputCallbackStruct midi{};
    std::array<Notify, notifyCapacity> notify{};
};

// Non-realtime operations can wait briefly for the render thread to publish.
// The render thread only attempts a single atomic operation and can always proceed.
struct Exchange {
    std::atomic_flag busy = ATOMIC_FLAG_INIT;
    EditorSnapshot snapshot{};
    std::array<bool, sizeof(Pattern)> changed{};
    bool haveChanges = false;
    bool resetRequested = false;
    std::array<Command, 128> commands{};
    size_t commandCount = 0;
    Settings settings{};
    bool settingsChanged = false;
    void lock() {
        while (busy.test_and_set(std::memory_order_acquire)) std::this_thread::yield();
    }
    bool try_lock() { return !busy.test_and_set(std::memory_order_acquire); }
    void unlock() { busy.clear(std::memory_order_release); }
};

// Multiple MIDI senders may enqueue concurrently. Each slot is released by the
// single render consumer. Full queues report an error and request note cleanup.
struct MidiQueue {
    struct Slot { std::atomic<uint64_t> sequence{}; Midi event{}; };
    std::array<Slot, midiCapacity> slots{};
    std::atomic<uint64_t> write{0};
    uint64_t read = 0;
    MidiQueue() {
        for (size_t i = 0; i < slots.size(); ++i) slots[i].sequence.store(i);
    }
    bool push(Midi event) {
        uint64_t pos = write.load(std::memory_order_relaxed);
        for (;;) {
            auto& slot = slots[pos % midiCapacity];
            auto seq = slot.sequence.load(std::memory_order_acquire);
            if (seq == pos) {
                if (!write.compare_exchange_weak(pos, pos + 1, std::memory_order_relaxed)) continue;
                slot.event = event;
                slot.sequence.store(pos + 1, std::memory_order_release);
                return true;
            }
            if (seq < pos) return false;
            pos = write.load(std::memory_order_relaxed);
        }
    }
    bool pop(Midi& event) {
        auto& slot = slots[read % midiCapacity];
        if (slot.sequence.load(std::memory_order_acquire) != read + 1) return false;
        event = slot.event;
        slot.sequence.store(read + midiCapacity, std::memory_order_release);
        ++read;
        return true;
    }
};

struct TimedInput { Midi message; uint64_t order; };

AudioStreamBasicDescription initialFormat() {
    AudioStreamBasicDescription f{};
    f.mSampleRate = 44100;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved;
    f.mBytesPerPacket = f.mBytesPerFrame = 4;
    f.mFramesPerPacket = 1;
    f.mChannelsPerFrame = 2;
    f.mBitsPerChannel = 32;
    return f;
}

struct Unit {
    AudioComponentPlugInInterface vtable{};
    AudioUnit instance{};
    Engine engine;
    Pattern pattern = demoPattern();
    Exchange shared;
    Settings renderSettings;
    MidiQueue input;
    std::array<TimedInput, midiCapacity> pending{};
    std::array<Midi, midiCapacity> blockInput{};
    size_t pendingCount = 0;
    uint64_t eventOrder = 0;
    std::atomic<bool> resetNeeded{false}, recoverNeeded{false};
    std::atomic<uint64_t> discardBefore{0};
    std::atomic<bool> initialized{false};
    std::atomic<bool> bypass{false};
    std::atomic<OSStatus> lastError{noErr};
    std::vector<float> silence;
    AudioStreamBasicDescription format = initialFormat();
    UInt32 maxFrames = 4096;
    UInt32 allocateBuffer = 1;
    UInt32 offline = 0;
    int presetNumber = 0;
    NSString* presetName = @"Relay Study";
    std::mutex listenerMutex;
    std::vector<Listener> listeners;
    Unit() {
        shared.snapshot.pattern = pattern;
        shared.snapshot.armed = true;
        std::fill_n(shared.snapshot.heads, 8, -1);
    }
    void announce(AudioUnitPropertyID property) {
        std::vector<Listener> copy;
        {
            std::lock_guard lock(listenerMutex);
            copy = listeners;
        }
        for (auto& l : copy)
            if (l.property == property && l.proc) l.proc(l.context, instance, property, kAudioUnitScope_Global, 0);
    }
    // A preset overwrites every pattern field. Changes to a single control
    // merge into the render-owned pattern without undoing recorded MIDI.
    void replaceLocked(const Pattern& replacement, int number, NSString* name) {
        shared.snapshot.pattern = replacement;
        shared.changed.fill(true);
        shared.haveChanges = true;
        shared.resetRequested = true;
        presetNumber = number;
        presetName = [name copy];
    }
    template<class T> void setField(T& field, double value) {
        field = static_cast<T>(value);
        auto offset = reinterpret_cast<const unsigned char*>(&field)
                    - reinterpret_cast<const unsigned char*>(&shared.snapshot.pattern);
        std::fill_n(shared.changed.begin() + offset, sizeof(T), true);
        shared.haveChanges = true;
    }
    void mergeLocked() {
        if (!shared.haveChanges) return;
        auto* dest = reinterpret_cast<unsigned char*>(&pattern);
        auto* src = reinterpret_cast<const unsigned char*>(&shared.snapshot.pattern);
        for (size_t n = 0; n < sizeof(pattern); ++n) {
            if (shared.changed[n]) dest[n] = src[n];
        }
        shared.changed.fill(false);
        shared.haveChanges = false;
    }
    void prepareRender() {
        if (!shared.try_lock()) return;
        mergeLocked();
        if (shared.settingsChanged) {
            renderSettings = shared.settings;
            shared.settingsChanged = false;
        }
        if (shared.resetRequested) engine.reset();
        for (size_t i = 0; i < shared.commandCount; ++i) engine.command(shared.commands[i]);
        shared.commandCount = 0;
        shared.resetRequested = false;
        shared.unlock();
    }
    void publish(const Clock& clock) {
        if (!shared.try_lock()) return;
        // An edit made during this render wins over a simultaneous recording
        // into the same field. Edits to other fields preserve that recording.
        mergeLocked();
        shared.snapshot.pattern = pattern;
        shared.snapshot.effectiveTempo = pattern.hostSync ? (clock.beatValid ? clock.tempo : 0) : pattern.tempo;
        shared.snapshot.playing = engine.playing();
        shared.snapshot.paused = engine.paused();
        shared.snapshot.armed = engine.armed();
        for (int i = 0; i < 8; ++i) shared.snapshot.heads[i] = engine.playing() ? engine.stepIndex(i) : -1;
        shared.unlock();
    }
    void cancelQueuedInput() {
        const auto boundary = input.write.load();
        auto prior = discardBefore.load();
        while (prior < boundary && !discardBefore.compare_exchange_weak(prior, boundary)) {}
    }
    size_t gather(UInt32 frames) {
        Midi msg;
        // Skip earlier enqueued keys after an overflow/reset, including a
        // producer which had claimed a slot but had yet to finish publishing.
        const auto cutoff = discardBefore.load(std::memory_order_acquire);
        for (size_t n = 0; n < midiCapacity && pendingCount < pending.size() && input.pop(msg); ++n)
            if (input.read > cutoff) pending[pendingCount++] = {msg, eventOrder++};
        std::sort(pending.begin(), pending.begin() + pendingCount, [](const auto& a, const auto& b) {
            return a.message.frame < b.message.frame ||
                  (a.message.frame == b.message.frame && a.order < b.order);
        });
        size_t n = 0;
        while (n < pendingCount && pending[n].message.frame < frames) {
            blockInput[n] = pending[n].message;
            ++n;
        }
        for (size_t i = n; i < pendingCount; ++i) {
            pending[i].message.frame -= frames;
            pending[i-n] = pending[i];
        }
        pendingCount -= n;
        return n;
    }
};

OSStatus openUnit(void* self, AudioComponentInstance instance) {
    static_cast<Unit*>(self)->instance = instance;
    return noErr;
}
OSStatus closeUnit(void* self) { delete static_cast<Unit*>(self); return noErr; }
OSStatus initialize(Unit* u) {
    if (u->initialized.load()) return noErr;
    try { u->silence.assign(u->maxFrames * 2, 0.f); } catch (...) { return kAudioUnitErr_FailedInitialization; }
    u->initialized.store(true);
    return noErr;
}
OSStatus uninitialize(Unit* u) {
    u->initialized.store(false);
    u->resetNeeded.store(true);
    u->pendingCount = 0;
    Midi drop;
    while (u->input.pop(drop)) {}
    return noErr;
}
OSStatus reset(Unit* u, AudioUnitScope scope, AudioUnitElement element) {
    if (element) return kAudioUnitErr_InvalidElement;
    if (scope != kAudioUnitScope_Global && scope != kAudioUnitScope_Output) return kAudioUnitErr_InvalidScope;
    u->cancelQueuedInput();
    u->resetNeeded.store(true);
    return noErr;
}

struct Property { UInt32 size{}; bool writable{}; };
OSStatus describe(AudioUnitPropertyID id, AudioUnitScope scope, AudioUnitElement el, Property& p) {
    if (el != 0) return kAudioUnitErr_InvalidElement;
    bool global = scope == kAudioUnitScope_Global, output = scope == kAudioUnitScope_Output;
    if (id == kAudioUnitProperty_ElementCount || id == kAudioUnitProperty_ParameterList) {
        if (!global && !output && scope != kAudioUnitScope_Input) return kAudioUnitErr_InvalidScope;
        p = {id == kAudioUnitProperty_ElementCount ? UInt32(sizeof(UInt32)) : 0u, false};
        return noErr;
    }
    if (id == kAudioUnitProperty_SampleRate && (global || output)) {
        p = {sizeof(Float64), true}; return noErr;
    }
    if (output) {
        if (id == kAudioUnitProperty_StreamFormat) { p = {sizeof(AudioStreamBasicDescription), true}; return noErr; }
        if (id == kAudioUnitProperty_ShouldAllocateBuffer) { p = {sizeof(UInt32), true}; return noErr; }
    }
    if (!global) return kAudioUnitErr_InvalidScope;
    switch (id) {
        case kAudioUnitProperty_ClassInfo:
        case kAudioUnitProperty_ClassInfoFromDocument: p = {sizeof(CFPropertyListRef), true}; break;
        case kAudioUnitProperty_MIDIOutputCallbackInfo:
        case kAudioUnitProperty_FactoryPresets: p = {sizeof(CFArrayRef), false}; break;
        case kAudioUnitProperty_MIDIOutputCallback: p = {sizeof(AUMIDIOutputCallbackStruct), true}; break;
        case kAudioUnitProperty_HostCallbacks: p = {sizeof(HostCallbackInfo), true}; break;
        case kAudioUnitProperty_BypassEffect:
        case kAudioUnitProperty_OfflineRender:
        case kAudioUnitProperty_MaximumFramesPerSlice: p = {sizeof(UInt32), true}; break;
        case kAudioUnitProperty_LastRenderError: p = {sizeof(OSStatus), false}; break;
        case kAudioUnitProperty_TailTime:
        case kAudioUnitProperty_Latency: p = {sizeof(Float64), false}; break;
        case kAudioUnitProperty_SupportedNumChannels: p = {2 * sizeof(AUChannelInfo), false}; break;
        case kAudioUnitProperty_CocoaUI: p = {sizeof(AudioUnitCocoaViewInfo), false}; break;
        case kAudioUnitProperty_PresentPreset: p = {sizeof(AUPreset), true}; break;
        case kEditorSnapshot: p = {sizeof(EditorSnapshot), false}; break;
        case kEditorEdit: p = {sizeof(EditorEdit), true}; break;
        default: return kAudioUnitErr_InvalidProperty;
    }
    return noErr;
}
OSStatus propertyInfo(Unit*, AudioUnitPropertyID id, AudioUnitScope scope, AudioUnitElement el, UInt32* size, Boolean* write) {
    Property p; auto err = describe(id, scope, el, p);
    if (!err) { if (size) *size = p.size; if (write) *write = p.writable; }
    return err;
}

OSStatus getProperty(Unit* u, AudioUnitPropertyID id, AudioUnitScope scope, AudioUnitElement el, void* out, UInt32* size) {
    if (!size) return paramErr;
    Property p; auto err = describe(id, scope, el, p);
    if (err) return err;
    if (*size < p.size || (!out && p.size)) return invalid;
    *size = p.size;
    switch (id) {
        case kAudioUnitProperty_ParameterList: break;
        case kAudioUnitProperty_ElementCount: *static_cast<UInt32*>(out) = scope == kAudioUnitScope_Input ? 0 : 1; break;
        case kAudioUnitProperty_SupportedNumChannels: {
            auto* channels = static_cast<AUChannelInfo*>(out);
            channels[0] = {0,1}; channels[1] = {0,2};
            break;
        }
        case kAudioUnitProperty_SampleRate: *static_cast<Float64*>(out) = u->format.mSampleRate; break;
        case kAudioUnitProperty_StreamFormat: *static_cast<AudioStreamBasicDescription*>(out) = u->format; break;
        case kAudioUnitProperty_ShouldAllocateBuffer: *static_cast<UInt32*>(out) = u->allocateBuffer; break;
        case kAudioUnitProperty_MaximumFramesPerSlice: *static_cast<UInt32*>(out) = u->maxFrames; break;
        case kAudioUnitProperty_BypassEffect: *static_cast<UInt32*>(out) = u->bypass.load(); break;
        case kAudioUnitProperty_OfflineRender: *static_cast<UInt32*>(out) = u->offline; break;
        case kAudioUnitProperty_Latency:
        case kAudioUnitProperty_TailTime: *static_cast<Float64*>(out) = 0; break;
        case kAudioUnitProperty_LastRenderError: *static_cast<OSStatus*>(out) = u->lastError.exchange(noErr); break;
        case kEditorSnapshot: {
            std::lock_guard lock(u->shared);
            *static_cast<EditorSnapshot*>(out) = u->shared.snapshot;
            break;
        }
        case kAudioUnitProperty_ClassInfo:
        case kAudioUnitProperty_ClassInfoFromDocument: {
            std::lock_guard lock(u->shared);
            const auto& pattern = u->shared.snapshot.pattern;
            NSDictionary* state = @{@"version":@0, @"type":@((UInt32)'aumi'), @"subtype":@((UInt32)'wks8'),
                @"manufacturer":@((UInt32)'StMc'), @"name":u->presetName, @"preset-number":@(u->presetNumber),
                @"bypass":@(u->bypass.load()), @"data":[NSData dataWithBytes:&pattern length:sizeof(pattern)]};
            *static_cast<CFPropertyListRef*>(out) = CFBridgingRetain(state);
            break;
        }
        case kAudioUnitProperty_PresentPreset: {
            std::lock_guard lock(u->shared);
            *static_cast<AUPreset*>(out) = {u->presetNumber, (CFStringRef)CFBridgingRetain(u->presetName)};
            break;
        }
        case kAudioUnitProperty_FactoryPresets: {
            static const AUPreset presets[] = {{0,CFSTR("Relay Study")},{1,CFSTR("Blank")}};
            const void* values[] = {&presets[0], &presets[1]};
            *static_cast<CFArrayRef*>(out) = CFArrayCreate(nullptr, values, 2, nullptr);
            break;
        }
        case kAudioUnitProperty_MIDIOutputCallbackInfo:
            *static_cast<CFArrayRef*>(out) = (CFArrayRef)CFBridgingRetain(@[@"W8 MIDI Out"]); break;
        case kAudioUnitProperty_CocoaUI: {
            Class factory = NSClassFromString(@"WerkstattViewFactory");
            if (!factory) return kAudioUnitErr_InvalidProperty;
            auto* info = static_cast<AudioUnitCocoaViewInfo*>(out);
            info->mCocoaAUViewBundleLocation = (CFURLRef)CFBridgingRetain([NSBundle bundleForClass:factory].bundleURL);
            info->mCocoaAUViewClass[0] = (CFStringRef)CFRetain(CFSTR("WerkstattViewFactory"));
            break;
        }
        default: return kAudioUnitErr_InvalidProperty;
    }
    return noErr;
}

OSStatus editLocked(Unit* u, const EditorEdit& e) {
    auto& p = u->shared.snapshot.pattern;
    auto integer = [&](int lo,int hi) { return std::isfinite(e.value) && e.value >= lo && e.value <= hi && e.value == std::floor(e.value); };
    auto field = [&](auto& target, int lo, int hi) -> OSStatus {
        if (!integer(lo,hi)) return invalid;
        u->setField(target,e.value);
        return noErr;
    };
    switch (e.field) {
        case EditField::Start:
        case EditField::Stop:
        case EditField::Pause:
        case EditField::Panic: {
            auto& shared = u->shared;
            if (shared.commandCount == shared.commands.size()) return kAudioUnitErr_CannotDoInCurrentContext;
            const auto cmd = e.field == EditField::Start ? Command::Start :
                             e.field == EditField::Stop ? Command::Stop :
                             e.field == EditField::Pause ? Command::Pause : Command::Panic;
            shared.commands[shared.commandCount++] = cmd;
            return noErr;
        }
        case EditField::HostSync: return field(p.hostSync,0,1);
        case EditField::Quantize: return field(p.quantize,0,1);
        case EditField::Record: return field(p.record,0,1);
        case EditField::SelectedTrack: return field(p.selectedTrack,0,7);
        case EditField::Tempo:
            if (!std::isfinite(e.value) || e.value < 20 || e.value > 300) return invalid;
            u->setField(p.tempo, e.value); return noErr;
        default: break;
    }
    if (e.track < 0 || e.track >= 8) return invalid;
    auto& t = p.tracks[e.track];
    switch (e.field) {
        case EditField::Length:
            if (!integer(16,64) || int(e.value) % 16) return invalid;
            return field(t.length,16,64);
        case EditField::Enabled: return field(t.enabled,0,1);
        case EditField::Channel: return field(t.channel,1,16);
        case EditField::TrackVelocity: return field(t.velocity,1,127);
        case EditField::Volume: return field(t.volume,0,127);
        case EditField::Pan: return field(t.pan,0,127);
        default: break;
    }
    if (e.step < 0 || e.step >= 64) return invalid;
    auto& step = t.steps[e.step];
    switch (e.field) {
        case EditField::StepOn: return field(step.on,0,1);
        case EditField::StepNote: return field(step.note,0,127);
        case EditField::StepVelocity: return field(step.velocity,1,127);
        case EditField::Gate: return field(step.gate,1,100);
        case EditField::Offset: return field(step.offset,-49,50);
        default: return invalid;
    }
}

OSStatus readState(Unit* u, CFPropertyListRef data) {
    if (!data || CFGetTypeID(data) != CFDictionaryGetTypeID()) return invalid;
    NSDictionary* dict = (__bridge NSDictionary*)data;
    NSData* bytes = dict[@"data"];
    if (![bytes isKindOfClass:NSData.class] || bytes.length != sizeof(Pattern)) return invalid;
    for (NSString* key in @[@"version", @"type", @"subtype", @"manufacturer"])
        if (!dict[key] || CFGetTypeID((__bridge CFTypeRef)dict[key]) != CFNumberGetTypeID()) return invalid;
    if ([dict[@"version"] doubleValue] != 0 || [dict[@"type"] doubleValue] != 'aumi' ||
        [dict[@"subtype"] doubleValue] != 'wks8' || [dict[@"manufacturer"] doubleValue] != 'StMc')
        return invalid;
    Pattern pattern;
    [bytes getBytes:&pattern length:sizeof(pattern)];
    if (!valid(pattern)) return invalid;
    NSString* name = dict[@"name"];
    NSNumber* number = dict[@"preset-number"];
    NSNumber* bypass = dict[@"bypass"];
    if (name && ![name isKindOfClass:NSString.class]) return invalid;
    if (number && (CFGetTypeID((__bridge CFTypeRef)number) != CFNumberGetTypeID() ||
                   number.doubleValue != number.intValue)) return invalid;
    if (bypass && (![bypass isKindOfClass:NSNumber.class] ||
                   (bypass.doubleValue != 0 && bypass.doubleValue != 1))) return invalid;
    std::lock_guard lock(u->shared);
    u->replaceLocked(pattern, number ? number.intValue : -1, name ?: @"User Pattern");
    if (bypass) u->bypass.store(bypass.boolValue);
    return noErr;
}
OSStatus setProperty(Unit* u, AudioUnitPropertyID id, AudioUnitScope scope, AudioUnitElement el, const void* data, UInt32 size) {
    Property p; auto err = describe(id, scope, el, p);
    if (err) return err;
    if (!p.writable) return kAudioUnitErr_PropertyNotWritable;
    if (id == kAudioUnitProperty_HostCallbacks) {
        // The host may provide an older, shorter version ending at transportStateProc.
        if (size > sizeof(HostCallbackInfo) || size % sizeof(void*) || (size && !data)) return invalid;
        std::lock_guard lock(u->shared);
        u->shared.settings.host = {};
        if (size) memcpy(&u->shared.settings.host, data, size);
        u->shared.settingsChanged = true;
        return noErr;
    }
    if (!data || size != p.size) return invalid;
    switch (id) {
        case kAudioUnitProperty_MIDIOutputCallback: {
            std::lock_guard lock(u->shared);
            u->shared.settings.midi = *static_cast<const AUMIDIOutputCallbackStruct*>(data);
            u->shared.settingsChanged = true;
            return noErr;
        }
        case kAudioUnitProperty_ClassInfo:
        case kAudioUnitProperty_ClassInfoFromDocument:
            err = readState(u,*static_cast<const CFPropertyListRef*>(data));
            if (err) return err;
            break;
        case kAudioUnitProperty_PresentPreset: {
            const auto& pr = *static_cast<const AUPreset*>(data);
            std::lock_guard lock(u->shared);
            if (pr.presetNumber == 0) u->replaceLocked(demoPattern(), 0, @"Relay Study");
            else if (pr.presetNumber == 1) u->replaceLocked(emptyPattern(), 1, @"Blank");
            else if (pr.presetNumber < 0 && pr.presetName && CFGetTypeID(pr.presetName) == CFStringGetTypeID()) {
                u->presetNumber = pr.presetNumber;
                u->presetName = [(__bridge NSString*)pr.presetName copy];
            } else return invalid;
            break;
        }
        case kEditorEdit: {
            const auto& edit = *static_cast<const EditorEdit*>(data);
            {
                std::lock_guard lock(u->shared);
                err = editLocked(u, edit);
                if (err) return err;
                if (edit.field < EditField::Start) {
                    u->presetNumber = -1;
                    u->presetName = @"User Pattern";
                }
            }
            if (edit.field < EditField::Start) u->announce(kAudioUnitProperty_ClassInfo);
            return noErr;
        }
        case kAudioUnitProperty_StreamFormat: {
            if (u->initialized.load()) return kAudioUnitErr_Initialized;
            auto f = *static_cast<const AudioStreamBasicDescription*>(data);
            auto flags = f.mFormatFlags;
            bool planar = flags & kAudioFormatFlagIsNonInterleaved;
            if (!std::isfinite(f.mSampleRate) || f.mSampleRate < 1000 || f.mSampleRate > 768000 ||
                f.mFormatID != kAudioFormatLinearPCM || f.mChannelsPerFrame < 1 || f.mChannelsPerFrame > 2 ||
                !(flags & kAudioFormatFlagIsFloat) || (flags & kAudioFormatFlagIsBigEndian) ||
                f.mBitsPerChannel != 32 || f.mFramesPerPacket != 1 ||
                f.mBytesPerFrame != (planar ? 4 : 4 * f.mChannelsPerFrame) || f.mBytesPerPacket != f.mBytesPerFrame)
                return kAudioUnitErr_FormatNotSupported;
            u->format = f;
            break;
        }
        case kAudioUnitProperty_SampleRate: {
            if (u->initialized.load()) return kAudioUnitErr_Initialized;
            auto rate = *static_cast<const Float64*>(data);
            if (!std::isfinite(rate) || rate < 1000 || rate > 768000) return invalid;
            u->format.mSampleRate = rate;
            break;
        }
        case kAudioUnitProperty_MaximumFramesPerSlice: {
            if (u->initialized.load()) return kAudioUnitErr_Initialized;
            auto frames = *static_cast<const UInt32*>(data);
            if (!frames || frames > 1048576) return invalid;
            u->maxFrames = frames;
            break;
        }
        case kAudioUnitProperty_ShouldAllocateBuffer:
            if (u->initialized.load()) return kAudioUnitErr_Initialized;
            u->allocateBuffer = *static_cast<const UInt32*>(data) != 0; break;
        case kAudioUnitProperty_OfflineRender: u->offline = *static_cast<const UInt32*>(data) != 0; break;
        case kAudioUnitProperty_BypassEffect: u->bypass.store(*static_cast<const UInt32*>(data) != 0); break;
        default: return kAudioUnitErr_InvalidProperty;
    }
    u->announce(id);
    return noErr;
}
OSStatus addListener(Unit* u, AudioUnitPropertyID id, AudioUnitPropertyListenerProc proc, void* context) {
    if (!proc) return paramErr;
    std::lock_guard lock(u->listenerMutex);
    u->listeners.push_back({id, proc, context});
    return noErr;
}
OSStatus removeListeners(Unit* u, AudioUnitPropertyID id, AudioUnitPropertyListenerProc proc, bool match, void* context) {
    std::lock_guard lock(u->listenerMutex);
    auto& list = u->listeners;
    list.erase(std::remove_if(list.begin(), list.end(), [&](auto& l) {
        return l.property == id && l.proc == proc && (!match || l.context == context);
    }),list.end());
    return noErr;
}
OSStatus removeListener(Unit* u, AudioUnitPropertyID id, AudioUnitPropertyListenerProc proc) {
    return removeListeners(u,id,proc,false,nullptr);
}
OSStatus removeListenerContext(Unit* u, AudioUnitPropertyID id, AudioUnitPropertyListenerProc proc, void* context) {
    return removeListeners(u,id,proc,true,context);
}
OSStatus addNotify(Unit* u, AURenderCallback proc, void* context) {
    if (!proc) return paramErr;
    std::lock_guard lock(u->shared);
    for (auto& entry : u->shared.settings.notify) if (!entry.proc) {
        entry = {proc,context};
        u->shared.settingsChanged = true;
        return noErr;
    }
    return kAudioUnitErr_CannotDoInCurrentContext;
}
OSStatus removeNotify(Unit* u, AURenderCallback proc, void* context) {
    std::lock_guard lock(u->shared);
    for (auto& entry : u->shared.settings.notify)
        if (entry.proc == proc && entry.context == context) entry = {};
    u->shared.settingsChanged = true;
    return noErr;
}
OSStatus inputMidi(Unit* u, UInt32 status, UInt32 a, UInt32 b, UInt32 offset) {
    if (status < 0x80 || status > 0xef || a > 127 || b > 127) return invalid;
    if (!u->input.push({offset,static_cast<uint8_t>(status),static_cast<uint8_t>(a),static_cast<uint8_t>(b)})) {
        u->cancelQueuedInput();
        u->recoverNeeded.store(true);
        return kAudioUnitErr_CannotDoInCurrentContext;
    }
    return noErr;
}
Clock currentClock(Unit* u) {
    Clock clock{u->format.mSampleRate,0,0,false,false};
    auto& host = u->renderSettings.host;
    if (host.beatAndTempoProc &&
        !host.beatAndTempoProc(host.hostUserData, &clock.beat, &clock.tempo)) {
        clock.beatValid = std::isfinite(clock.beat) && std::isfinite(clock.tempo) && clock.tempo > 0;
    }
    Boolean playing = false, cycling = false;
    OSStatus status = kAudioUnitErr_CannotDoInCurrentContext;
    if (host.transportStateProc2)
        status = host.transportStateProc2(host.hostUserData,&playing,nullptr,nullptr,nullptr,&cycling,&clock.cycleStart,&clock.cycleEnd);
    if (status && host.transportStateProc)
        status = host.transportStateProc(host.hostUserData,&playing,nullptr,nullptr,&cycling,&clock.cycleStart,&clock.cycleEnd);
    clock.hostPlaying = !status && playing;
    clock.cycling = !status && cycling;
    return clock;
}
OSStatus render(Unit* u, AudioUnitRenderActionFlags* flags, const AudioTimeStamp* stamp,
                UInt32 bus, UInt32 frames, AudioBufferList* buffers) {
    if (!u->initialized.load()) return kAudioUnitErr_Uninitialized;
    if (!stamp) return paramErr;
    if (bus) return kAudioUnitErr_InvalidElement;
    if (frames > u->maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
    u->prepareRender();
    const auto notify = [&](auto phase) {
        AudioUnitRenderActionFlags f = (flags ? *flags : 0u) | phase;
        for (auto& n : u->renderSettings.notify) if (n.proc) n.proc(n.context,&f,stamp,bus,frames,buffers);
    };
    notify(kAudioUnitRenderAction_PreRender);
    if (buffers) {
        // Logic can supply an empty list to a MIDI processor. Hosts asking for
        // audio receive silence on the timing bus in their negotiated format.
        for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
            auto& b = buffers->mBuffers[i];
            if (i >= 2 || b.mNumberChannels > 2) return kAudioUnitErr_FormatNotSupported;
            const UInt32 bytes = frames * 4 * b.mNumberChannels;
            if (b.mData) {
                if (b.mDataByteSize < bytes) return kAudioUnitErr_InvalidPropertyValue;
                memset(b.mData,0,bytes);
            } else if (u->allocateBuffer) {
                b.mData = u->silence.data() + (b.mNumberChannels == 1 ? i * u->maxFrames : 0);
                memset(b.mData,0,bytes);
            } else if (bytes) return kAudioUnitErr_NoConnection;
            b.mDataByteSize = bytes;
        }
    }
    if (flags) *flags |= kAudioUnitRenderAction_OutputIsSilence;
    if (u->resetNeeded.exchange(false)) { u->pendingCount = 0; u->engine.reset(); }
    if (u->recoverNeeded.exchange(false)) { u->pendingCount = 0; u->engine.recoverOutput(); }
    auto clock = currentClock(u);
    auto count = u->gather(frames);
    auto& output = u->renderSettings.midi;
    OSStatus result = noErr;
    // Timestamps inside MIDI packets are frame offsets from this render's
    // AudioTimeStamp (AudioUnitProperties.h). One stream carries all channels.
    alignas(MIDIPacketList) unsigned char storage[4096]{};
    auto* list = reinterpret_cast<MIDIPacketList*>(storage);
    auto* packet = MIDIPacketListInit(list);
    auto send = [&] {
        if (list->numPackets && output.midiOutputCallback && !result)
            result = output.midiOutputCallback(output.userData,stamp,0,list);
        packet = MIDIPacketListInit(list);
    };
    u->engine.render(u->pattern,clock,frames,u->blockInput.data(),count,[&](Midi event) {
        if (!output.midiOutputCallback || result) return;
        const Byte bytes[] = {event.status,event.d1,event.d2};
        auto type = event.status & 0xf0;
        unsigned length = type == 0xc0 || type == 0xd0 ? 2u : 3u;
        auto* next = MIDIPacketListAdd(list,sizeof(storage),packet,event.frame,length,bytes);
        if (!next) {
            send();
            next = MIDIPacketListAdd(list,sizeof(storage),packet,event.frame,length,bytes);
        }
        packet = next;
    },u->bypass.load());
    send();
    if (result) { u->lastError.store(result); u->recoverNeeded.store(true); }
    u->publish(clock);
    notify(kAudioUnitRenderAction_PostRender);
    return result;
}
OSStatus getParameter(Unit*,AudioUnitParameterID,AudioUnitScope,AudioUnitElement,AudioUnitParameterValue*) {
    return kAudioUnitErr_InvalidParameter;
}
OSStatus setParameter(Unit*,AudioUnitParameterID,AudioUnitScope,AudioUnitElement,AudioUnitParameterValue,UInt32) {
    return kAudioUnitErr_InvalidParameter;
}
AudioComponentMethod lookup(SInt16 selector) {
#define METHOD(id, fn) case id: return reinterpret_cast<AudioComponentMethod>(fn)
    switch (selector) {
        METHOD(kAudioUnitInitializeSelect,initialize);
        METHOD(kAudioUnitUninitializeSelect,uninitialize);
        METHOD(kAudioUnitGetPropertyInfoSelect,propertyInfo);
        METHOD(kAudioUnitGetPropertySelect,getProperty);
        METHOD(kAudioUnitSetPropertySelect,setProperty);
        METHOD(kAudioUnitGetParameterSelect,getParameter);
        METHOD(kAudioUnitSetParameterSelect,setParameter);
        METHOD(kAudioUnitResetSelect,reset);
        METHOD(kAudioUnitRenderSelect,render);
        METHOD(kMusicDeviceMIDIEventSelect,inputMidi);
        METHOD(kAudioUnitAddPropertyListenerSelect,addListener);
        METHOD(kAudioUnitRemovePropertyListenerSelect,removeListener);
        METHOD(kAudioUnitRemovePropertyListenerWithUserDataSelect,removeListenerContext);
        METHOD(kAudioUnitAddRenderNotifySelect,addNotify);
        METHOD(kAudioUnitRemoveRenderNotifySelect,removeNotify);
        default: return nullptr;
    }
#undef METHOD
}
} // namespace

extern "C" __attribute__((visibility("default")))
AudioComponentPlugInInterface* WerkstattFactory(const AudioComponentDescription* description) {
    if (!description || description->componentType != 'aumi' ||
        description->componentSubType != 'wks8' || description->componentManufacturer != 'StMc') return nullptr;
    Unit* u = new (std::nothrow) Unit;
    if (!u) return nullptr;
    u->vtable = {openUnit,closeUnit,lookup,nullptr};
    return &u->vtable;
}
