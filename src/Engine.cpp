#include "Engine.hpp"

#include <algorithm>
#include <cmath>

namespace werk {
namespace {
int slotOf(int64_t tick, int length) {
    const int slot = static_cast<int>(tick % length);
    return slot < 0 ? slot + length : slot;
}
void setStep(Track& t, int index, int note, int velocity, int gate) {
    t.steps[index] = Step{1, static_cast<uint8_t>(note), static_cast<uint8_t>(velocity),
                         static_cast<uint8_t>(gate), 0};
}
} // namespace

Pattern emptyPattern() {
    Pattern p{};
    p.version = kPatternVersion;
    p.hostSync = p.quantize = 1;
    p.tempo = 112.;
    constexpr int defaultNotes[] = {40, 52, 71, 64, 36, 38, 42, 76};
    for (int j = 0; j < kTracks; ++j) {
        Track& t = p.tracks[j];
        t.length = 16;
        t.enabled = 1;
        t.channel = static_cast<uint8_t>(j + 1);
        t.velocity = 127;
        t.volume = 100;
        t.pan = 64;
        for (auto& s : t.steps)
            s = Step{0, static_cast<uint8_t>(defaultNotes[j]), 96, 72, 0};
    }
    return p;
}

Pattern demoPattern() {
    auto p = emptyPattern();
    constexpr int lengths[] = {16, 32, 48, 64, 16, 32, 16, 48};
    constexpr int volumes[] = {103, 82, 78, 89, 105, 88, 75, 74};
    constexpr int pans[] = {64, 46, 84, 67, 64, 68, 79, 39};
    for (int j = 0; j < kTracks; ++j) {
        auto& t = p.tracks[j];
        t.length = lengths[j]; t.volume = volumes[j]; t.pan = pans[j];
    }
    // Relay Study. An E pedal, a three-bar glass figure and a four-bar reply.
    auto& bass = p.tracks[0];
    setStep(bass, 0,40,116,91); setStep(bass, 3,40,78,44);
    setStep(bass, 6,35,101,75); setStep(bass, 8,40,110,89);
    setStep(bass,11,43,90,59);  setStep(bass,14,38,99,62);

    auto& pulse = p.tracks[1];
    constexpr int pulseSlots[] = {2,5,7,10,13,15,18,21,23,26,28,31};
    constexpr int pulseNotes[] = {52,59,55,52,59,62,52,59,55,57,55,59};
    for (int i = 0; i < 12; ++i)
        setStep(pulse, pulseSlots[i], pulseNotes[i], 87 - (i % 3)*9, 43 + (i % 2)*13);

    auto& glass = p.tracks[2];
    setStep(glass, 4,71,88,72);  setStep(glass,11,67,67,74);
    setStep(glass,22,76,91,77);  setStep(glass,30,74,68,62);
    setStep(glass,37,71,82,72);  setStep(glass,46,67,71,64);

    auto& lead = p.tracks[3];
    setStep(lead, 8,64,84,99); setStep(lead,19,67,89,98);
    setStep(lead,24,69,78,91); setStep(lead,35,71,92,98);
    setStep(lead,48,67,81,99); setStep(lead,54,64,76,96);
    setStep(lead,62,62,68,71);

    auto& kick = p.tracks[4];
    for (int i : {0,4,8,12}) setStep(kick,i,36,(i == 0 ? 118 : 106),40);
    auto& snare = p.tracks[5];
    for (int i : {4,12,20,28}) setStep(snare,i,38,(i == 12 ? 108 : 98),36);
    setStep(snare,27,38,42,26); setStep(snare,31,38,55,33);
    auto& hats = p.tracks[6];
    for (int i = 0; i < 16; i += 2) setStep(hats,i,(i == 14 ? 46 : 42),i%4 ? 93 : 61,46);
    setStep(hats,7,42,43,31);
    auto& wood = p.tracks[7];
    constexpr int clicks[] = {3,10,15,22,29,35,42,46};
    for (int i = 0; i < 8; ++i) setStep(wood,clicks[i],76+i%2,75-i%3*10,34);
    return p;
}

bool valid(const Pattern& p) {
    if (p.version != kPatternVersion || p.selectedTrack >= kTracks ||
        p.hostSync > 1 || p.quantize > 1 || p.record > 1 ||
        !std::isfinite(p.tempo) || p.tempo < 20. || p.tempo > 300.) return false;
    for (const auto& t : p.tracks) {
        if (t.length < 16 || t.length > 64 || t.length % 16 || t.enabled > 1 ||
            !t.channel || t.channel > 16 || !t.velocity || t.velocity > 127 ||
            t.volume > 127 || t.pan > 127) return false;
        for (const auto& s : t.steps) {
            if (s.on > 1 || s.note > 127 || !s.velocity || s.velocity > 127 ||
                !s.gate || s.gate > 100 || s.offset < -49 || s.offset > 50) return false;
        }
    }
    return true;
}

void Engine::command(Command cmd) {
    switch (cmd) {
        case Command::Start:
            if (mode_ == Mode::Paused) alignResume_ = true;
            mode_ = Mode::Armed;
            break;
        case Command::Pause:
            if (mode_ == Mode::Armed) {
                mode_ = Mode::Paused;
                needsFlush_ = true;
                running_ = false;
            }
            break;
        case Command::Panic:
            needsPanic_ = true;
            [[fallthrough]];
        case Command::Stop:
            mode_ = Mode::Stopped;
            needsFlush_ = true;
            running_ = false;
            alignResume_ = false;
            tick_ = hostOffset_ = 0.;
            break;
    }
}
void Engine::reset() {
    needsFlush_ = true;
    running_ = havePriorHost_ = alignResume_ = false;
    tick_ = hostOffset_ = 0.;
}
void Engine::recoverOutput() {
    needsFlush_ = needsPanic_ = true;
}
int Engine::stepIndex(int track) const {
    return running_ && track >= 0 && track < kTracks ? playhead_[track] : -1;
}

void Engine::noteOn(uint8_t ch, uint8_t key, uint8_t vel, uint32_t f, Sink sink) {
    // Retrigger shared keys explicitly. Each owner releases its own reference.
    if (ownership_[ch][key]) sink.send(f, 0x80 | ch, key, 0);
    ++ownership_[ch][key];
    sink.send(f, 0x90 | ch, key, vel);
}
void Engine::noteOff(uint8_t ch, uint8_t key, uint32_t f, Sink sink) {
    auto& owners = ownership_[ch][key];
    if (owners && --owners == 0) sink.send(f, 0x80 | ch, key, 0);
}
void Engine::releaseVoice(int t, uint32_t f, Sink sink) {
    Voice& v = voices_[t];
    if (v.active) noteOff(v.channel, v.note, f, sink);
    v.active = false;
}
void Engine::flush(Sink sink, bool panic) {
    uint16_t pedals = 0;
    for (auto& mask : pedalOutputs_) { pedals |= mask; mask = 0; }
    for (int ch = 0; ch < 16; ++ch) {
        if ((pedals & (1u << ch)) || panic)
            sink.send(0, 0xB0 | ch, 64, 0);
        for (int n = 0; n < 128; ++n) {
            if (ownership_[ch][n]) sink.send(0, 0x80 | ch, n, 0);
            ownership_[ch][n] = 0;
            held_[ch][n] = {};
        }
        if (panic) {
            sink.send(0, 0xB0 | ch, 123, 0);
            sink.send(0, 0xB0 | ch, 120, 0);
        }
    }
    for (auto& v : voices_) v.active = false;
    for (auto& cache : mixers_) cache = {};
    for (auto& row : skip_) std::fill_n(row, kSteps, false);
}
void Engine::mix(const Pattern& p, Sink sink) {
    for (int i = 0; i < kTracks; ++i) {
        const auto& t = p.tracks[i];
        const auto ch = static_cast<uint8_t>(t.channel - 1);
        auto& cache = mixers_[i];
        if (!t.enabled) { releaseVoice(i, 0, sink); cache = {}; continue; }
        if (voices_[i].active && voices_[i].channel != ch) releaseVoice(i, 0, sink);
        if (cache.channel != t.channel || cache.volume != t.volume)
            sink.send(0, 0xB0 | ch, 7, t.volume);
        if (cache.channel != t.channel || cache.pan != t.pan)
            sink.send(0, 0xB0 | ch, 10, t.pan);
        cache = MixerCache{t.channel, t.volume, t.pan};
    }
}

void Engine::inputEvent(Pattern& p, Midi m, double nowTick, double durationTick, Sink sink, bool bypass) {
    const uint8_t type = m.status & 0xf0;
    if (m.status < 0x80 || m.status >= 0xf0) return;
    m.d1 &= 127; m.d2 &= 127;
    const uint8_t src = m.status & 15;
    const uint8_t dst = bypass ? src : p.tracks[p.selectedTrack].channel - 1;
    auto& held = held_[src][m.d1];
    const bool on = type == 0x90 && m.d2;
    const bool off = type == 0x80 || (type == 0x90 && !m.d2);
    if (bypass) {
        if (on) ownership_[src][m.d1] = 1;
        if (off) ownership_[src][m.d1] = 0;
        if (type == 0xb0 && m.d1 == 64)
            pedalOutputs_[src] = m.d2 >= 64 ? static_cast<uint16_t>(1u << src) : 0;
        sink.send(m.frame, m.status, m.d1, m.d2);
        return;
    }
    if (on) {
        if (held.destination) noteOff(held.destination - 1, m.d1, m.frame, sink);
        held = {}; held.destination = dst + 1;
        noteOn(dst, m.d1, m.d2, m.frame, sink);
        if (p.record && running_) {
            // Halfway belongs to the earlier cell. Offset represents (-.50, +.50].
            const int64_t tick = static_cast<int64_t>(std::ceil(nowTick - .5));
            const int lane = p.selectedTrack;
            const int slot = slotOf(tick, p.tracks[lane].length);
            auto& step = p.tracks[lane].steps[slot];
            step.note = m.d1; step.velocity = m.d2; step.on = 1;
            step.offset = p.quantize ? 0 : static_cast<int8_t>(
                std::clamp(std::lround((nowTick - tick)*100.), -49L, 50L));
            held.track = lane; held.step = slot; held.tick = durationTick;
            held.stamp = recorded_[lane][slot] = ++stamp_;
            skip_[lane][slot] = true; skipTick_[lane][slot] = tick;
        }
        return;
    }
    if (off) {
        if (held.destination) {
            noteOff(held.destination - 1, m.d1, m.frame, sink);
            if (p.record && running_ && held.track >= 0 &&
                recorded_[held.track][held.step] == held.stamp) {
                auto& step = p.tracks[held.track].steps[held.step];
                if (step.on && step.note == m.d1)
                    step.gate = static_cast<uint8_t>(std::clamp(
                        std::lround((durationTick - held.tick)*100.), 1L, 100L));
            }
            held = {};
        }
        return;
    }
    if (type == 0xb0 && (m.d1 == 120 || m.d1 == 123)) {
        // In channel mode the receiver releases the entire destination. Forget
        // its owners too, or an old reference can mask a future key release.
        for (int n = 0; n < 128; ++n) {
            auto& key = held_[src][n];
            if (key.destination && key.destination != dst + 1) {
                noteOff(key.destination - 1, n, m.frame, sink);
                key = {};
            }
        }
        std::fill_n(ownership_[dst], 128, uint16_t{0});
        for (auto& source : held_)
            for (auto& key : source) if (key.destination == dst+1) key = {};
        for (auto& voice : voices_) if (voice.channel == dst) voice.active = false;
    }
    if (type == 0xb0 && m.d1 == 64) {
        auto& mask = pedalOutputs_[src];
        if (m.d2 < 64) {
            mask |= 1u << dst;
            for (int ch = 0; ch < 16; ++ch)
                if (mask & (1u << ch)) sink.send(m.frame, 0xb0 | ch, 64, m.d2);
            mask = 0;
            return;
        }
        mask |= 1u << dst;
    }
    sink.send(m.frame, type | dst, m.d1, m.d2);
}

// A host can cross its cycle end between the first and last sample of one slice.
// Split only at that boundary, retaining the caller's original MIDI sample offsets.
void Engine::renderBuffer(Pattern& p, Clock clock, uint32_t frames, const Midi* input,
                          size_t count, Sink sink, bool bypass) {
    const double beatPerFrame = clock.tempo / (60. * clock.sampleRate);
    const double span = clock.cycleEnd - clock.cycleStart;
    const bool splitCycle = p.hostSync && clock.hostPlaying && clock.beatValid &&
        clock.cycling && std::isfinite(clock.beat) && std::isfinite(clock.cycleStart) &&
        std::isfinite(clock.cycleEnd) && std::abs(clock.beat) < 1.e12 &&
        std::abs(clock.cycleStart) < 1.e12 && std::abs(clock.cycleEnd) < 1.e12 &&
        std::isfinite(beatPerFrame) &&
        beatPerFrame > 0. && span >= beatPerFrame;
    if (!splitCycle) {
        renderBlock(p, clock, frames, input, count, sink, bypass, 0);
        return;
    }
    uint32_t offset = 0;
    size_t read = 0;
    while (offset < frames) {
        if (clock.beat >= clock.cycleEnd)
            clock.beat = clock.cycleStart + std::fmod(clock.beat - clock.cycleStart, span);
        const double until = (clock.cycleEnd - clock.beat) / beatPerFrame;
        const uint32_t remaining = frames - offset;
        const auto n = static_cast<uint32_t>(std::floor(std::min(until, double(remaining)) + .5));
        if (n) {
            size_t last = read;
            while (last < count && input[last].frame < offset + n) ++last;
            struct Shift { Sink outer; uint32_t offset; } shift{sink, offset};
            Sink shifted{&shift, [](void* context, Midi m) {
                auto& s = *static_cast<Shift*>(context);
                m.frame += s.offset; s.outer.emit(s.outer.context, m);
            }};
            renderBlock(p, clock, n, input ? input + read : nullptr,
                        last - read, shifted, bypass, offset);
            read = last;
            offset += n;
        }
        if (offset < frames) clock.beat += n * beatPerFrame - span;
    }
}

void Engine::renderBlock(Pattern& p, Clock clock, uint32_t frames, const Midi* input,
                         size_t count, Sink sink, bool bypass, uint32_t inputOrigin) {
    if (!frames) return;
    const bool host = p.hostSync != 0;
    const bool hasBeat = host && clock.beatValid && std::isfinite(clock.beat) &&
                         std::abs(clock.beat) < 1.e12;
    const bool run = !bypass && armed() && (!host || clock.hostPlaying);
    const double hostTick = hasBeat ? clock.beat * 4. : 0.;
    const double rate = std::isfinite(clock.sampleRate) && clock.sampleRate >= 1000. &&
                        clock.sampleRate <= 1.e6 ?
                        clock.sampleRate : 44100.;
    const double tempo = host ? (std::isfinite(clock.tempo) && clock.tempo >= 1. &&
                                 clock.tempo <= 2000. ? clock.tempo : 120.) : p.tempo;
    const double speed = tempo / (15. * rate); // sixteenths per sample
    const bool seek = hasBeat && havePriorHost_ && running_ && run &&
                      std::abs(hostTick - expectedHostTick_) > std::max(2.*speed, 1.e-7);
    const bool clockChanged = wasHost_ != host;
    if (needsFlush_ || (running_ && !run) || clockChanged || bypass != wasBypassed_)
        flush(sink, needsPanic_);
    else if (seek) {
        // Relocate only the sequenced voices. A musician may hold a key across the loop.
        for (int i = 0; i < kTracks; ++i) {
            releaseVoice(i, 0, sink);
            std::fill_n(skip_[i], kSteps, false);
        }
    }
    needsFlush_ = needsPanic_ = false;
    if (clockChanged || seek || (host && !clock.hostPlaying && !paused()))
        hostOffset_ = 0.;
    if (run && hasBeat) {
        if (alignResume_) hostOffset_ = std::round(tick_ - hostTick);
        tick_ = hostTick + hostOffset_;
    }
    if (run) alignResume_ = false;
    if (run && !running_) for (auto& cache : mixers_) cache = {};
    running_ = run; wasBypassed_ = bypass; wasHost_ = host;
    expectedHostTick_ = hostTick + frames*speed;
    havePriorHost_ = hasBeat;
    if (!bypass) mix(p, sink);

    const double begin = tick_;
    const auto firstTick = static_cast<int64_t>(std::floor(begin)) - 1;
    int64_t next[kTracks];
    std::fill_n(next, kTracks, firstTick);
    size_t in = 0;
    const auto frameOf = [=](double tick) -> int64_t {
        return static_cast<int64_t>(std::floor((tick - begin) / speed + .500000001));
    };
    uint32_t cursor = 0;
    while (cursor < frames) {
        uint32_t at = frames;
        if (in < count && input[in].frame - inputOrigin < frames)
            at = std::max(cursor, input[in].frame - inputOrigin);
        uint32_t ons[kTracks], offs[kTracks];
        std::fill_n(ons, kTracks, frames);
        std::fill_n(offs, kTracks, frames);
        if (run) {
            for (int i = 0; i < kTracks; ++i) {
                const auto& t = p.tracks[i];
                if (!t.enabled) continue;
                if (voices_[i].active) {
                    auto f = std::max<int64_t>(cursor, frameOf(voices_[i].endTick));
                    if (f < frames) { offs[i] = static_cast<uint32_t>(f); at = std::min(at, offs[i]); }
                }
                // Adjacent offsets preserve order; a step can cross one nominal cell boundary.
                while (next[i] <= begin + frames*speed + 1.) {
                    const auto& s = t.steps[slotOf(next[i], t.length)];
                    const auto f = frameOf(next[i] + s.offset * .01);
                    if (f >= cursor && f < frames && s.on) {
                        ons[i] = static_cast<uint32_t>(f); at = std::min(at, ons[i]); break;
                    }
                    if (f >= frames) break;
                    ++next[i];
                }
            }
        }
        if (at >= frames) break;
        for (int i = 0; i < kTracks; ++i) if (offs[i] == at) releaseVoice(i, at, sink);
        while (in < count && input[in].frame - inputOrigin <= at) {
            Midi m = input[in++]; m.frame = at;
            inputEvent(p, m, begin + at*speed, performanceTick_ + at*speed, sink, bypass);
        }
        for (int i = 0; i < kTracks; ++i) {
            if (ons[i] != at) continue;
            const auto& t = p.tracks[i];
            const int64_t tick = next[i]++;
            const int slot = slotOf(tick, t.length);
            const auto& s = t.steps[slot];
            if (skip_[i][slot]) {
                bool wasPlayedLive = skipTick_[i][slot] == tick;
                if (skipTick_[i][slot] <= tick) skip_[i][slot] = false;
                if (wasPlayedLive) continue;
            }
            releaseVoice(i, at, sink);
            const auto ch = static_cast<uint8_t>(t.channel - 1);
            const auto vel = static_cast<uint8_t>(std::max(1, (s.velocity*t.velocity + 63)/127));
            noteOn(ch, s.note, vel, at, sink);
            voices_[i] = Voice{ch, s.note, true, tick + (s.offset + s.gate)*.01};
        }
        cursor = at;
    }
    if (run) {
        tick_ = begin + frames*speed;
        performanceTick_ += frames*speed;
        const auto last = static_cast<int64_t>(std::floor(begin + (frames - 1)*speed));
        for (int i = 0; i < kTracks; ++i)
            playhead_[i] = slotOf(last, p.tracks[i].length);
    }
}
} // namespace werk
