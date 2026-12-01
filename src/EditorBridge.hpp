// Shared ABI of the native editor and the Audio Unit instance.
#pragma once
#include "Engine.hpp"
#include <cstdint>

namespace werk {
constexpr uint32_t kEditorSnapshot = 0x57533830u;
constexpr uint32_t kEditorEdit = 0x57533831u;

struct EditorSnapshot {
    Pattern pattern;
    int32_t heads[8];              // zero-based, -1 when idle
    int32_t playing;
    int32_t paused;
    int32_t armed;
    double effectiveTempo;         // BPM, 0 when a host clock has not been received
};

enum class EditField : uint32_t {
    HostSync, Quantize, Record, SelectedTrack, Tempo,
    Length, Enabled, Channel, TrackVelocity, Volume, Pan,
    StepOn, StepNote, StepVelocity, Gate, Offset,
    Start, Stop, Pause, Panic
};

struct EditorEdit {
    EditField field;
    int32_t track;
    int32_t step;
    double value;
};
}
