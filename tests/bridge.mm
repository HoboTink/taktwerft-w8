// Cross-check a packaged AUv2 through Apple's AUAudioUnit host API. Registration
// lasts for this process only. Supply the absolute path to the .component.
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#include "Host.hpp"
#include <cstdio>
#include <atomic>
#include <thread>
#include <stdexcept>

static void require(bool pass, const char* message) {
    if (!pass) throw std::runtime_error(message);
}
static void checkInputAndState(audition::Host& host) {
    using audition::check;
    check(host.render(256), "Initial render");
    // Exercise two asynchronous keyboard senders with simultaneously held notes.
    std::atomic<bool> rejected{false};
    auto producer = [&](int channel, int note) {
        for (int i=0; i<128; ++i) {
            if (MusicDeviceMIDIEvent(host.unit,0x90|channel,note,93,0) ||
                MusicDeviceMIDIEvent(host.unit,0x80|channel,note,0,0)) rejected.store(true);
        }
    };
    std::thread one(producer,0,31), two(producer,1,32);
    one.join(); two.join();
    require(!rejected.load(),"Concurrent MIDI inputs rejected within capacity");
    check(host.render(256),"Concurrent input");
    int on = 0, off = 0;
    for (size_t i=0; i<host.count; ++i) {
        auto kind = host.events[i].status >> 4;
        if (kind == 9) ++on;
        if (kind == 8) ++off;
    }
    require(on==256 && off==256 && !host.malformed,"Concurrent MIDI edges lost");
    // Keep one key sounding, enqueue other keys, then overflow while trying to
    // release one of them. Recovery must clear both sounding and queued notes.
    check(MusicDeviceMIDIEvent(host.unit,0x90,33,90,0),"Hold key");
    check(host.render(256),"Held key");
    int sent = 0;
    while (sent < 65536 && !MusicDeviceMIDIEvent(host.unit,0x90,34,90,0)) ++sent;
    require(sent>0 && sent<65536,"Input queue did not signal saturation");
    require(MusicDeviceMIDIEvent(host.unit,0x80,34,0,0)!=noErr,"Expected full input queue");
    check(host.render(256),"Input overflow recovery");
    unsigned quietChannels=0;
    bool released=false;
    for (size_t i=0; i<host.count; ++i) {
        auto event = host.events[i];
        require((event.status>>4)!=9,"Stale note-on after overflow cleanup");
        if ((event.status>>4)==8 && event.a==33) released=true;
        if ((event.status>>4)==11 && event.a==120) quietChannels|=1u<<(event.status&15);
    }
    require(released && quietChannels==0xffff, "Incomplete overflow recovery");
    check(MusicDeviceMIDIEvent(host.unit,0x90,35,91,0),"Post-recovery input");
    check(host.render(256),"Post-recovery render");
    require(host.count==1 && host.events[0].a==35,"Queue did not resume normal input");

    // The MIDI-only entry can render with a valid list containing zero audio
    // buffers. Host-owned audio buffers are optional for MIDI generation.
    AudioBufferList empty{}; AudioUnitRenderActionFlags flags=0;
    AudioTimeStamp stamp{}; stamp.mSampleTime=host.samples; stamp.mFlags=kAudioTimeStampSampleTimeValid;
    check(AudioUnitRender(host.unit,&flags,&stamp,0,256,&empty),"MIDI-only render");

    NSDictionary* state = CFBridgingRelease(host.get<CFPropertyListRef>(kAudioUnitProperty_ClassInfo));
    for (NSDictionary* override in @[@{@"version":@NO}, @{@"data":@"broken"},
                                     @{@"type":@"aumi"}, @{@"name":@YES},
                                     @{@"preset-number":@YES}, @{@"bypass":@"true"}]) {
        NSMutableDictionary* invalid=[state mutableCopy];
        [invalid addEntriesFromDictionary:override];
        CFPropertyListRef property=(__bridge CFPropertyListRef)invalid;
        require(AudioUnitSetProperty(host.unit,kAudioUnitProperty_ClassInfo,kAudioUnitScope_Global,0,
                                    &property,sizeof(property))!=noErr,"Malformed preset accepted");
    }
    NSDictionary* after = CFBridgingRelease(host.get<CFPropertyListRef>(kAudioUnitProperty_ClassInfo));
    require([state isEqual:after],"Malformed preset damaged current state");
    puts("PASS  Concurrent MIDI senders, overflow release and recovery, zero-audio-buffer render, malformed preset rejection.");
}
int main(int argc, char** argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "Supply the component path.");
            audition::Host registered;
            registered.load([NSString stringWithUTF8String:argv[1]]);
            checkInputAndState(registered);
            AudioComponentDescription desc{'aumi','wks8','StMc',0,0};
            NSError* error = nil;
            AUAudioUnit* unit = [[AUAudioUnit alloc] initWithComponentDescription:desc
                options:kAudioComponentInstantiation_LoadInProcess error:&error];
            require(unit != nil, error.localizedDescription.UTF8String ?: "Apple AUAudioUnit could not instantiate the component");
            require(unit.inputBusses.count == 0 && unit.outputBusses.count == 1, "Unexpected bridge bus layout");
            require(unit.MIDIOutputNames.count == 1, "Bridged MIDI output missing");
            require(unit.scheduleMIDIEventBlock != nil, "Bridged MIDI input missing");
            auto presets = unit.factoryPresets;
            require(presets.count == 2, "Factory presets unavailable through AUAudioUnit");
            NSDictionary* demo = unit.fullStateForDocument;
            require(demo[@"data"] != nil, "Missing state for document");
            unit.currentPreset = presets[1];
            require(![demo[@"data"] isEqual:unit.fullState[@"data"]], "Preset switch failed");
            unit.fullStateForDocument = demo;
            require([demo[@"data"] isEqual:unit.fullStateForDocument[@"data"]], "Document recall failed");

            __block bool moving = true;
            __block double beat = 0;
            __block int noteOns = 0;
            __block bool externalOn = false, externalOff = false;
            __block int64_t sample = 0;
            unit.musicalContextBlock = ^BOOL(double* tempo,double* num,NSInteger* den,double* pos,NSInteger* next,double* measure) {
                if (tempo) *tempo = 120.;
                if (num) *num = 4;
                if (den) *den = 4;
                if (pos) *pos = beat;
                if (next) *next = 0;
                if (measure) *measure = 0;
                return YES;
            };
            unit.transportStateBlock = ^BOOL(AUHostTransportStateFlags* flags,double* pos,double* start,double* end) {
                if (flags) *flags = moving ? AUHostTransportStateMoving : (AUHostTransportStateFlags)0;
                if (pos) *pos = sample;
                if (start) *start = 0;
                if (end) *end = 4;
                return YES;
            };
            unit.MIDIOutputEventBlock = ^OSStatus(AUEventSampleTime t,uint8_t cable,NSInteger n,const uint8_t* bytes) {
                if (cable) return paramErr;
                for (NSInteger i=0; i<n;) {
                    auto byte = bytes[i];
                    auto kind = byte >> 4;
                    int length = kind == 12 || kind == 13 ? 2 : 3;
                    if (i+length > n || kind < 8 || kind > 14) return paramErr;
                    if (kind == 9 && bytes[i+2]) ++noteOns;
                    if (bytes[i+1] == 117 && kind == 9 && bytes[i+2] == 109 && t == sample+17) externalOn = true;
                    if (bytes[i+1] == 117 && kind == 8 && t == sample+193) externalOff = true;
                    i += length;
                }
                return noErr;
            };
            auto render = unit.renderBlock;
            auto input = unit.scheduleMIDIEventBlock;
            require([unit allocateRenderResourcesAndReturnError:&error], error.localizedDescription.UTF8String ?: "Cannot allocate bridge resources");
            auto buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:unit.outputBusses[0].format frameCapacity:512];
            buffer.frameLength = 512;
            auto renderOne = ^{
                AudioUnitRenderActionFlags flags = 0;
                AudioTimeStamp ts{};
                ts.mSampleTime = sample; ts.mFlags = kAudioTimeStampSampleTimeValid;
                audition::check(render(&flags,&ts,512,0,buffer.mutableAudioBufferList,nil),"Bridged render");
                sample += 512; beat += 512.*2./unit.outputBusses[0].format.sampleRate;
            };
            renderOne();
            require(noteOns > 0, "Demo notes absent through AUAudioUnit renderBlock");
            moving = false;
            uint8_t on[] = {0x95,117,109}, off[] = {0x85,117,0};
            input(sample+17,0,sizeof(on),on);
            input(sample+193,0,sizeof(off),off);
            renderOne();
            require(externalOn && externalOff,"Timestamped external notes did not cross the AUAudioUnit bridge");
            [unit deallocateRenderResources];
            printf("PASS  Apple AUAudioUnit bridge: bundle, buses, factory presets, document recall, host timeline, demo playback and timestamped MIDI input/output.\n");
            return 0;
        } catch (const std::exception& ex) {
            fprintf(stderr,"FAIL  %s\n",ex.what());
            return 1;
        }
    }
}
