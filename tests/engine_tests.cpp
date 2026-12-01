#include "../src/Engine.hpp"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <limits>
#include <tuple>
#include <vector>

using namespace werk;

static int checks = 0;
static void check(bool condition, const char* message) {
    ++checks;
    if (!condition) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}
using Event = std::tuple<int64_t, int, int, int>;
struct Rig {
    Engine engine;
    Pattern p = emptyPattern();
    Clock clock{48000, 0., 120., true, true};
    std::vector<Event> out;
    int64_t elapsed = 0;
    Rig() {
        p.hostSync = 0; p.tempo = 120.;
        for (auto& t : p.tracks) t.enabled = 0;
    }
    void block(int frames, std::vector<Midi> in = {}, bool bypass = false) {
        size_t priorSize = out.size();
        engine.render(p,clock,frames,in.data(),in.size(),[&](Midi m) {
            if (m.frame >= static_cast<uint32_t>(frames)) {
                std::cerr << "event outside buffer\n"; std::exit(1);
            }
            if (out.size() > priorSize && std::get<0>(out.back()) > elapsed+m.frame) {
                std::cerr << "events out of order\n"; std::exit(1);
            }
            out.emplace_back(elapsed+m.frame,m.status,m.d1,m.d2);
        },bypass);
        elapsed += frames;
        if (clock.hostPlaying) clock.beat += clock.tempo*frames/(60.*clock.sampleRate);
    }
    void advance(int frames, int blockSize = 257) {
        while (frames) { int n = std::min(frames,blockSize); block(n); frames -= n; }
    }
    int match(int64_t at, int status, int a, int b = -1) {
        return static_cast<int>(std::count_if(out.begin(),out.end(),[&](const Event& e) {
            return std::get<0>(e)==at && std::get<1>(e)==status &&
                   std::get<2>(e)==a && (b<0 || std::get<3>(e)==b);
        }));
    }
    int count(int status, int a = -1) {
        return static_cast<int>(std::count_if(out.begin(),out.end(),[&](const Event& e) {
            return std::get<1>(e)==status && (a<0 || std::get<2>(e)==a);
        }));
    }
};

