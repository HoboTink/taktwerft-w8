// Capture the shipped W8 AU in a private host. Editor and synthesizer share
// a 48 kHz sample clock so each video frame shows the actual transport state.
#import "Host.hpp"
#include "Voices.hpp"
#include <array>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>
using namespace audition;

// The normal view timer invokes this selector at 20 Hz. Step it with virtual
// time during offline capture so wall-clock encoder speed cannot move the grid.
@interface NSView (W8FilmRefresh)
- (void)poll:(BOOL)force;
@end

namespace {
constexpr int rate=48000, fps=24, samplesPerFrame=rate/fps;
constexpr int seconds=35, videoFrames=seconds*fps, totalSamples=seconds*rate;
int sampleAtBar(int index) { return int(std::lround(index*4.*60*rate/112.)); }
void require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}
NSView *findControl(NSView *view, NSString *identifier) {
    if ([view.identifier isEqualToString:identifier]) return view;
    for (NSView *child in view.subviews) {
        NSView *match=findControl(child,identifier);
        if (match) return match;
    }
    return nil;
}
void click(NSView *editor, NSString *identifier) {
    auto *control=(NSButton*)findControl(editor,identifier);
    if (![control isKindOfClass:NSButton.class] || !control.enabled)
        throw std::runtime_error(std::string("Unavailable AU control: ")+identifier.UTF8String);
    [control performClick:nil];
}
void put16(std::ostream &out,uint16_t value) { out.put(value&255); out.put(value>>8); }
void put32(std::ostream &out,uint32_t value) { put16(out,value&65535); put16(out,value>>16); }

NSData *captureEditor(NSView *view) {
    [view poll:NO];
    [view layoutSubtreeIfNeeded]; [view displayIfNeeded];
    auto *bitmap=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
    require(bitmap.pixelsWide>=1024 && bitmap.pixelsHigh>=726,"Editor capture too small");
    return [bitmap representationUsingType:NSBitmapImageFileTypeJPEG
        properties:@{NSImageCompressionFactor:@.92}];
}

struct NativePerformance {
    Host host;
    Voices synth{rate};
    int sample=0, kickHits=0, hitsAfterChange=0;
    bool sawChange=false;
    std::array<int,8> hits{};
    double energy=0, peak=0;
    std::ofstream wave, log;
    NativePerformance(NSString *au,NSString *preset, const std::string &directory)
        :wave(directory+"/performance.wav",std::ios::binary), log(directory+"/performance-events.tsv") {
        require(bool(wave)&&bool(log),"Cannot create capture files");
        host.load(au);
        if (![preset isEqualToString:@"factory"]) {
            NSError *err=nil;
            NSData *data=[NSData dataWithContentsOfFile:preset options:0 error:&err];
            id state=data?[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
                                    format:nullptr error:&err]:nil;
            require(state!=nil,"Cannot read Night Service preset");
            host.set(kAudioUnitProperty_ClassInfo,(__bridge CFPropertyListRef)state);
        }
        auto p=host.snapshot().pattern;
        require(p.hostSync && p.tempo==112 && p.tracks[0].length==16 &&
                p.tracks[2].length==48 && p.tracks[4].length==16 &&
                !p.tracks[4].steps[14].on,"Unexpected starting lengths, clock, or kick step 15");
        for(int ch=0;ch<8;++ch) require(p.tracks[ch].enabled && p.tracks[ch].channel==ch+1,"Each lane must play on its own channel");
        wave.write("RIFF",4); put32(wave,totalSamples*4+36); wave.write("WAVEfmt ",8); put32(wave,16);
        put16(wave,1); put16(wave,2); put32(wave,rate); put32(wave,rate*4); put16(wave,4); put16(wave,16);
        wave.write("data",4); put32(wave,totalSamples*4);
        host.toggle(true);
    }
    void renderUntil(int end) {
        std::array<float,1024> left,right;
        while(sample<end) {
            int n=std::min(end-sample,int(left.size()));
            check(host.render(n),"Rendering W8 into Audition voices");
            require(!host.malformed,"Malformed MIDI");
            for(size_t i=0;i<host.count;i++) {
                const auto& e=host.events[i]; int ch=e.status&15, at=sample+e.frame;
                log<<at<<'\t'<<int(e.status)<<'\t'<<int(e.a)<<'\t'<<int(e.b)<<'\n';
                if ((e.status>>4)==9 && e.b) {
                    require(ch<8,"Unexpected demo channel");
                    ++hits[ch];
                    if (ch==4) {
                        ++kickHits;
                        int step=std::lround(at*112./(rate*15.));
                        if (step%16==14) {
                            require(sawChange,"Kick pickup before live edit");
                            ++hitsAfterChange;
                        }
                    }
                }
            }
            perform(synth,host,left.data(),right.data(),n);
            for(int i=0;i<n;++i) {
                const double a=left[i], b=right[i];
                peak=std::max({std::abs(a),std::abs(b),peak}); energy+=a*a+b*b;
                put16(wave,uint16_t(int16_t(std::lround(a*32767))));
                put16(wave,uint16_t(int16_t(std::lround(b*32767))));
            }
            sample+=n;
        }
    }
};

