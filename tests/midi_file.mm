// Inspect the finished Standard MIDI File using Apple's native sequencer importer.
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>
#include <array>
#include <cmath>
#include <iostream>
#include <stdexcept>
#include <string>

static void check(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}
static void ok(OSStatus status, const char* operation) {
    if (status) throw std::runtime_error(std::string(operation)+" returned "+std::to_string(status));
}
struct TrackFacts {
    std::string name;
    int notes = 0, channel = -1;
    bool volume = false, pan = false;
    double length = 0., lastRelease = 0., bpm = 0.;
};
static TrackFacts inspect(MusicTrack track) {
    TrackFacts f;
    UInt32 bytes = sizeof(f.length);
    ok(MusicTrackGetProperty(track,kSequenceTrackProperty_TrackLength,&f.length,&bytes),"read track length");
    MusicEventIterator it = nullptr;
    ok(NewMusicEventIterator(track,&it),"open event iterator");
    for (;;) {
        Boolean current = false;
        ok(MusicEventIteratorHasCurrentEvent(it,&current),"inspect iterator");
        if (!current) break;
        MusicTimeStamp beat;
        MusicEventType type;
        const void* data;
        UInt32 size;
        ok(MusicEventIteratorGetEventInfo(it,&beat,&type,&data,&size),"read event");
        if (type == kMusicEventType_MIDINoteMessage) {
            auto& note = *static_cast<const MIDINoteMessage*>(data);
            check(note.velocity > 0 && note.duration > 0 && beat >= 0,"invalid musical note");
            if (f.channel < 0) f.channel = note.channel;
            check(f.channel == note.channel,"mixed receiver channels on a single lane");
            ++f.notes;
            f.lastRelease = std::max(f.lastRelease,beat+note.duration);
        } else if (type == kMusicEventType_Meta) {
            auto& e = *static_cast<const MIDIMetaEvent*>(data);
            if (e.metaEventType == 3) f.name.assign(reinterpret_cast<const char*>(e.data),e.dataLength);
        } else if (type == kMusicEventType_MIDIChannelMessage) {
            auto& m = *static_cast<const MIDIChannelMessage*>(data);
            if ((m.status & 0xf0) == 0xb0) {
                const int ch = m.status & 15;
                if (f.channel < 0) f.channel = ch;
                check(f.channel == ch,"CC routing differs from note routing");
                f.volume |= m.data1 == 7;
                f.pan |= m.data1 == 10;
            }
        } else if (type == kMusicEventType_ExtendedTempo) {
            const auto bpm = static_cast<const ExtendedTempoEvent*>(data)->bpm;
            check(std::abs(bpm - 112.) < .001,"unexpected tempo event");
            if (beat == 0) f.bpm = bpm;
        }
        ok(MusicEventIteratorNextEvent(it),"advance iterator");
    }
    ok(DisposeMusicEventIterator(it),"close iterator");
    return f;
}
int main(int argc, const char* argv[]) {
    @autoreleasepool {
        try {
            check(argc==2 || (argc==3 && std::string(argv[2])=="--night-service"),
                  "usage: midi_file <path to MIDI file> [--night-service]");
            MusicSequence sequence = nullptr;
            ok(NewMusicSequence(&sequence),"new sequence");
            auto file = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
            ok(MusicSequenceFileLoad(sequence,(__bridge CFURLRef)file,kMusicSequenceFile_MIDIType,
                                     kMusicSequenceLoadSMF_PreserveTracks),"import Standard MIDI File");
            MusicTrack tempo = nullptr;
            ok(MusicSequenceGetTempoTrack(sequence,&tempo),"tempo track");
            const double bpm = inspect(tempo).bpm;
            check(std::abs(bpm-112.) < .001,"tempo missing at beat zero");
            std::array<const char*,8> names{"Bass","Pulse","Glass","Signal","Kick","Snare","Hats","Wood"};
            std::array<int,8> expected = argc==3 ? std::array<int,8>{84,48,48,21,48,36,96,32} :
                                                   std::array<int,8>{72,72,24,21,48,36,108,32};
            UInt32 tracks=0;
            ok(MusicSequenceGetTrackCount(sequence,&tracks),"track count");
            int receivers=0, total=0;
            double maxBeat=0.;
            for (UInt32 i=0;i<tracks;++i) {
                MusicTrack track = nullptr;
                ok(MusicSequenceGetIndTrack(sequence,i,&track),"open track");
                auto f = inspect(track);
                if (!f.notes) continue;
                check(receivers<8 && f.channel==receivers && f.name==names[receivers],"wrong receiver order, label or channel");
                check(f.volume && f.pan,"missing channel mix messages");
                check(expected[receivers]==f.notes,"unexpected number of decoded notes");
                check(f.lastRelease <= 48.001,"note held beyond end of pattern");
                std::cout << f.name << " channel " << f.channel+1 << ", " << f.notes
                          << " notes, " << f.length << " beats\n";
                maxBeat=std::max(maxBeat,f.length);
                ++receivers; total+=f.notes;
            }
            check(receivers==8 && total==413,"incomplete imported sequence");
            check(std::abs(maxBeat - 48.) <= .001,"unexpected sequence length");
            Float64 seconds=0.;
            ok(MusicSequenceGetSecondsForBeats(sequence,maxBeat,&seconds),"duration at imported tempo");
            check(std::abs(seconds-48.*60./112.) < .001,"unexpected sequence duration");
            ok(DisposeMusicSequence(sequence),"dispose sequence");
            std::cout << "PASS: " << total << " notes, " << receivers << " receivers, "
                      << bpm << " BPM, " << maxBeat << " quarter notes, " << seconds << " seconds\n";
        } catch (const std::exception& e) {
            std::cerr << e.what() << '\n'; return 1;
        }
    }
}