static void patternChecks() {
    auto p = demoPattern();
    check(valid(p), "demo is valid"); check(valid(emptyPattern()), "empty patch is valid");
    int lengths[] = {16,32,48,64,16,32,16,48};
    for (int i = 0; i < 8; ++i) {
        check(p.tracks[i].length==lengths[i], "demo length");
        check(p.tracks[i].channel==i+1, "demo output channel");
    }
    p.tempo = std::numeric_limits<double>::quiet_NaN();
    check(!valid(p),"reject invalid tempo");
    p = demoPattern(); p.tracks[2].length=17; check(!valid(p),"reject invalid length");
    p = demoPattern(); p.tracks[7].steps[63].offset=-101; check(!valid(p),"reject invalid dormant slot");
}
static void independentTracks() {
    Rig r;
    for (int i=0; i<8; ++i) {
        auto& t = r.p.tracks[i]; t.enabled=1; t.length=(i%4+1)*16;
        t.steps[0]={1, static_cast<uint8_t>(50+i),100,68,0};
    }
    r.advance(128*6000);
    for (int i=0; i<8; ++i) {
        int len=(i%4+1)*16, expected=(128+len-1)/len;
        check(r.count(0x90+i)==expected, "independent number of loops");
        for (int tick=0;tick<128;tick+=len) {
            check(r.match(tick*6000,0x90+i,50+i,100)==1,"sixteenth grid onsets");
            check(r.match(tick*6000+4080,0x80+i,50+i)==1,"gate sample position");
        }
    }
}
static void fractionalTiming() {
    auto play = [](int b, double rate) {
        Rig r; r.p = demoPattern(); r.p.tempo=117.3; r.p.hostSync=0;
        r.clock.sampleRate=rate;
        r.p.tracks[2].steps[4].offset=-27; r.p.tracks[3].steps[24].offset=43;
        r.advance(350000,b); return r.out;
    };
    for (double rate : {44100.,48000.,96000.}) {
        check(play(64,rate)==play(997,rate), "buffer-independent fractional timing");
        check(play(64,rate)==play(16384,rate), "large blocks match small buffers");
    }
}
static void hostAndTransport() {
    Rig r; auto& t=r.p.tracks[0]; t.enabled=1;
    t.steps[0]={1,48,100,100,0}; t.steps[4]={1,52,83,75,0};
    r.p.hostSync=1; r.clock.hostPlaying=false; r.block(128);
    check(!r.engine.playing() && r.count(0x90)==0,"wait for host");
    r.clock.beat=1.; r.clock.hostPlaying=true; r.block(2000);
    check(r.match(128,0x90,52,83)==1,"host musical location");
    r.clock.beat=0.; r.block(64);
    check(r.match(2128,0x80,52)==1 && r.match(2128,0x90,48)==1,"seek releases and repositions");
    r.clock.hostPlaying=false; r.block(32);
    check(r.match(2192,0x80,48)==1,"host stop releases");
    r.clock.beat=0.; r.clock.hostPlaying=true; r.clock.tempo=60.; r.advance(12001);
    check(r.match(2224+12000,0x80,48)==1,"host BPM overrides local BPM");
    r.engine.command(Command::Stop); r.block(1024);
    check(!r.engine.playing() && !r.engine.armed(), "stop stays disarmed during host playback");
    r.engine.command(Command::Start); r.block(64);
    check(r.engine.playing(),"start follows moving host");
    Rig free;
    free.p.tracks[0].enabled=1; free.p.tracks[0].steps[1]={1,60,100,80,0};
    free.block(3000); free.engine.command(Command::Pause); free.block(203);
    check(free.engine.paused() && std::abs(free.engine.beatPosition()-.125)<1.e-10,"pause freezes beat");
    free.engine.command(Command::Start); free.block(3001);
    check(free.match(6203,0x90,60)==1,"free resume from frozen beat");
    free.engine.command(Command::Panic); free.block(1);
    check(free.match(6204,0x80,60)==1 && free.count(0xb0,120)==1 &&
          free.count(0xbf,123)==1 && !free.engine.armed(),"panic releases and disarms");
}
static void cycleWrap() {
    Rig r; r.p.hostSync=1; r.p.record=1; r.p.selectedTrack=1;
    r.clock.cycling=true; r.clock.cycleStart=0.; r.clock.cycleEnd=4.;
    r.clock.beat=3.75;
    auto& t=r.p.tracks[0]; t.enabled=1;
    t.steps[15]={1,49,100,100,0}; t.steps[0]={1,52,91,75,0};
    // The split falls inside one host callback. The input key straddles it.
    r.block(8000,{{5800,0x95,67,77},{7100,0x85,67,0}});
    check(r.match(0,0x90,49)==1 && r.match(6000,0x80,49)==1 &&
          r.match(6000,0x90,52)==1, "cycle wraps at the correct interior sample");
    check(r.match(5800,0x91,67)==1 && r.match(7100,0x81,67)==1 &&
          r.count(0x81)==1, "held live note and event offsets survive cycle wrap");
    check(r.p.tracks[1].steps[0].gate==22,"note recorded across a wrap keeps performed gate");
    check(r.engine.stepIndex(0)==0, "playhead represents wrapped location");
    Rig shortLoop; shortLoop.p.hostSync=1;
    shortLoop.clock.cycling=true; shortLoop.clock.cycleEnd=.25;
    shortLoop.p.tracks[0].enabled=1; shortLoop.p.tracks[0].steps[0]={1,61,88,90,0};
    shortLoop.block(19000);
    check(shortLoop.count(0x90,61)==4 && shortLoop.match(18000,0x90,61)==1,
          "multiple boundaries in one callback");
    shortLoop.clock.beat=1./24.; shortLoop.block(6000);
    check(shortLoop.match(24000,0x90,61)==1, "cycle continues across next host block");
}

