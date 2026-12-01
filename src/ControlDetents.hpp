// Value-domain graduations shared by the artwork and direct-manipulation gesture.
#pragma once
#include "EditorBridge.hpp"
#include <algorithm>
#include <cmath>

namespace w8 {
struct DetentScale {
    werk::EditField field;
    int low, high;

    bool linear() const { return field==werk::EditField::Volume || field==werk::EditField::Pan; }
    bool semitones() const { return field==werk::EditField::StepNote; }
    bool onePerInteger() const { return semitones() || field==werk::EditField::Channel; }
    bool isMark(int value) const {
        if (value==low || value==high || onePerInteger()) return true;
        const int spacing=field==werk::EditField::Gate || field==werk::EditField::Offset ? 10 : 16;
        return value%spacing==0;
    }
    bool isAnchor(int value) const {
        return value==low || value==high || (field==werk::EditField::Pan && value==64) ||
            (field==werk::EditField::Offset && value==0) || (semitones() && value%12==0);
    }
    double fraction(int value) const { return double(value-low)/(high-low); }
};
struct DetentStep {
    int value;
    bool crossed, anchor;
};

class DetentDrag {
public:
    void begin(int value) { raw_=value; shown_=value; }
    DetentStep move(const DetentScale &scale, double delta, bool fine) {
        raw_=std::clamp(raw_+delta,double(scale.low),double(scale.high));
        int next=shown_;
        // Schmitt thresholds prevent flicker when motion reverses around a half unit.
        constexpr double hysteresis=.16;
        if (raw_>shown_+.5+hysteresis) next=int(std::floor(raw_+.5-hysteresis));
        if (raw_<shown_-.5-hysteresis) next=int(std::ceil(raw_-.5+hysteresis));
        if (!fine && !scale.onePerInteger()) {
            // Direct drag has a wider release threshold than capture. Fine drag
            // bypasses the magnets, so the values immediately beside a mark stay reachable.
            if (scale.isMark(shown_) && std::abs(raw_-shown_)<=release(scale,shown_))
                next=shown_;
            else {
                for (int mark=scale.low;mark<=scale.high;++mark) {
                    if (scale.isMark(mark) && std::abs(raw_-mark)<=capture(scale,mark)) {
                        next=mark;
                        break;
                    }
                }
            }
        }
        bool crossed=false, anchor=false;
        // Coalesced mouse events can pass several marks. Deliver one cue, with
        // priority for a centre or endpoint crossed anywhere during that event.
        int dir=next>=shown_?1:-1;
        for (int value=shown_;value!=next;) {
            value+=dir;
            if (scale.isMark(value)) { crossed=true; anchor|=scale.isAnchor(value); }
        }
        shown_=next;
        return {next,crossed,anchor};
    }
private:
    int shown_=0;
    double raw_=0;
    static double capture(const DetentScale &scale,int mark) { return scale.isAnchor(mark)?1.70:1.00; }
    static double release(const DetentScale &scale,int mark) { return scale.isAnchor(mark)?3.10:2.25; }
};
}
