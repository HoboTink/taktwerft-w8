// Exercise eight channel-selected instrument destinations using actual Apple DLS synthesizer AUs.
// This is a controlled host test of the MIDI signal path, independent of Logic's Track Inspector.
#import "../host/Host.hpp"
#include <cmath>
#include <memory>
#include <iostream>
using namespace audition;

struct Receiver {
    AudioUnit synth = nullptr;
    unsigned notes = 0;
    double energy = 0;
    ~Receiver() { if(synth) { AudioUnitUninitialize(synth); AudioComponentInstanceDispose(synth); } }
    void open(AudioComponent component, int channel) {
        check(AudioComponentInstanceNew(component,&synth),"Opening Apple DLS receiver");
        AudioStreamBasicDescription f{48000,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked |
            kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
        check(AudioUnitSetProperty(synth,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Output,0,&f,sizeof(f)), "Setting instrument sample rate");
        check(AudioUnitInitialize(synth),"Preparing instrument");
        constexpr int programs[] = {38,81,10,85,116,118,112,115};
        check(MusicDeviceMIDIEvent(synth,0xc0 + channel,programs[channel],0,0),"Choosing receiver sound");
    }
    void accept(Event e) {
        check(MusicDeviceMIDIEvent(synth,e.status,e.a,e.b,e.frame),"Feeding receiving instrument");
        if ((e.status>>4)==9 && e.b) ++notes;
    }
    void render(double sample, UInt32 n) {
        float l[512]{},r[512]{};
        struct { UInt32 count; AudioBuffer items[2]; } io{2,{{1,n*4,l},{1,n*4,r}}};
        AudioTimeStamp ts{}; ts.mSampleTime=sample; ts.mFlags=kAudioTimeStampSampleTimeValid;
        AudioUnitRenderActionFlags flags=0;
        check(AudioUnitRender(synth,&flags,&ts,0,n,reinterpret_cast<AudioBufferList*>(&io)),"Rendering receiving instrument");
        for(unsigned i=0;i<n;++i) energy += double(l[i])*l[i] + double(r[i])*r[i];
    }
};
int main(int argc,char **argv) { @autoreleasepool {
    try {
        if(argc!=2) throw std::runtime_error("Usage: routing_tests /absolute/Plugin.component");
        auto host=std::make_unique<Host>(); host->load([NSString stringWithUTF8String:argv[1]]);
        AudioComponentDescription d{kAudioUnitType_MusicDevice,kAudioUnitSubType_DLSSynth,kAudioUnitManufacturer_Apple,0,0};
        auto component=AudioComponentFindNext(nullptr,&d);
        if(!component) throw std::runtime_error("Apple DLSMusicDevice is unavailable");
        std::array<Receiver,8> instruments;
        for(int i=0;i<8;++i) instruments[i].open(component,i);
        host->toggle(true);
        const int end=int(std::lround(48.*60.*48000./112.));
        for(int at=0; at<end;) {
            unsigned n=std::min(512,end-at);
            check(host->render(n),"Reading W8 stream");
            if (host->malformed) throw std::runtime_error("Unexpected W8 packet");
            // Equivalent of selecting a distinct input channel on each receiver. Preserve the channel.
            for (size_t i=0;i<host->count;++i) {
                Event e=host->events[i]; int ch=e.status&15;
                if (ch >= 8) throw std::runtime_error("Unexpected destination");
                instruments[ch].accept(e);
            }
            for(auto &r:instruments) r.render(at,n);
            at+=n;
        }
        const unsigned expected[]={72,72,24,21,48,36,108,32};
        for(int i=0;i<8;++i) {
            const auto &r=instruments[i];
            if(r.notes!=expected[i] || !std::isfinite(r.energy) || r.energy<.001)
                throw std::runtime_error(std::string("No identifiable audio from receiver ")+std::to_string(i+1));
            std::cout << "  Receiver " << i+1 << "  note starts " << r.notes << "  stereo RMS " << std::sqrt(r.energy/(2.*end)) << "\n";
        }
        std::cout<<"PASS eight separately instantiated Apple DLSMusicDevice instruments each received only its assigned channel and rendered non-silent stereo audio.\n";
    } catch(const std::exception &e) { std::cerr << e.what()<<"\n"; return 1; }
} return 0; }