static void recordQuantize() {
    for (int quantized=0; quantized<=1; ++quantized) {
        Rig r; r.p.selectedTrack=2; r.p.record=1; r.p.quantize=quantized;
        auto& t=r.p.tracks[2]; t.enabled=1; t.channel=13;
        r.block(6600,{{4700,0x93,63,87}});
        check(r.count(0x9c,63)==1, "live note only sounds once");
        check(t.steps[1].on && t.steps[1].note==63 && t.steps[1].velocity==87,"incoming note and velocity");
        check(t.steps[1].offset == (quantized ? 0 : -22), "quantized versus expressive placement");
        r.p.selectedTrack=4;
        r.block(1000,{{800,0x83,63,0}});
        check(t.steps[1].gate==45, "record duration at key release");
        check(r.match(7400,0x8c,63)==1, "key release follows original routing");
        r.advance(100000);
        check(r.match(16*6000+6000+(quantized?0:-1320),0x9c,63,87)==1, "recording plays next loop at saved offset");
    }
    Rig stopped; stopped.p.record=1; stopped.engine.command(Command::Stop);
    stopped.block(256,{{5,0x92,71,80},{156,0x92,71,0}});
    check(stopped.match(5,0x90,71,80)==1 && stopped.match(156,0x80,71)==1,"live audition when stopped");
    check(!stopped.p.tracks[0].steps[0].on, "stopped audition does not record");
}
static void mixerAndRouting() {
    Rig r;
    for (int i=0;i<2;++i) {
        auto& t=r.p.tracks[i]; t.enabled=1; t.channel=4; t.velocity=64;
        t.steps[0]={1,60,100,static_cast<uint8_t>(50+50*i),0};
    }
    r.block(4000);
    check(r.match(0,0x93,60,50)==2, "track velocity scales and shared note retriggers");
    check(r.match(3000,0x83,60)==0,"overlapping owners protect held shared note");
    r.p.tracks[1].channel=6; r.block(33);
    check(r.match(4000,0x83,60)==1,"channel change releases old voice");
    check(r.match(4000,0xb5,7,100)==1 && r.match(4000,0xb5,10,64)==1,"mix controls move to new channel");
    r.p.tracks[1].pan=12; r.p.tracks[1].volume=111; r.block(16); r.block(17);
    check(r.match(4033,0xb5,10,12)==1 && r.match(4033,0xb5,7,111)==1 && r.count(0xb5,10)==2,"CC editing without repeated events");
    Rig b; b.p.tracks[0].enabled=1; b.p.tracks[0].steps[0]={1,61,109,100,0};
    b.block(10); b.block(256,{{3,0x97,51,89},{4,0xb7,64,127}},true);
    check(b.match(10,0x80,61)==1 && b.match(13,0x97,51,89)==1,"bypass entry and unchanged MIDI thru");
    b.block(20);
    check(b.match(266,0x87,51)==1 && b.match(266,0xb7,64,0)==1,"bypass exit flushes held external and pedal");
    Rig pedal; pedal.p.tracks[0].channel=5;
    pedal.block(256,{{0,0xb1,64,127}}); pedal.p.selectedTrack=2;
    pedal.block(16,{{4,0xb1,64,0}});
    check(pedal.match(260,0xb4,64,0)==1,"pedal release returns to original destination");
    Rig reset; reset.p.tracks[0].enabled=1; reset.p.tracks[0].steps[1]={1,60,80,60,0};
    reset.block(200,{{0,0x92,60,100},{100,0xb2,123,0}});
    reset.advance(10000);
    check(reset.match(6000,0x90,60)==1 && reset.match(9600,0x80,60)==1,
          "incoming all-notes-off clears ownership before the next sequenced note");
    reset.engine.recoverOutput(); reset.block(4);
    check(reset.match(10200,0xbf,123,0)==1 && reset.engine.playing(),
          "output error recovery releases unknown keys without disarming sequencer");
    Rig mute; mute.p.tracks[4].enabled=1; mute.p.tracks[4].steps[0]={1,36,100,95,0};
    mute.advance(32); mute.p.tracks[4].enabled=0; mute.block(32);
    check(mute.match(32,0x84,36)==1, "mute immediately releases voice");
}
int main() {
    patternChecks(); independentTracks(); fractionalTiming();
    hostAndTransport(); cycleWrap(); recordQuantize(); mixerAndRouting();
    std::cout << "PASS: " << checks << " sequencer assertions\n";
}