void film(NSString *au, NSString *preset, NSString *dir, bool proof) {
    auto performance=std::make_unique<NativePerformance>(au,preset,std::string(dir.fileSystemRepresentation));
    auto &music=*performance;
    NSView *editor=music.host.view();
    NSWindow *window=[[NSWindow alloc] initWithContentRect:editor.frame
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed=NO; window.contentView=editor; [window display];
    require([editor respondsToSelector:@selector(poll:)],"Native AU editor refresh selector unavailable");
    auto *pipe=[NSPipe pipe];
    auto *encoder=[[NSTask alloc] init];
    encoder.executableURL=[NSURL fileURLWithPath:@"/usr/bin/env"];
    encoder.arguments=@[@"ffmpeg",@"-nostdin",@"-hide_banner",@"-loglevel",@"error",@"-y",
        @"-framerate",@"24",@"-f",@"image2pipe",@"-vcodec",@"mjpeg",@"-i",@"pipe:0",
        @"-vf",@"scale=1536:-2:flags=lanczos:out_color_matrix=bt709,setsar=1",
        @"-c:v",@"libx264",@"-threads",@"3",@"-preset",@"veryfast",@"-crf",@"15",
        @"-colorspace",@"bt709",@"-color_trc",@"bt709",@"-color_primaries",@"bt709",
        @"-pix_fmt",@"yuv420p",@"-movflags",@"+faststart",[dir stringByAppendingPathComponent:@"editor.mp4"]];
    encoder.standardInput=pipe;
    NSError *error=nil;
    require([encoder launchAndReturnError:&error],"Cannot start video encoder");
    NSFileHandle *input=pipe.fileHandleForWriting;
    auto enteredPage=[&](NSString *name,int first) {
        click(editor,name);
        NSButton *pad=(NSButton*)findControl(editor,@"pad-3-1");
        require([pad.accessibilityLabel containsString:[NSString stringWithFormat:@"step %d,",first]],"Exposed page mismatch");
    };
    const std::array<int,8> bars={3,4,8,9,10,11,12,16};
    int cue=0, unique=0;
    NSData *still=nil;
    std::array<int32_t,8> previousHeads={};
    bool lastPlaying=false;
    auto renderTo=[&](int end,bool &refresh) {
        while(cue<int(bars.size()) && sampleAtBar(bars[cue])<end) {
            music.renderUntil(sampleAtBar(bars[cue]));
            switch(bars[cue]) {
                case 3: click(editor,@"Select track 5, Kick"); break;
                case 4:
                    click(editor,@"pad-5-15");
                    music.sawChange=music.host.snapshot().pattern.tracks[4].steps[14].on;
                    require(music.sawChange,"Kick step 15 edit did not reach the AU");
                    break;
                case 8: click(editor,@"Select track 3, Glass"); enteredPage(@"Show steps 33–48",33); break;
                case 9: enteredPage(@"Show steps 1–16",1); break;
                case 10: enteredPage(@"Show steps 17–32",17); break;
                case 11: enteredPage(@"Show steps 33–48",33); break;
                case 12: enteredPage(@"Show steps 1–16",1); click(editor,@"Select track 1, Bass"); break;
                case 16: music.host.toggle(false); break;
            }
            std::cout<<"Bar "<<bars[cue]+1<<" · native UI cue at sample "<<music.sample<<'\n'<<std::flush;
            ++cue; refresh=true;
        }
        music.renderUntil(end);
    };
    const int count=proof?18:videoFrames;
    for(int frame=0;frame<count;frame++) @autoreleasepool {
        bool refresh=false;
        renderTo(frame*samplesPerFrame+1,refresh);
        auto status=music.host.snapshot();
        if (frame==0 || refresh || lastPlaying!=bool(status.playing) ||
            !std::equal(previousHeads.begin(),previousHeads.end(),status.heads)) {
            still=captureEditor(editor);
            if (frame==0) [still writeToFile:[dir stringByAppendingPathComponent:@"opening.jpg"] atomically:YES];
            std::copy_n(status.heads,8,previousHeads.begin());
            lastPlaying=status.playing; ++unique;
        }
        require(still.length>10000,"Empty AU editor frame");
        require([input writeData:still error:&error],"Video encoder stopped");
    }
    [input closeFile]; [encoder waitUntilExit];
    require(encoder.terminationStatus==0,"Video encoding failed");
    bool refresh=false; renderTo(totalSamples,refresh);
    if (!proof) {
        require(music.kickHits==76 && music.hitsAfterChange==12,"Unexpected kick comparison count");
        require(std::all_of(music.hits.begin(),music.hits.end(),[](int n){return n>0;}),"Empty lane");
        require(music.peak>.1 && music.peak<.99 && music.energy/totalSamples>.001,"Level out of bounds");
        std::cout<<count<<" frames, "<<unique<<" distinct editor states; "<<music.kickHits<<" kick hits, "
                 <<music.hitsAfterChange<<" live-added hits. Stereo sample peak "<<music.peak
                 <<", RMS "<<std::sqrt(music.energy/(2.*totalSamples))<<'\n';
    }
    window.contentView=nil; [window close];
}
}
int main(int argc,char **argv) { @autoreleasepool {
    try {
        require(argc==4 || argc==5,"Usage: capture plugin preset directory [proof]");
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        @try {
            film([NSString stringWithUTF8String:argv[1]],[NSString stringWithUTF8String:argv[2]],
                [NSString stringWithUTF8String:argv[3]],argc==5);
        } @catch(NSException *exception) {
            throw std::runtime_error(exception.reason.UTF8String ?: "Capture failed");
        }
    } catch(const std::exception& e) { std::cerr<<e.what()<<'\n'; return 1; }
} }
