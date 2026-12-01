// Presentation feedback for user-operated controls. Included by the Cocoa editor
// and its interaction tests. No dependency on the AU, MIDI or audio render code.
#pragma once
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>

namespace w8 {

using DetentTestSink = void (^)(bool anchor, bool clickSound);

// Make a mono, 16-bit PCM WAV of a softly damped detent and its spring returning.
// 512 samples at 44.1 kHz is 11.6 ms. The result is immutable and shared.
inline NSData *detentClickWAV() {
    static NSData *data = []() -> NSData * {
        constexpr unsigned sampleRate=44100, frameCount=512, sampleBytes=frameCount*2;
        std::array<uint8_t,44+sampleBytes> wav{};
        auto put16=[&](int offset,uint16_t n) {
            wav[offset]=uint8_t(n);
            wav[offset+1]=uint8_t(n>>8);
        };
        auto put32=[&](int offset,uint32_t n) {
            put16(offset,uint16_t(n)); put16(offset+2,uint16_t(n>>16));
        };
        std::memcpy(wav.data(),"RIFF",4); put32(4,36+sampleBytes);
        std::memcpy(wav.data()+8,"WAVEfmt ",8); put32(16,16);
        put16(20,1); put16(22,1); put32(24,sampleRate); put32(28,sampleRate*2);
        put16(32,2); put16(34,16);
        std::memcpy(wav.data()+36,"data",4); put32(40,sampleBytes);

        uint32_t seed=0xb7f1803du;
        double previousNoise=0;
        constexpr double tau=6.283185307179586;
        for (unsigned i=0;i<frameCount;++i) {
            double t=double(i)/sampleRate;
            seed^=seed<<13; seed^=seed>>17; seed^=seed<<5;
            double noise=double(seed)/2147483648.-1.;
            double attack=std::min(1.,t/.00017);
            double impact=(.40*std::sin(tau*1510*t)+.19*std::sin(tau*2840*t))*std::exp(-t/.00165);
            double brush=.18*(noise-previousNoise)*std::exp(-t/.00078);
            double springTime=std::max(0.,t-.00215);
            double spring=.12*std::sin(tau*1120*springTime)*std::exp(-springTime/.0019);
            double fade=std::min(1.,double(frameCount-1-i)/32.);
            int16_t pcm=int16_t(std::lround(32767*std::clamp((attack*(impact+brush)+spring)*fade,-1.,1.)));
            put16(44+i*2,uint16_t(pcm));
            previousNoise=noise;
        }
        return [NSData dataWithBytes:wav.data() length:wav.size()];
    }();
    return data;
}

// The editor calls setDetentSound(self,false) during construction to register
// its own state. The association releases the sound and test sink with the view.
// A unique runtime selector gives the editor and an external test host the same key.
inline NSMutableDictionary *detentState(NSView *editor, bool create) {
    if (!editor || !NSThread.isMainThread) return nil;
    const void *key=static_cast<const void *>(sel_registerName("studioTaktwerftW8DetentFeedbackState"));
    NSMutableDictionary *state=objc_getAssociatedObject(editor,key);
    if (create && !state) {
        state=[NSMutableDictionary dictionary];
        objc_setAssociatedObject(editor,key,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

inline bool detentSound(NSView *editor) {
    return detentState(editor,false)[@"sound"]!=nil;
}

inline void setDetentSound(NSView *editor,bool enabled) {
    NSMutableDictionary *state=detentState(editor,true);
    if (!state) return;
    NSSound *sound=state[@"sound"];
    if (enabled && !sound) {
        sound=[[NSSound alloc] initWithData:detentClickWAV()];
        sound.volume=.20f;
        if (sound) state[@"sound"]=sound;
    } else if (!enabled && sound) {
        if (sound.playing) [sound stop];
        [state removeObjectForKey:@"sound"];
    }
}

// A test-host observer replaces both side effects. Capturing emitted requests
// lets tests run silently on Macs without a haptic input device.
inline void setDetentTestSink(NSView *editor, DetentTestSink observer) {
    NSMutableDictionary *state=detentState(editor,true);
    if (observer) state[@"observer"]=[observer copy];
    else [state removeObjectForKey:@"observer"];
    [state removeObjectForKey:@"last"];
}

inline void performDetent(NSView *control,bool anchor) {
    if (!NSThread.isMainThread) return;
    NSMutableDictionary *state=nil;
    for (NSView *view=control; view && !state; view=view.superview) state=detentState(view,false);
    if (!state) return;

    using Clock=std::chrono::steady_clock;
    const auto seconds=std::chrono::duration<double>(Clock::now().time_since_epoch()).count();
    NSNumber *previous=state[@"last"];
    if (previous && seconds-previous.doubleValue<.038) return;
    state[@"last"]=@(seconds);

    NSSound *sound=state[@"sound"];
    DetentTestSink observer=state[@"observer"];
    if (observer) { observer(anchor,sound!=nil); return; }

    [NSHapticFeedbackManager.defaultPerformer
        performFeedbackPattern:anchor ? NSHapticFeedbackPatternLevelChange : NSHapticFeedbackPatternAlignment
        performanceTime:NSHapticFeedbackPerformanceTimeNow];
    if (sound && !sound.playing) {
        sound.currentTime=0;
        [sound play];
    }
}

} // namespace w8
