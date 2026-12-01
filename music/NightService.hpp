// Night Service • original three-bar melody over a one-bar bass, at 112 BPM.
#pragma once
#include "Host.hpp"
#include <initializer_list>

namespace night_service {
struct Hit {
    int step, pitch, velocity, gate;
    int offset = 0;
};

inline void install(audition::Host &host) {
    using Field = werk::EditField;
    host.set(kAudioUnitProperty_PresentPreset,AUPreset{1,CFSTR("Blank")});
    constexpr int length[] = {16,32,48,64,16,32,16,48};
    constexpr int level[] = {102,80,110,75,105,90,79,73};
    constexpr int pan[] = {64,42,79,52,64,68,89,32};
    for (int i=0; i<8; ++i) {
        host.edit(Field::Length,length[i],i);
        host.edit(Field::Volume,level[i],i);
        host.edit(Field::Pan,pan[i],i);
    }
    auto notes = [&](int channel, std::initializer_list<Hit> hits) {
        for (const auto &n : hits) {
            int row=channel-1, cell=n.step-1;
            host.edit(Field::StepNote,n.pitch,row,cell);
            host.edit(Field::StepVelocity,n.velocity,row,cell);
            host.edit(Field::Gate,n.gate,row,cell);
            if (n.offset) host.edit(Field::Offset,n.offset,row,cell);
            host.edit(Field::StepOn,1,row,cell);
        }
    };
    // Bass. A low F-sharp answers itself at the octave. The space after beat four
    // leaves room to hear an extra bass drum on step 15.
    notes(1,{{1,42,118,92},{4,49,86,36},{6,42,106,59},{8,45,90,48},
             {10,54,106,86},{13,40,94,63},{16,49,74,37}});
    // Pulse. Short two-note jabs lean into the next beat by a few milliseconds.
    notes(2,{{3,61,96,37,-2},{7,57,77,32},{11,59,89,39},{14,61,71,32},
             {19,61,93,40,-2},{23,57,79,35},{27,56,85,43},{30,54,75,50}});
    // Glass. Two related calls in bars one and two, then a descending third answer.
    notes(3,{{3,73,114,95},{7,69,100,70},{11,71,109,86},{14,78,88,58},
             {19,73,110,91},{23,69,97,65},{27,76,110,94},{30,73,84,52},
             {35,71,109,87},{38,69,95,70},{41,66,119,98},{46,73,88,60}});
    // Signal. A lower four-bar part moves underneath the three-bar glass phrase.
    notes(4,{{5,54,88,98},{17,57,83,99},{25,61,77,92},
             {37,59,91,99},{49,57,84,99},{57,56,73,90},{63,54,79,79}});
    notes(5,{{1,36,121,54},{5,36,102,48},{9,36,112,50},{13,36,107,52}});
    // Provide intentional velocity for the optional kick without turning it on.
    host.edit(Field::StepVelocity,112,4,14);
    host.edit(Field::Gate,46,4,14);
    notes(6,{{5,38,103,42,2},{13,38,114,48,2},{20,38,46,24,4},
             {21,38,101,42,2},{29,38,111,46,2},{32,38,58,24,5}});
    notes(7,{{1,42,51,45},{3,42,104,45,4},{6,42,46,31,3},{7,42,89,40,4},
             {9,42,56,40},{11,46,97,58,4},{14,42,50,26,4},{15,42,80,36,4}});
    notes(8,{{8,77,83,36,2},{12,76,60,31,3},{18,76,74,33},
             {24,77,82,35,2},{28,76,57,30},{34,76,71,34},
             {40,77,80,37,2},{47,76,68,36,4}});
    host.set(kAudioUnitProperty_PresentPreset,AUPreset{-1,CFSTR("Night Service")});
}
}
