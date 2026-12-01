// Drive the shipped AU's native faders and encoders in a private, silent test host.
#import "../host/Host.hpp"
#include "ControlDetents.hpp"
#include "DetentFeedback.hpp"
#include <iostream>
#include <memory>

static void require(bool ok, const char *message) {
    if (!ok) throw std::runtime_error(message);
}
static NSView *findView(NSView *root, NSString *identifier) {
    if ([root.identifier isEqual:identifier]) return root;
    for (NSView *child in root.subviews) {
        if (auto *v=findView(child,identifier)) return v;
    }
    return nil;
}
static NSEvent *mouse(NSWindow *w, NSEventType type, NSPoint point, NSEventModifierFlags flags) {
    return [NSEvent mouseEventWithType:type location:point modifierFlags:flags timestamp:0
        windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1.];
}
static void drag(NSView *control, CGFloat dx, CGFloat dy, NSEventModifierFlags flags=0) {
    CGFloat startX=NSMidX(control.bounds);
    if ([control.identifier hasSuffix:@" fader"]) {
        double min=[control.accessibilityMinValue doubleValue], max=[control.accessibilityMaxValue doubleValue];
        double fraction=([control.accessibilityValue doubleValue]-min)/(max-min);
        startX=10.+fraction*(NSWidth(control.bounds)-20.);
    }
    NSPoint start=[control convertPoint:NSMakePoint(startX,NSMidY(control.bounds)) toView:nil];
    NSPoint end=NSMakePoint(start.x+dx,start.y+dy);
    [control mouseDown:mouse(control.window,NSEventTypeLeftMouseDown,start,flags)];
    [control mouseDragged:mouse(control.window,NSEventTypeLeftMouseDragged,end,flags)];
    [control mouseUp:mouse(control.window,NSEventTypeLeftMouseUp,end,flags)];
}
static void checkDetents() {
    using F=werk::EditField;
    w8::DetentDrag drag;
    w8::DetentScale pan{F::Pan,0,127};
    drag.begin(60);
    auto hit=drag.move(pan,3,false);
    require(hit.value==64 && hit.crossed && hit.anchor,"Pan attracts to the center mark");
    for (double d : {1.9,-3.,5.}) {
        auto wobble=drag.move(pan,d,false);
        require(wobble.value==64 && !wobble.crossed,"Hysteresis holds the center without duplicate cues");
    }
    require(drag.move(pan,1.,false).value>64,"Moving farther releases the fader");
    require(drag.move(pan,-3.,false).anchor,"Returning to center cues again");
    drag.begin(44);
    hit=drag.move(pan,3.,false);
    require(hit.value==48 && hit.crossed && !hit.anchor,"Regular graduation produces a regular detent");
    drag.begin(31);
    hit=drag.move(pan,67.,false);
    require(hit.crossed && hit.anchor,"A coalesced event crossing center retains its anchor cue");
    w8::DetentScale timing{F::Offset,-49,50};
    drag.begin(-4); hit=drag.move(timing,3.,false);
    require(hit.value==0 && hit.anchor,"Timing has a genuine zero detent");
    for (auto scale : {pan,w8::DetentScale{F::StepVelocity,1,127},timing,w8::DetentScale{F::Gate,1,100}}) {
        drag.begin(scale.low);
        for (int n=scale.low+1;n<=scale.high;++n)
            require(drag.move(scale,1.,true).value==n,"Fine drag reaches values adjacent to every mark");
    }
    w8::DetentScale pitch{F::StepNote,0,127};
    drag.begin(59);
    require(!drag.move(pitch,.56,false).crossed,"Noise smaller than the threshold leaves pitch alone");
    hit=drag.move(pitch,.16,false);
    require(hit.value==60 && hit.crossed && hit.anchor,"Crossing an octave clicks at C");
    require(!drag.move(pitch,-.28,false).crossed,"A small reversal does not retrigger C");
    w8::DetentScale channel{F::Channel,1,16};
    drag.begin(1);
    for (int i=2;i<=16;++i) {
        auto inc=drag.move(channel,1.,false);
        require(inc.value==i && inc.crossed && inc.anchor==(i==16),"Each MIDI channel has one detent");
    }
}
int main(int argc, char **argv) { @autoreleasepool {
    try {
        require(argc==2,"Supply the component path.");
        checkDetents();
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        auto host=std::make_unique<audition::Host>();
        host->load([NSString stringWithUTF8String:argv[1]]);
        audition::check(host->render(512),"First AU render");
        NSView *v=host->view();
        NSWindow *w=[[NSWindow alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskBorderless
            backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed=NO; w.contentView=v; [w display];
        NSView *pan=findView(v,@"Track pan, MIDI CC 10 fader");
        NSView *volume=findView(v,@"Track volume, MIDI CC 7 fader");
        NSView *note=findView(v,@"Step note name or MIDI number dial");
        require(volume && pan && note && [pan.accessibilityRole isEqual:NSAccessibilitySliderRole],
                "Pan, volume and note expose their physical controls");
        __block int regular=0,anchors=0,clicks=0;
        auto observer=^(bool anchor,bool sound){ if(anchor) ++anchors; else ++regular; if(sound) ++clicks; };
        w8::setDetentTestSink(v,observer);
        auto value=[&] { return int(host->snapshot().pattern.tracks[0].pan); };
        [pan setAccessibilityValue:@60]; drag(pan,0,100);
        require(value()==60 && anchors+regular==0,"Vertical fader movement, readback and accessibility writes are silent");
        drag(pan,3.,0); require(value()==64 && anchors==1 && clicks==0,"Drag to center emits one silent-by-default anchor request");
        drag(pan,18.,0); int changed=value();
        require(changed>64 && changed<127,"Horizontal drag increases pan");
        drag(pan,-18,0,NSEventModifierFlagShift);
        require(value()<changed && value()>64,"Shift-drag gives finer pan adjustment");
        drag(pan,1000,0); require(value()==127,"Fader stops at the high end");
        drag(pan,-1000,0); require(value()==0,"Fader stops at the low end");
        [pan accessibilityPerformIncrement]; require(value()==1,"Accessible fader increments");
        NSEvent *right=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:w.windowNumber context:nil characters:@"\uf703" charactersIgnoringModifiers:@"\uf703"
            isARepeat:NO keyCode:124];
        [pan keyDown:right]; require(value()==2,"Right arrow increments the fader");
        auto *decrease=(NSButton *)findView(v,@"Decrease Track pan, MIDI CC 10");
        [decrease performClick:nil]; require(value()==1,"Physical trim key decrements");
        w8::setDetentSound(v,true);
        w8::setDetentTestSink(v,observer); regular=anchors=clicks=0;
        [volume setAccessibilityValue:@44]; drag(volume,3.,0);
        require(host->snapshot().pattern.tracks[0].volume==48 && regular==1 && !anchors && clicks==1,
                "Volume graduation requests a regular detent with opted-in sound");
        w8::setDetentTestSink(v,observer); regular=anchors=clicks=0;
        [note setAccessibilityValue:@59]; drag(note,50.,0.);
        require(host->snapshot().pattern.tracks[0].steps[0].note==59,"Horizontal motion leaves a rotary pitch value unchanged");
        drag(note,0,4.); require(host->snapshot().pattern.tracks[0].steps[0].note==60 && anchors==1 && clicks==1,
                "Turning a note dial through C drives the pitch and anchor-feedback path");
        [note setAccessibilityValue:@73]; [note accessibilityPerformIncrement];
        int cues=anchors+regular;
        auto *page=(NSButton *)findView(v,@"Show steps 49–64"); [page performClick:nil];
        require(!note.isAccessibilityEnabled,"Step dial disabled beyond track length");
        int dormant=host->snapshot().pattern.tracks[0].steps[48].note;
        drag(note,0,75);
        require(host->snapshot().pattern.tracks[0].steps[48].note==dormant && anchors+regular==cues,
                "Disabled dial protects dormant steps and emits no detents");
        w8::setDetentTestSink(v,nil);
        w.contentView=nil; [w close];
        std::cout<<"PASS  Fader and rotary detents, hysteresis, fine motion, endpoints, pitch octaves, feedback requests, keyboard/accessibility input and dormant steps.\n";
    } catch(const std::exception &e) { std::cerr<<e.what()<<"\n"; return 1; }
} return 0; }
