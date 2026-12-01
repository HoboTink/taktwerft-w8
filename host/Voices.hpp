// Original eight-voice audition synthesizer. The sequencer itself produces MIDI only.
#pragma once
#include <array>
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace audition {
class Voices {
    static constexpr int tableSize = 2048;
    struct Voice {
        bool active = false, released = false;
        int channel = 0, note = 0;
        double phase = 0, modPhase = 0, increment = 0, modIncrement = 0;
        double age = 0, tone = 1, amp = 0, toneDecay = 1, decay = 1, release = 1;
        double lastNoise = 0, filtered = 0;
        uint64_t born = 0;
    };
    std::array<Voice,48> notes{};
    std::array<double,16> volumes{}, left{}, right{};
    std::array<double,tableSize + 1> sines{};
    uint32_t noise = 0x826acfe9;
    uint64_t serial = 0;
    double rate;
    double sine(double cycles) const {
        cycles -= std::floor(cycles);
        double index = cycles * tableSize;
        int i = int(index);
        return sines[i] + (sines[i+1] - sines[i]) * (index - i);
    }
    void pan(int ch, int value) {
        double angle = value * 1.5707963267949 / 127.;
        left[ch] = std::cos(angle); right[ch] = std::sin(angle);
    }
    double decayFor(double seconds) const { return std::exp(-1.0 / (seconds * rate)); }
    void begin(int ch, int note, int velocity) {
        Voice *v = &notes[0];
        for (auto &item : notes) {
            if (!item.active) { v = &item; break; }
            if (item.born < v->born) v = &item;
        }
        *v = {};
        v->active = true; v->born = ++serial; v->channel = ch; v->note = note;
        const int sound = ch % 8;
        static constexpr double level[]   = {.35,.19,.19,.19,.52,.24,.16,.18};
        static constexpr double lengths[] = {.48,.15,.55,.82,.13,.085,.048,.055};
        static constexpr double tails[]   = {.048,.07,.25,.13,.13,.085,.048,.055};
        double freq = 440 * std::exp2((note - 69.)/12.);
        v->increment = freq / rate;
        if (sound == 4) v->increment = 48. / rate;
        if (sound == 5) v->increment = 178. / rate;
        if (sound == 7) v->increment = (note % 2 ? 713. : 532.) / rate;
        v->modIncrement = v->increment * (sound == 2 ? 2.73 : sound == 7 ? 1.52 : 1.005);
        v->amp = level[sound] * std::pow(velocity / 127., .8);
        v->decay = decayFor(sound == 6 && note == 46 ? .14 : lengths[sound]);
        v->release = decayFor(tails[sound]);
        v->toneDecay = decayFor(sound == 4 ? .022 : sound == 5 ? .045 : .1);
    }
public:
    explicit Voices(double sampleRate) : rate(sampleRate) {
        for (int k = 0; k <= tableSize; ++k) sines[k] = std::sin(k * 6.283185307179586 / tableSize);
        volumes.fill(.8);
        for (int ch = 0; ch < 16; ++ch) pan(ch, 64);
    }
    void accept(uint8_t status, uint8_t note, uint8_t velocity) {
        const int ch = status & 15, op = status >> 4;
        if (op == 9 && velocity) { begin(ch, note, velocity); return; }
        if (op == 8 || (op == 9 && !velocity)) {
            for (auto &v : notes) if (v.active && v.channel == ch && v.note == note) v.released = true;
        } else if (op == 11) {
            if (note == 7) volumes[ch] = velocity / 127.;
            if (note == 10) pan(ch, velocity);
            if (note == 120 || note == 123) for (auto &v : notes) if (v.channel == ch) {
                v.released = true;
                if (note == 120) v.active = false;
            }
        }
    }
    void span(float *l, float *r, size_t count) {
        for (size_t sample = 0; sample < count; ++sample) {
            double a = 0, b = 0;
            for (auto &v : notes) {
                if (!v.active) continue;
                int mode = v.channel % 8;
                double p = v.phase, m = v.modPhase, sig = 0;
                noise ^= noise << 13; noise ^= noise >> 17; noise ^= noise << 5;
                double n = (noise / 2147483648.) - 1;
                switch (mode) {
                    case 0: sig = .80*sine(p) + .26*sine(2*p) + v.tone*.25*sine(3*p); break;
                    case 1: sig = .68*sine(p)+.32*sine(2*p)+.19*sine(3*p)+v.tone*.16*sine(5*p); break;
                    case 2: sig = sine(p + .18*v.tone*sine(m))*.82 + .18*sine(2*p); break;
                    case 3: sig = .42*sine(p)+.39*sine(m)+.18*sine(2*p)+.14*sine(3*m); break;
                    case 4: sig = sine(p) + .19*v.tone*v.tone*n; break;
                    case 5: v.filtered += .25*(n-v.filtered); sig = .66*(n-v.filtered) + .6*v.tone*sine(p); break;
                    case 6: sig = .60*(n - v.lastNoise) + .09*sine(p*19)*sine(m*14); break;
                    case 7: sig = sine(p+.27*v.tone*sine(m)); break;
                }
                v.lastNoise = n;
                // A short attack avoids zero-crossing clicks while leaving drum transients intact.
                double attack = std::min(1., v.age / (mode == 3 ? .012 : .0018));
                double s = sig * v.amp * attack * volumes[v.channel];
                a += s*left[v.channel]; b += s*right[v.channel];
                v.phase += v.increment*(mode == 4 ? 1+3.7*v.tone : 1);
                v.modPhase += v.modIncrement;
                v.phase -= std::floor(v.phase); v.modPhase -= std::floor(v.modPhase);
                v.amp *= v.released && mode < 4 ? v.release : v.decay;
                v.tone *= v.toneDecay; v.age += 1./rate;
                if (v.amp < .00004) v.active = false;
            }
            l[sample] = float(std::tanh(a*1.6)*.91); r[sample] = float(std::tanh(b*1.6)*.91);
        }
    }
};

template<class H> void perform(Voices &v, H &host, float *l, float *r, unsigned frames) {
    unsigned pos = 0;
    for (size_t i = 0; i < host.count; ++i) {
        const auto &e = host.events[i];
        unsigned next = std::clamp(e.frame, pos, frames);
        v.span(l + pos, r + pos, next - pos);
        v.accept(e.status, e.a, e.b);
        pos = next;
    }
    v.span(l + pos, r + pos, frames - pos);
}
}
