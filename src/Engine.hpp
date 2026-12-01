#pragma once

#include <cstddef>
#include <cstdint>
#include <type_traits>

namespace werk {

constexpr uint32_t kPatternVersion = 1;
constexpr int kTracks = 8, kSteps = 64;

// Fixed-width, value-initialized storage shared by the editor and audio unit.
struct Step {
    uint8_t on, note, velocity, gate; // gate is a percentage of one sixteenth
    int8_t offset;                    // signed hundredths of a sixteenth
};
struct Track {
    uint8_t length, enabled, channel, velocity, volume, pan;
    Step steps[kSteps];
};
struct Pattern {
    uint32_t version;
    uint8_t hostSync, quantize, record, selectedTrack;
    double tempo;
    Track tracks[kTracks];
};
static_assert(std::is_trivially_copyable<Pattern>::value, "Pattern must be copyable");

Pattern demoPattern();
Pattern emptyPattern();
bool valid(const Pattern&);

struct Clock {
    double sampleRate, beat, tempo;  // beat = quarter-note position at frame zero
    bool hostPlaying, beatValid;
    bool cycling = false;
    double cycleStart = 0., cycleEnd = 0.; // host cycle in quarter notes
};
struct Midi {
    uint32_t frame;                  // sample offset inside this render block
    uint8_t status, d1, d2;
};
enum class Command { Start, Stop, Pause, Panic };

class Engine {
public:
    // All calls are serialized on the render thread by the AU shell.
    void command(Command);
    void reset();
    void recoverOutput(); // downstream rejected a packet: release even untracked keys
    bool playing() const { return running_; }
    bool paused() const { return mode_ == Mode::Paused; }
    bool armed() const { return mode_ == Mode::Armed; }
    int stepIndex(int track) const;
    double beatPosition() const { return tick_ / 4.; }

    // Input is sorted by frame. emit() receives in-block MIDI, in sample order.
    template<class Emit>
    void render(Pattern& pattern, Clock clock, uint32_t frames, const Midi* input,
                size_t count, Emit emit, bool bypass = false) {
        Sink sink{&emit, [](void* context, Midi m) {
            (*static_cast<Emit*>(context))(m);
        }};
        renderBuffer(pattern, clock, frames, input, count, sink, bypass);
    }

private:
    struct Sink {
        void* context;
        void (*emit)(void*, Midi);
        void send(uint32_t f, uint8_t s, uint8_t a, uint8_t b) const {
            emit(context, Midi{f, s, a, b});
        }
    };
    enum class Mode { Armed, Paused, Stopped };
    struct Voice {
        uint8_t channel = 0, note = 0;
        bool active = false;
        double endTick = 0.;
    };
    struct Held {
        uint8_t destination = 0;     // 1..16, 0 if not held
        int8_t track = -1, step = -1;
        double tick = 0.;
        uint32_t stamp = 0;
    };
    struct MixerCache {
        uint8_t channel = 0, volume = 255, pan = 255;
    };

    Mode mode_ = Mode::Armed;
    bool running_ = false, wasHost_ = true, wasBypassed_ = false;
    bool havePriorHost_ = false, needsFlush_ = false, needsPanic_ = false;
    bool alignResume_ = false;
    double tick_ = 0., hostOffset_ = 0., expectedHostTick_ = 0., performanceTick_ = 0.;
    Voice voices_[kTracks]{};
    Held held_[16][128]{};
    uint16_t ownership_[16][128]{};
    uint16_t pedalOutputs_[16]{};
    MixerCache mixers_[kTracks]{};
    int playhead_[kTracks]{};
    uint32_t stamp_ = 0;
    uint32_t recorded_[kTracks][kSteps]{};
    int64_t skipTick_[kTracks][kSteps]{};
    bool skip_[kTracks][kSteps]{};

    void renderBuffer(Pattern&, Clock, uint32_t, const Midi*, size_t, Sink, bool);
    void renderBlock(Pattern&, Clock, uint32_t, const Midi*, size_t, Sink, bool, uint32_t inputOrigin);
    void noteOn(uint8_t channel, uint8_t note, uint8_t velocity, uint32_t frame, Sink);
    void noteOff(uint8_t channel, uint8_t note, uint32_t frame, Sink);
    void releaseVoice(int track, uint32_t frame, Sink);
    void flush(Sink, bool panic);
    void mix(const Pattern&, Sink);
    void inputEvent(Pattern&, Midi, double eventTick, double durationTick, Sink, bool bypass);
};
} // namespace werk
