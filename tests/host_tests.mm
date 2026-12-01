// Opens the packaged AU through AudioToolbox. Does not link the sequencer engine.
#import "../host/Host.hpp"
#include "../host/Voices.hpp"
#include <algorithm>
#include <fstream>
#include <iostream>
#include <memory>
#include <vector>
using namespace audition;
using E = werk::EditField;
static void expect(bool ok, const char *what) {
    if (!ok) throw std::runtime_error(std::string("Check failed: ") + what);
}
static void block(Host &h, unsigned n = 512) {
    check(h.render(n), "Rendering sequencer");
    expect(!h.malformed, "valid output stream, timestamps and messages");
    for (size_t i = 1; i < h.count; ++i) expect(h.events[i-1].frame <= h.events[i].frame, "chronological MIDI events");
}
static void preset(Host &h, int number) {
    AUPreset p{number, CFSTR("")}; h.set(kAudioUnitProperty_PresentPreset,p);
}
static bool contains(Host &h, int s, int a, int b = -1, int f = -1) {
    return std::any_of(h.events.begin(), h.events.begin()+h.count, [=](const Event &e){
        return e.status == s && e.a == a && (b < 0 || e.b == b) && (f < 0 || e.frame == UInt32(f));
    });
}
static void put16(std::ostream& out, uint16_t n) { out.put(n & 255); out.put(n >> 8); }
static void put32(std::ostream& out, uint32_t n) { put16(out,n & 0xffff); put16(out,n >> 16); }
static void demo(NSString *path, const std::string &dir) {
    auto ptr = std::make_unique<Host>(); auto &h = *ptr; h.load(path);
    const auto p = h.snapshot().pattern;
    expect(p.hostSync && p.tempo == 112, "factory host sync and original pattern");
    NSArray *outputs = CFBridgingRelease(h.get<CFArrayRef>(kAudioUnitProperty_MIDIOutputCallbackInfo));
    expect(outputs.count == 1, "one named stream containing eight channels");
    CFArrayRef ps = h.get<CFArrayRef>(kAudioUnitProperty_FactoryPresets);
    expect(CFArrayGetCount(ps) == 2, "two factory presets"); CFRelease(ps);
    h.toggle(true);
    std::ofstream log(dir+"/midi.tsv"), wave(dir+"/Relay Study.wav",std::ios::binary);
    if (!log || !wave) throw std::runtime_error("Cannot write the capture directory");
    const int frames = int(std::llround(48. * 60. * h.sampleRate / h.bpm)), tail = 24000, total = frames+tail;
    wave.write("RIFF",4); put32(wave,total*4+36); wave.write("WAVEfmt ",8); put32(wave,16);
    put16(wave,1); put16(wave,2); put32(wave,48000); put32(wave,48000*4); put16(wave,4); put16(wave,16);
    wave.write("data",4); put32(wave,total*4);
    std::array<std::vector<std::pair<int,int>>,8> actual;
    std::array<std::array<bool,128>,16> active{};
    bool mixer[8][2]{};
    Voices voices(48000); float left[2048],right[2048];
    constexpr int packets[] = {64,257,1024,511,96,2048};
    int noteCount=0, midiCount=0;
    double energy=0, stereo=0;
    for (int at=0, batch=0; at<total; ++batch) {
        if (at == frames) h.toggle(false);
        int n=std::min(packets[batch%6], (at<frames ? frames : total)-at);
        block(h,n);
        for (size_t i=0; i<h.count; ++i) {
            auto e=h.events[i]; const int ch = e.status & 15, kind = e.status >> 4;
            expect(ch < 8, "demo channels 1–8");
            log << at+e.frame << '\t' << int(e.status) << '\t' << int(e.a) << '\t' << int(e.b) << '\n';
            ++midiCount;
            if (kind==9 && e.b) {
                expect(!active[ch][e.a], "no overlapping unsilenced demo note");
                active[ch][e.a]=true; actual[ch].push_back({at+int(e.frame),e.a}); ++noteCount;
            } else if (kind==8 || (kind==9 && !e.b)) {
                expect(active[ch][e.a], "note-off has matching note-on"); active[ch][e.a]=false;
            } else if (kind==11 && e.a==7 && e.b == p.tracks[ch].volume) mixer[ch][0]=true;
            else if (kind==11 && e.a==10 && e.b == p.tracks[ch].pan) mixer[ch][1]=true;
        }
        perform(voices,h,left,right,n);
        for(int i=0;i<n;++i) {
            put16(wave,uint16_t(int16_t(std::lround(left[i]*32767))));
            put16(wave,uint16_t(int16_t(std::lround(right[i]*32767))));
            energy += left[i]*left[i]+right[i]*right[i]; stereo += std::abs(left[i]-right[i]);
        }
        at+=n;
    }
    for (int ch=0;ch<8;++ch) {
        size_t index=0;
        for (int tick=0;tick<192;++tick) {
            const auto &s=p.tracks[ch].steps[tick%p.tracks[ch].length];
            if (!s.on) continue;
            expect(index < actual[ch].size(), "no missing step");
            auto e=actual[ch][index++];
            const auto ideal=std::llround((tick+s.offset*.01)*15.*48000./112.);
            expect(std::abs(e.first-ideal)<=1 && e.second==s.note, "step pitch and timestamp across independent wraps");
        }
        expect(index==actual[ch].size() && index>0, "each receiver has its exact, distinct event sequence");
        expect(mixer[ch][0] && mixer[ch][1], "channel receives its CC7 and CC10");
        std::cout << "  Channel " << ch+1 << "  length " << int(p.tracks[ch].length) << "  notes " << index << "\n";
    }
    for (auto &keys : active) expect(std::none_of(keys.begin(),keys.end(),[](bool on){return on;}),"no hanging notes after stop");
    expect(energy/total > .001 && stereo/total > .0005, "audible stereo rendition");
    std::cout << "PASS 12-bar factory cycle: " << noteCount << " notes, " << midiCount << " MIDI messages; eight filtered voices.\n";
}
static void integration(NSString *path) {
    auto ptr=std::make_unique<Host>(); auto &h=*ptr; h.load(path);
    preset(h,1); block(h);
    h.edit(E::SelectedTrack,2); h.edit(E::Channel,12,2); h.edit(E::Length,48,2);
    h.edit(E::Volume,79,2); h.edit(E::Pan,32,2); h.edit(E::Quantize,0); h.edit(E::Record,1);
    h.bpm=120; h.seek(0); h.toggle(true);
    check(MusicDeviceMIDIEvent(h.unit,0x93,67,110,1500),"Scheduling keyboard note");
    check(MusicDeviceMIDIEvent(h.unit,0x83,67,0,3300),"Scheduling keyboard release");
    block(h,4096);
    expect(contains(h,0x9b,67,110,1500) && contains(h,0x8b,67,0,3300),"external MIDI input, routing, press and release sample offsets");
    expect(contains(h,0xbb,7,79) && contains(h,0xbb,10,32), "live mixer messages");
    auto snap=h.snapshot();
    auto step=snap.pattern.tracks[2].steps[0];
    expect(step.on && step.note==67 && step.velocity==110 && step.offset==25 && step.gate==30,"unquantized MIDI capture and gate");
    h.edit(E::Quantize,1);
    check(MusicDeviceMIDIEvent(h.unit,0x91,71,91,1100),"Scheduling quantized key"); block(h,2048);
    check(MusicDeviceMIDIEvent(h.unit,0x81,71,0,600),"Releasing quantized key"); block(h);
    // Release offset 600 spans the 512-frame slice and lands at frame 88 in the next one.
    block(h);
    expect(contains(h,0x8b,71,0,88),"future MIDI offset across render slices");
    snap=h.snapshot(); step=snap.pattern.tracks[2].steps[1];
    expect(step.on && step.note==71 && step.velocity==91 && step.offset==0 && step.gate>1,"quantized captured pitch, velocity and note-off");
    h.edit(E::Record,0); h.edit(E::StepNote,74,2,47); h.edit(E::StepOn,1,2,47);
    h.edit(E::Length,16,2); h.edit(E::Length,48,2);
    auto saved=h.get<CFPropertyListRef>(kAudioUnitProperty_ClassInfoFromDocument);
    // The interchange goes through an actual property-list serialization before a new instance reads it.
    CFDataRef encoded=CFPropertyListCreateData(nullptr,saved,kCFPropertyListBinaryFormat_v1_0,0,nullptr);
    expect(encoded!=nullptr,"serializable Logic project state"); CFRelease(saved);
    CFPropertyListRef restored=CFPropertyListCreateWithData(nullptr,encoded,kCFPropertyListImmutable,nullptr,nullptr); CFRelease(encoded);
    auto fresh=std::make_unique<Host>(); fresh->load(path,44100); fresh->set(kAudioUnitProperty_ClassInfoFromDocument,restored);
    CFRelease(restored); block(*fresh);
    auto rp=fresh->snapshot().pattern;
    expect(rp.tracks[2].steps[47].on && rp.tracks[2].steps[47].note==74 && rp.tracks[2].steps[0].offset==25 &&
        rp.tracks[2].channel==12 && rp.tracks[2].volume==79 && rp.tracks[2].pan==32 && rp.tracks[2].length==48 &&
        rp.selectedTrack==2 && !rp.record, "new AU instance recalls project and hidden-page edits");
    fresh->set(kAudioUnitProperty_BypassEffect,UInt32(1));
    check(MusicDeviceMIDIEvent(fresh->unit,0x94,89,75,19),"Bypass keyboard"); block(*fresh);
    expect(contains(*fresh,0x94,89,75,19),"bypass preserves source channel");
    fresh->set(kAudioUnitProperty_BypassEffect,UInt32(0)); block(*fresh);
    expect(contains(*fresh,0x84,89),"bypass exit releases held note");
    h.edit(E::Panic); block(h);
    for(int ch=0;ch<16;++ch) expect(contains(h,0xb0|ch,120,0) && contains(h,0xb0|ch,123,0),"panic on all sixteen MIDI channels");
    expect(!h.snapshot().playing,"panic halts playback");
    h.toggle(false); h.edit(E::HostSync,0); h.edit(E::Tempo,137); h.edit(E::Start); block(h);
    expect(h.snapshot().playing && h.snapshot().effectiveTempo==137,"local tempo without moving host");
    h.edit(E::Pause); block(h); expect(!h.snapshot().playing && h.snapshot().paused,"pause");
    h.edit(E::Start); block(h); expect(h.snapshot().playing,"resume");
    h.edit(E::Stop); block(h); expect(!h.snapshot().playing && !h.snapshot().armed,"stop");
    std::cout << "PASS external keyboard input, quantize on/off, CC7/10, note lengths, transport, bypass, panic and serialized recall into a new instance.\n";
}
int main(int argc,char **argv) { @autoreleasepool {
    try {
        if(argc!=3) throw std::runtime_error("Usage: host_tests /absolute/Plugin.component capture-directory");
        auto path=[NSString stringWithUTF8String:argv[1]];
        demo(path,argv[2]); integration(path);
    } catch(const std::exception &e) { std::cerr << e.what() << "\n"; return 1; }
} return 0; }
