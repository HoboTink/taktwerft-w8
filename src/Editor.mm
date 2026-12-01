#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioToolbox/AUCocoaUIView.h>
#include "EditorBridge.hpp"
#include "PanelLabel.hpp"
#include "DetentFeedback.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>

using namespace werk;

namespace {
static const NSSize panelSize = {1024, 726};
constexpr CGFloat firstPadX = 206, firstRowY = 246, rowPitch = 32;
static CGFloat padX(int i) { return firstPadX + i * 48 + (i / 4) * 6; }
static NSString *lane(int t) {
    static NSString *const names[] = {@"Bass", @"Pulse", @"Glass", @"Signal", @"Kick", @"Snare", @"Hats", @"Wood"};
    return names[std::clamp(t, 0, 7)];
}
static NSColor *ink(unsigned rgb, CGFloat alpha = 1) {
    return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.
                               green:((rgb >> 8) & 255) / 255.
                                blue:(rgb & 255) / 255. alpha:alpha];
}
static NSFont *font(CGFloat size, NSFontWeight weight = NSFontWeightRegular, bool mono = false) {
    return mono ? [NSFont monospacedSystemFontOfSize:size weight:weight] : [NSFont systemFontOfSize:size weight:weight];
}
static void box(NSRect r, NSColor *color, CGFloat radius = 0) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}
static void rim(NSRect r, unsigned color, CGFloat radius, CGFloat width = 1) {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, width / 2, width / 2)
                                                         xRadius:radius yRadius:radius];
    path.lineWidth = width;
    [ink(color) setStroke];
    [path stroke];
}
static void line(CGFloat x, CGFloat y, CGFloat w, CGFloat h, unsigned rgb) {
    box(NSMakeRect(x,y,w,h), ink(rgb));
}
static void label(NSString *s, NSRect rect, NSFont *f, unsigned rgb,
                  NSTextAlignment align = NSTextAlignmentLeft, CGFloat tracking = 0) {
    w8::drawPanelLabel(s,rect,f,ink(rgb),align,tracking);
}
static void caption(NSString *s, CGFloat x, CGFloat y, CGFloat width, unsigned color = 0x4f5048) {
    label(s, NSMakeRect(x,y,width,18), font(12,NSFontWeightSemibold), color, NSTextAlignmentLeft, .5);
}
static void indicator(NSPoint p, unsigned color) {
    box(NSMakeRect(p.x-4.7,p.y-4.7,9.4,9.4),ink(0x181d21),5);
    rim(NSMakeRect(p.x-4.7,p.y-4.7,9.4,9.4),0x737a7d,5,.7);
    box(NSMakeRect(p.x-3.0,p.y-3.0,6,6),ink(color),3);
    box(NSMakeRect(p.x-1.8,p.y-2.2,2.3,1.2),ink(0xffffff,.75),.6);
}
static NSString *noteLabel(int value) {
    static NSString *const pitches[] = {@"C",@"C♯",@"D",@"D♯",@"E",@"F",@"F♯",@"G",@"G♯",@"A",@"A♯",@"B"};
    return [NSString stringWithFormat:@"%@%d", pitches[value%12], value/12-2];
}
static bool parsePitch(NSString *text, int& value) {
    NSString *s = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] uppercaseString];
    NSScanner *integer = [NSScanner scannerWithString:s];
    NSInteger n;
    if ([integer scanInteger:&n] && integer.isAtEnd && n >= 0 && n < 128) { value = (int)n; return true; }
    if (s.length < 2) return false;
    NSString *letter = [s substringToIndex:1];
    NSRange where = [@"C D EF G A B" rangeOfString:letter];
    if (where.location == NSNotFound || [letter isEqual:@" "]) return false;
    NSString *rest = [s substringFromIndex:1];
    int alter = 0;
    if ([rest hasPrefix:@"♯"] || [rest hasPrefix:@"#"]) { alter = 1; rest = [rest substringFromIndex:1]; }
    else if ([rest hasPrefix:@"♭"] || [rest hasPrefix:@"B"]) { alter = -1; rest = [rest substringFromIndex:1]; }
    NSScanner *octave = [NSScanner scannerWithString:rest];
    if (![octave scanInteger:&n] || !octave.isAtEnd || n < -2 || n > 8) return false;
    int pitch = int((n+2)*12+where.location+alter);
    if (pitch < 0 || pitch > 127) return false;
    value = pitch;
    return true;
}
enum class Face { Key, Segment, Page, Pad, Rail, Lamp, Small };
}

@class TaktwerftEditor;
@interface TaktwerftKey : NSButton
@property(nonatomic) Face face;
@property(nonatomic) BOOL lit, selectedPad, cursor, paddedGroup, mutedLane, playable;
@property(nonatomic) int strength;
@property(nonatomic) NSInteger row, column;
@property(nonatomic, weak) TaktwerftEditor *editor;
@property(nonatomic, copy) void (^invoke)(TaktwerftKey *);
@end

@interface TaktwerftNumber : NSView <NSTextFieldDelegate>
@property(nonatomic, readonly) NSTextField *entry;
@property(nonatomic) double amount, low, high;
@property(nonatomic) BOOL note, decimal, available;
@property(nonatomic, copy) void (^change)(double);
- (instancetype)initWithFrame:(NSRect)frame name:(NSString *)name min:(double)low max:(double)high field:(EditField)field;
- (void)refresh:(double)v available:(BOOL)available;
@end

@interface TaktwerftEditor : NSView
- (instancetype)initWithUnit:(AudioUnit)unit;
- (BOOL)navigate:(NSEvent *)event key:(TaktwerftKey *)key;
@end

#include "KeyMaterials.hpp"

@implementation TaktwerftKey
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.bordered = NO;
        self.focusRingType = NSFocusRingTypeNone;
        self.buttonType = NSButtonTypeMomentaryPushIn;
        self.title = @"";
        self.target = self;
        self.action = @selector(pressed:);
        _playable = YES;
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder {
    return self.enabled && (_face != Face::Pad || _selectedPad);
}
- (BOOL)canBecomeKeyView { return [self acceptsFirstResponder]; }
- (BOOL)becomeFirstResponder { BOOL ok = [super becomeFirstResponder]; self.needsDisplay = YES; return ok; }
- (BOOL)resignFirstResponder { BOOL ok = [super resignFirstResponder]; self.needsDisplay = YES; return ok; }
- (void)pressed:(id)sender { if (_invoke && self.enabled) _invoke(self); }
- (void)keyDown:(NSEvent *)event {
    if (_face == Face::Pad && [_editor navigate:event key:self]) return;
    if ([event.charactersIgnoringModifiers isEqual:@" "] || [event.charactersIgnoringModifiers isEqual:@"\r"]) {
        [self performClick:self]; return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    using keyFinish::Material;
    const NSRect b=self.bounds;
    const CGFloat w=NSWidth(b), h=NSHeight(b);
    const BOOL focus=self.window.firstResponder==self && self.window.isKeyWindow;
    const BOOL down=self.highlighted;
    const CGFloat travel=down ? 1.6 : 0.;
    switch (_face) {
        case Face::Pad: {
            if (!_playable) {
                box(NSInsetRect(b,1,2),ink(0x0e1317),3);
                rim(NSInsetRect(b,1,2),0x2a3032,3,.65);
                box(NSMakeRect(w*.5-3,h*.5-.5,6,1),ink(0x53595a),.5);
                break;
            }
            Material finish;
            if (_lit) finish=_mutedLane ? Material::MutedAmberRubber : Material::AmberRubber;
            else finish=(_paddedGroup && !_mutedLane) ? Material::Rubber : Material::RubberAlt;
            keyFinish::cap(b,finish,down,_strength);
            if (_lit) {
                // A dark inset with a graduated amber lens also shows velocity by length.
                NSRect lens=NSMakeRect(8,h-10+travel,std::max(3.,(w-16.)*_strength/127.),2.6);
                box(NSOffsetRect(lens,0,.55),ink(0xffe3ac,_mutedLane ? .19 : .43),1.2);
                box(lens,ink(_mutedLane ? 0x4f4235 : 0x854a22),1.2);
                box(NSInsetRect(lens,.7,.65),ink(_mutedLane ? 0x9e8161 : 0xffce77),.55);
            }
            if (_selectedPad) rim(NSInsetRect(b,.8,.6),0xf1dcaf,4.2,1.15);
            if (_cursor) {
                NSRect marker=NSMakeRect(w*.5-7,.65,14,2.4);
                box(NSInsetRect(marker,-1.5,-.6),ink(0x55d8e9,.24),2);
                box(marker,ink(0xb1f7ff),1.1);
            }
            break;
        }
        case Face::Lamp: {
            NSRect rocker=NSInsetRect(b,.15,1.1);
            keyFinish::cap(rocker,_lit ? Material::SwitchOn : Material::SwitchOff,down);
            if (_lit) {
                box(NSMakeRect(w*.5-.85,h*.5-3.75+travel,1.7,6.5),ink(0x293a31),.65);
            } else {
                rim(NSMakeRect(w*.5-2.8,h*.5-3.2+travel,5.6,5.6),0xd4d7c7,2.8,1.0);
            }
            break;
        }
        case Face::Rail: {
            label([NSString stringWithFormat:@"%02ld",(long)_row+1],NSMakeRect(0,travel,25,h),
                  font(14,NSFontWeightMedium,true),_lit ? 0xffbd84 : 0xafb8b7);
            label(self.title,NSMakeRect(31,travel,w-31,h),font(15,NSFontWeightMedium),
                  _mutedLane ? 0x929a9b : 0xf2efe5);
            break;
        }
        case Face::Page:
        case Face::Segment: {
            keyFinish::cap(b,_lit ? Material::EngagedSelector : Material::Selector,down);
            NSRect titleRect=NSOffsetRect(b,0,-.65+travel);
            label(self.title,titleRect,font(_face==Face::Page ? 13 : 14,
                  NSFontWeightSemibold,_face==Face::Page),_lit ? 0x242726 : 0xf1eee4,NSTextAlignmentCenter);
            break;
        }
        case Face::Small: {
            if (down) box(NSInsetRect(b,1,1),ink(0x342f28,.18),2);
            label(self.title,NSOffsetRect(b,0,travel),font(16,NSFontWeightMedium),
                  self.enabled ? 0x2c302f : 0x888c88,NSTextAlignmentCenter);
            break;
        }
        case Face::Key: {
            keyFinish::cap(b,_lit ? Material::Honey : Material::Ivory,down);
            NSRect titleRect=NSOffsetRect(b,0,-.9+travel);
            // The narrow reflected edge makes the dark legends feel printed into the cap.
            label(self.title,NSOffsetRect(titleRect,0,.55),font(14,NSFontWeightSemibold),
                  _lit ? 0xe3ba81 : 0xe7e1cc,NSTextAlignmentCenter);
            label(self.title,titleRect,font(14,NSFontWeightSemibold),0x272b2d,NSTextAlignmentCenter);
            break;
        }
    }
    if (focus) rim(NSInsetRect(b,1.2,1.2),(_face==Face::Pad || _face==Face::Rail || _face==Face::Lamp)
                   ? 0xa6f2ff : 0x007688,3.6,1.7);
}
@end

#include "DialMaterials.hpp"

@implementation TaktwerftNumber {
    TaktwerftKey *_dec, *_inc;
    TaktwerftDial *_dial;
    NSRect _display;
}
- (instancetype)initWithFrame:(NSRect)frame name:(NSString *)name min:(double)low max:(double)high field:(EditField)field {
    if ((self = [super initWithFrame:frame])) {
        _low=low; _high=high; _available=YES;
        CGFloat w=frame.size.width, h=frame.size.height;
        const BOOL inspector=field!=EditField::Tempo;
        const BOOL fader=field==EditField::Volume || field==EditField::Pan;
        if (fader) _display=NSMakeRect(28,35,w-56,23);
        else _display=inspector ? NSMakeRect(61,8,w-62,25) : NSMakeRect(23,1,w-46,h-2);
        _entry = [[NSTextField alloc] initWithFrame:NSMakeRect(NSMinX(_display)+.5,
             NSMidY(_display)-10.,NSWidth(_display)-1.,21.)];
        if (inspector) {
            _dial=[[TaktwerftDial alloc] initWithFrame:fader?NSMakeRect(0,0,w,33):NSMakeRect(0,0,60,60)];
            _dial.field=field;
            _dial.identifier=[name stringByAppendingString:fader?@" fader":@" dial"];
            [_dial setAccessibilityLabel:_dial.identifier];
            NSString *gesture=fader?@"Slide left or right":@"Turn by dragging up or down";
            _dial.toolTip=[NSString stringWithFormat:@"%@. %@. Hold Shift for fine adjustment.",name,gesture];
            _dial.owner=self; [self addSubview:_dial];
        }
        _entry.identifier=name;
        _entry.alignment = NSTextAlignmentCenter;
        _entry.font = font(inspector?15:17,NSFontWeightMedium,true);
        _entry.bordered=NO; _entry.drawsBackground=NO;
        _entry.textColor=ink(0xf1d7ac); _entry.focusRingType=NSFocusRingTypeExterior;
        _entry.cell.scrollable=YES; _entry.usesSingleLineMode=YES;
        _entry.delegate=self;
        [_entry setAccessibilityLabel:name];
        [self addSubview:_entry];
        __weak TaktwerftNumber *weakSelf=self;
        for (int sign : {-1,1}) {
            CGFloat keyWidth=fader?26:(inspector?std::floor(NSWidth(_display)*.5):22);
            CGFloat keyX=sign<0?0:w-keyWidth;
            if (inspector && !fader) keyX=sign<0?NSMinX(_display):NSMaxX(_display)-keyWidth;
            NSRect keyFrame=NSMakeRect(keyX,inspector?35:1,keyWidth,inspector?22:h-2);
            TaktwerftKey *key = [[TaktwerftKey alloc] initWithFrame:keyFrame];
            key.face=Face::Small; key.title=sign<0?@"−":@"+";
            NSString *labelText = [NSString stringWithFormat:@"%@ %@", sign<0?@"Decrease":@"Increase", name];
            key.identifier=labelText; key.toolTip=labelText;
            [key setAccessibilityLabel:labelText];
            key.invoke=^(TaktwerftKey *k) {
                TaktwerftNumber *n=weakSelf;
                if (n && n.available && n.change) n.change(std::clamp(n.amount+sign,n.low,n.high));
            };
            [self addSubview:key];
            if (sign<0) _dec=key; else _inc=key;
        }
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    w8dial::glass(_display,_available);
    w8dial::trimKey(_dec.frame,_available);
    w8dial::trimKey(_inc.frame,_available);
}
- (void)refresh:(double)v available:(BOOL)available {
    BOOL changed=_amount!=v || _available!=available;
    _amount=v;
    _available=available;
    if (changed) {
        _dial.needsDisplay=YES;
        self.needsDisplay=YES;
    }
    _entry.editable=available;
    _entry.selectable=available; _dec.enabled=available; _inc.enabled=available;
    if (!_entry.currentEditor) {
        NSString *s;
        if (_note) s=noteLabel(std::clamp((int)std::lround(v),0,127));
        else if (_decimal && !available && v<=0) s=@"—";
        else if (_decimal && std::abs(v-std::round(v))>0.005) s=[NSString stringWithFormat:@"%.2f",v];
        else s=[NSString stringWithFormat:@"%.0f",v];
        if (![_entry.stringValue isEqual:s]) _entry.stringValue=s;
    }
}
- (void)controlTextDidEndEditing:(NSNotification *)notification {
    NSString *text=_entry.stringValue;
    double v=0; bool ok=false;
    if (_note) { int pitch=0; ok=parsePitch(text,pitch); v=pitch; }
    else {
        NSScanner *scanner=[NSScanner scannerWithString:[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
        ok=[scanner scanDouble:&v] && scanner.isAtEnd && std::isfinite(v);
    }
    if (ok && _available && _change) {
        v=std::clamp(_decimal?v:std::round(v),_low,_high);
        _change(v);
    } else NSBeep();
    [self refresh:_amount available:_available];
    // AppKit can keep the field editor attached until this delegate returns.
    __weak TaktwerftNumber *weakSelf=self;
    dispatch_async(dispatch_get_main_queue(), ^{
        TaktwerftNumber *n=weakSelf;
        if (n) [n refresh:n.amount available:n.available];
    });
}
@end

@implementation TaktwerftEditor {
    AudioUnit _unit;
    NSImage *_chassisImage;
    EditorSnapshot _state;
    NSTimer *_timer;
    BOOL _connected;
    int _page, _step;
    TaktwerftKey *_pads[8][16], *_lamps[8], *_tracks[8];
    TaktwerftKey *_pageKeys[4], *_lengthKeys[4], *_clock[2], *_start, *_pause, *_stop, *_rec, *_quant, *_clickSound;
    TaktwerftNumber *_tempo, *_channel, *_trackVel, *_volume, *_pan, *_note, *_velocity, *_gate, *_offset;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self setBoundsSize:panelSize];
}
- (TaktwerftKey *)key:(Face)face rect:(NSRect)rect name:(NSString *)name description:(NSString *)desc
              callback:(void (^)(TaktwerftKey *))callback {
    TaktwerftKey *key=[[TaktwerftKey alloc] initWithFrame:rect];
    key.identifier=desc; key.face=face; key.title=name; key.toolTip=desc; key.invoke=callback; key.editor=self;
    [key setAccessibilityLabel:desc];
    [self addSubview:key];
    return key;
}
- (void)write:(EditField)field value:(double)value track:(int)t step:(int)s {
    if (!_connected) return;
    EditorEdit edit{field,t,s,value};
    OSStatus err=AudioUnitSetProperty(_unit,kEditorEdit,kAudioUnitScope_Global,0,&edit,sizeof(edit));
    if (err != noErr) NSBeep();
    [self poll:YES];
}
- (void)write:(EditField)field value:(double)value {
    [self write:field value:value track:_state.pattern.selectedTrack step:_step];
}
- (void)choosePage:(int)p {
    _page=std::clamp(p,0,3);
    if (_step/16!=_page) _step=_page*16+_step%16;
    [self updateControls];
}
- (void)selectTrack:(int)t step:(int)s {
    _step=std::clamp(s,0,63); _page=_step/16;
    if (_state.pattern.selectedTrack!=t) [self write:EditField::SelectedTrack value:t track:t step:_step];
    else [self updateControls];
}
- (TaktwerftNumber *)value:(NSString *)name x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w
                       min:(double)lo max:(double)hi field:(EditField)field {
    TaktwerftNumber *n=[[TaktwerftNumber alloc] initWithFrame:NSMakeRect(x,y,w,field==EditField::Tempo ? 34 : 62) name:name min:lo max:hi field:field];
    __weak TaktwerftEditor *weakSelf=self;
    n.change=^(double v){ [weakSelf write:field value:v]; };
    [self addSubview:n];
    return n;
}
- (instancetype)initWithUnit:(AudioUnit)unit {
    if (!(self=[super initWithFrame:(NSRect){NSZeroPoint,panelSize}])) return nil;
    _unit=unit;
    w8::setDetentSound(self,false);
    NSURL *chassisURL=[[NSBundle bundleForClass:TaktwerftEditor.class] URLForResource:@"StudioSteel" withExtension:@"jpg"];
    if (chassisURL) _chassisImage=[[NSImage alloc] initWithContentsOfURL:chassisURL];
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    [self setAccessibilityLabel:@"Taktwerft W8 MIDI sequencer"];
    __weak TaktwerftEditor *weakSelf=self;

    auto transport = [&](CGFloat x, CGFloat w, NSString *title, NSString *desc, EditField field){
        return [self key:Face::Key rect:NSMakeRect(x,112,w,35) name:title description:desc
                callback:^(TaktwerftKey *k){ [k.editor write:field value:1]; }];
    };
    _start=transport(26,80,@"▶  Start",@"Start or arm the sequencer",EditField::Start);
    _pause=transport(110,80,@"Ⅱ  Pause",@"Pause at the current sequence position",EditField::Pause);
    _stop=transport(194,76,@"■  Stop",@"Stop and reset the sequence",EditField::Stop);
    transport(279,68,@"Panic",@"Silence all MIDI channels",EditField::Panic);

    for (int i=0;i<2;i++) {
        _clock[i]=[self key:Face::Segment rect:NSMakeRect(372+i*74,112,73,34)
                       name:i?@"Internal":@"Host" description:i?@"Use the internal tempo":@"Follow the host tempo and transport"
                   callback:^(TaktwerftKey *k){ [weakSelf write:EditField::HostSync value:i==0]; }];
    }
    _tempo=[self value:@"Tempo in beats per minute" x:539 y:112 w:128 min:20 max:300 field:EditField::Tempo];
    _tempo.decimal=YES;
    _rec=[self key:Face::Key rect:NSMakeRect(699,112,117,35) name:@"●  Record"
       description:@"Arm MIDI recording on the selected track"
          callback:^(TaktwerftKey *k){ TaktwerftEditor *v=weakSelf; if (v) [v write:EditField::Record value:!v->_state.pattern.record]; }];
    _quant=[self key:Face::Key rect:NSMakeRect(822,112,175,35) name:@"Quantize  1/16"
        description:@"Snap newly recorded notes to the nearest sixteenth"
           callback:^(TaktwerftKey *k){ TaktwerftEditor *v=weakSelf; if (v) [v write:EditField::Quantize value:!v->_state.pattern.quantize]; }];

    _clickSound=[self key:Face::Segment rect:NSMakeRect(849,692,145,25) name:@"Click sound off"
          description:@"Play a soft click at control detents" callback:^(TaktwerftKey *k){
        TaktwerftEditor *v=k.editor;
        w8::setDetentSound(v,!w8::detentSound(v));
        BOOL enabled=w8::detentSound(v);
        k.title=enabled ? @"Click sound on" : @"Click sound off";
        [v lit:enabled key:k];
    }];
    [_clickSound setAccessibilityValue:@"Off"];
    _clickSound.toolTip=@"Add a quiet mechanical click when a fader or dial crosses a mark. Trackpad feedback works with either setting.";
    for (int i=0;i<4;i++) {
        NSString *name=[NSString stringWithFormat:@"%d–%d",16*i+1,16*i+16];
        _pageKeys[i]=[self key:Face::Page rect:NSMakeRect(685+i*77,178,75,29) name:name
                   description:[NSString stringWithFormat:@"Show steps %@",name]
                      callback:^(TaktwerftKey *k){ [weakSelf choosePage:i]; }];
    }
    for (int t=0;t<8;t++) {
        CGFloat y=firstRowY+rowPitch*t;
        _lamps[t]=[self key:Face::Lamp rect:NSMakeRect(26,y+1,24,24) name:@""
                   description:[NSString stringWithFormat:@"Enable track %d, %@",t+1,lane(t)]
                      callback:^(TaktwerftKey *k){
            TaktwerftEditor *v=weakSelf;
            if (v) [v write:EditField::Enabled value:!v->_state.pattern.tracks[t].enabled track:t step:0];
        }];
        _tracks[t]=[self key:Face::Rail rect:NSMakeRect(57,y,109,27) name:lane(t)
                  description:[NSString stringWithFormat:@"Select track %d, %@",t+1,lane(t)]
                     callback:^(TaktwerftKey *k){
            TaktwerftEditor *v=weakSelf;
            if (v) [v selectTrack:t step:std::min(v->_step,int(v->_state.pattern.tracks[t].length)-1)];
        }];
        _tracks[t].row=t;
        for (int i=0;i<16;i++) {
            TaktwerftKey *pad=[self key:Face::Pad rect:NSMakeRect(padX(i),y,45,27) name:@""
                            description:@"Sequence step" callback:^(TaktwerftKey *k){
                TaktwerftEditor *v=weakSelf;
                if (!v) return;
                int s=v->_page*16+i;
                BOOL on=v->_state.pattern.tracks[t].steps[s].on;
                [v selectTrack:t step:s];
                if (!([NSApp currentEvent].modifierFlags & NSEventModifierFlagOption))
                    [v write:EditField::StepOn value:!on track:t step:s];
                [v.window makeFirstResponder:k];
            }];
            pad.identifier=[NSString stringWithFormat:@"pad-%d-%d",t+1,i+1];
            pad.row=t; pad.column=i; pad.paddedGroup=(i/4)%2==0;
            _pads[t][i]=pad;
        }
    }
    for (int i=0;i<4;i++) {
        NSString *name=[NSString stringWithFormat:@"%d",16*(i+1)];
        _lengthKeys[i]=[self key:Face::Segment rect:NSMakeRect(318+i*47,536,46,28) name:name
                     description:[NSString stringWithFormat:@"Set the selected track to %@ steps",name]
                        callback:^(TaktwerftKey *k){
            TaktwerftEditor *v=weakSelf;
            if (!v) return;
            int len=16*(i+1);
            if (v->_step>=len) { v->_step=len-1; v->_page=v->_step/16; }
            [v write:EditField::Length value:len];
        }];
    }
    _channel=[self value:@"MIDI channel" x:26 y:600 w:108 min:1 max:16 field:EditField::Channel];
    _trackVel=[self value:@"Track velocity scale" x:145 y:600 w:114 min:1 max:127 field:EditField::TrackVelocity];
    _volume=[self value:@"Track volume, MIDI CC 7" x:270 y:600 w:115 min:0 max:127 field:EditField::Volume];
    _pan=[self value:@"Track pan, MIDI CC 10" x:396 y:600 w:110 min:0 max:127 field:EditField::Pan];
    _note=[self value:@"Step note name or MIDI number" x:545 y:600 w:108 min:0 max:127 field:EditField::StepNote];
    _note.note=YES;
    _note.entry.toolTip=@"Enter a note such as C3 or its MIDI number (60).";
    _velocity=[self value:@"Step velocity" x:662 y:600 w:104 min:1 max:127 field:EditField::StepVelocity];
    _gate=[self value:@"Gate length as a percent of one step" x:775 y:600 w:103 min:1 max:100 field:EditField::Gate];
    _offset=[self value:@"Timing offset as a percent of one step" x:887 y:600 w:110 min:-49 max:50 field:EditField::Offset];
    [self poll:YES];
    return self;
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_timer invalidate]; _timer=nil;
    if (!self.window) return;
    __weak TaktwerftEditor *weakSelf=self;
    _timer=[NSTimer timerWithTimeInterval:1./20. repeats:YES block:^(NSTimer *t){
        TaktwerftEditor *v=weakSelf;
        if (!v) { [t invalidate]; return; }
        [v poll:NO];
    }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    [self poll:YES];
}
- (void)dealloc { [_timer invalidate]; }
- (void)poll:(BOOL)force {
    EditorSnapshot s{};
    UInt32 size=sizeof(s);
    BOOL ok=_unit && AudioUnitGetProperty(_unit,kEditorSnapshot,kAudioUnitScope_Global,0,&s,&size)==noErr
        && size==sizeof(s) && s.pattern.version==kPatternVersion && s.pattern.selectedTrack<8;
    if (ok && !force && _connected &&
        !memcmp(&_state.pattern,&s.pattern,sizeof(s.pattern)) &&
        _state.playing==s.playing && _state.paused==s.paused &&
        _state.armed==s.armed && std::abs(_state.effectiveTempo-s.effectiveTempo)<0.005) {
        // Ordinary playback changes only the cursor on each track.
        for (int t=0;t<8;t++) {
            int before=_state.heads[t], after=s.heads[t];
            if (before==after) continue;
            if (before>=_page*16 && before<_page*16+16) {
                auto *old=_pads[t][before%16]; old.cursor=NO; old.needsDisplay=YES;
            }
            if (after>=_page*16 && after<_page*16+16) {
                auto *next=_pads[t][after%16]; next.cursor=s.playing; next.needsDisplay=YES;
            }
            _state.heads[t]=after;
        }
        return;
    }
    if (!ok && !force && !_connected) return;
    _connected=ok;
    if (ok) _state=s;
    [self updateControls];
}
- (void)lit:(BOOL)lit key:(TaktwerftKey *)key {
    key.lit=lit;
    [key setAccessibilityValue:lit?@"On":@"Off"];
    key.needsDisplay=YES;
}
- (void)updateControls {
    const werk::Pattern& p=_state.pattern;
    int track=p.selectedTrack;
    const Track& tr=p.tracks[track];
    for (NSView *v in self.subviews) if ([v isKindOfClass:TaktwerftKey.class]) ((TaktwerftKey*)v).enabled=_connected;
    for (int i=0;i<2;i++) [self lit:i==(p.hostSync ? 0 : 1) key:_clock[i]];
    [self lit:_state.playing key:_start]; [self lit:_state.paused key:_pause];
    [self lit:_connected && !_state.playing && !_state.armed && !_state.paused key:_stop];
    [self lit:p.record key:_rec]; [self lit:p.quantize key:_quant];
    [_tempo refresh:p.hostSync?_state.effectiveTempo:p.tempo available:_connected && !p.hostSync];
    _tempo.toolTip=p.hostSync?@"Host tempo. Change the tempo in the host.":@"Set the internal tempo in BPM.";
    for (int i=0;i<4;i++) {
        [self lit:i==_page key:_pageKeys[i]];
        [self lit:(i+1)*16==tr.length key:_lengthKeys[i]];
    }
    for (int t=0;t<8;t++) {
        const Track& row=p.tracks[t];
        [self lit:row.enabled key:_lamps[t]];
        _tracks[t].mutedLane=!row.enabled;
        [self lit:t==track key:_tracks[t]];
        for (int i=0;i<16;i++) {
            int s=_page*16+i;
            TaktwerftKey *pad=_pads[t][i];
            const Step& step=row.steps[s];
            pad.playable=s<row.length;
            pad.enabled=_connected && pad.playable;
            pad.strength=step.velocity;
            pad.mutedLane=!row.enabled;
            pad.selectedPad=t==track && s==_step;
            pad.cursor=_state.playing && _state.heads[t]==s;
            pad.lit=step.on; pad.needsDisplay=YES;
            NSString *desc=[NSString stringWithFormat:@"%@, step %d, %@, %@", lane(t),s+1,
                  !pad.playable?@"outside track length":(step.on?@"on":@"off"),noteLabel(step.note)];
            if (![pad.toolTip isEqual:desc]) { pad.toolTip=desc; [pad setAccessibilityLabel:desc]; }
            [pad setAccessibilityValue:step.on?@"On":@"Off"];
        }
    }
    [_channel refresh:tr.channel available:_connected];
    [_trackVel refresh:tr.velocity available:_connected];
    [_volume refresh:tr.volume available:_connected];
    [_pan refresh:tr.pan available:_connected];
    const Step& s=tr.steps[_step];
    BOOL editable=_connected && _step<tr.length;
    [_note refresh:s.note available:editable];
    [_velocity refresh:s.velocity available:editable];
    [_gate refresh:s.gate available:editable];
    [_offset refresh:s.offset available:editable];
    self.needsDisplay=YES;
}
- (BOOL)navigate:(NSEvent *)event key:(TaktwerftKey *)key {
    int t=(int)key.row, s=_page*16+(int)key.column;
    switch(event.keyCode) {
        case 123: s--; break; // left
        case 124: s++; break;
        case 125: t++; break;
        case 126: t--; break;
        case 116: s-=16; break; // page up
        case 121: s+=16; break;
        default: return NO;
    }
    t=std::clamp(t,0,7);
    s=std::clamp(s,0,std::max(0,(int)_state.pattern.tracks[t].length-1));
    [self selectTrack:t step:s];
    [self.window makeFirstResponder:_pads[t][s%16]];
    return YES;
}
- (void)drawRect:(NSRect)dirty {
    // The optically rendered metal, gaskets, vents and screws stay stationary
    // while the host tracks controls and updates the visible lamps independently.
    if (_chassisImage) {
        [_chassisImage drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationCopy
                         fraction:1 respectFlipped:YES hints:nil];
    } else {
        box(self.bounds,ink(0xb8bec0));
        box(NSMakeRect(8,7,1008,71),ink(0x233644),4);
        box(NSMakeRect(12,164,1000,358),ink(0x24292d),5);
        box(NSMakeRect(856,17,133,45),ink(0x22272a),2);
    }

    // Printed marks stay native-resolution when the editor is zoomed.
    for (int i=0;i<4;i++) {
        CGFloat x=31.5+i*10;
        box(NSMakeRect(x,42-i*5,6,13+i*5),ink(0xf3ac74),.8);
        box(NSMakeRect(x,33-i*5,6,3.3),ink(0xf3ac74),.4);
    }
    NSFont *brand=[NSFont fontWithName:@"DINAlternate-Bold" size:39] ?: font(36,NSFontWeightBold);
    label(@"TAKTWERFT",NSMakeRect(90,13,247,51),brand,0xf4f3ed,NSTextAlignmentLeft,1.4);
    line(332,22,1,34,0x8e9a9c);
    label(@"MIDI STEP",NSMakeRect(350,20,155,19),font(14,NSFontWeightBold),0xe9eef0,NSTextAlignmentLeft,1.4);
    label(@"SEQUENCER",NSMakeRect(350,39,155,19),font(14,NSFontWeightBold),0xe9eef0,NSTextAlignmentLeft,1.4);
    label(@"W8",NSMakeRect(861,10,122,58),[NSFont fontWithName:@"DINAlternate-Bold" size:40] ?: font(37,NSFontWeightBold),
          0xf3ae72,NSTextAlignmentCenter,2.2);

    constexpr unsigned print=0x1c242b, secondary=0x26313a;
    caption(@"TRANSPORT",26,88,135,print);
    caption(@"CLOCK SOURCE",372,88,148,print);
    caption(@"TEMPO / BPM",539,88,145,print);
    caption(@"MIDI INPUT",699,88,220,print);

    label(@"Pattern",NSMakeRect(28,174,96,35),font(23,NSFontWeightSemibold),0xf7f3ea);
    line(128,184,1,17,0x626b71);
    NSString *status = !_connected?@"Unavailable":_state.playing?@"Running":_state.paused?@"Paused":_state.armed?@"Ready":@"Stopped";
    indicator(NSMakePoint(147,193.3),_state.playing ? 0xb5edc9 : 0x839292);
    label(status,NSMakeRect(158,178,105,28),font(14,NSFontWeightMedium),0xe1e6e6);
    caption(@"STEP PAGE",595,183,86,0xc8d1d4);
    line(26,215,972,.75,0x555b60);
    caption(@"ON",28,221,26,0xd0d8d9); caption(@"TRACK",58,221,93,0xd0d8d9);
    caption(@"LEN",160,221,40,0xd0d8d9);
    for (int i=0;i<16;i++) {
        label([NSString stringWithFormat:@"%02d",_page*16+i+1],NSMakeRect(padX(i),220,45,21),
              font(13,NSFontWeightSemibold,true),i%4==0?0xf4d4ad:0xd2d9db,NSTextAlignmentCenter);
    }
    line(198,222,.6,278,0x64696c);
    for (int i=0;i<8;i++) {
        CGFloat y=firstRowY+i*rowPitch;
        BOOL selected=i==_state.pattern.selectedTrack;
        if (selected) {
            box(NSMakeRect(20,y-1.3,173,29.5),ink(0xb2bcc2,.15),2.7);
            box(NSMakeRect(19,y+1.7,2.5,23.5),ink(0xffb172),.8);
        }
        label([NSString stringWithFormat:@"%d",_state.pattern.tracks[i].length],NSMakeRect(156,y,37,27),
              font(14,NSFontWeightMedium,true),selected?0xfcf1dc:0xc6d0d1,NSTextAlignmentCenter);
    }
    int t=_state.pattern.selectedTrack;
    label([NSString stringWithFormat:@"Track %02d",t+1],NSMakeRect(26,529,104,38),font(23,NSFontWeightSemibold),print);
    label(lane(t),NSMakeRect(132,531,88,35),font(16,NSFontWeightMedium),secondary);
    caption(@"LENGTH",248,541,65,secondary);
    label([NSString stringWithFormat:@"Step %02d",_step+1],NSMakeRect(545,529,110,38),font(23,NSFontWeightSemibold),print);
    const auto& tr=_state.pattern.tracks[t];
    NSString *state = _step>=tr.length?@"Outside track length":tr.steps[_step].on?@"On":@"Off";
    indicator(NSMakePoint(669,550),_step<tr.length && tr.steps[_step].on?0xffaf64:0x748080);
    label(state,NSMakeRect(681,531,309,35),font(15,NSFontWeightMedium),secondary);
    caption(@"MIDI channel",26,575,113,print); caption(@"Velocity scale",145,575,120,print);
    caption(@"Volume · CC7",270,575,121,print); caption(@"Pan · CC10",396,575,113,print);
    caption(@"Note",545,575,110,print); caption(@"Velocity",662,575,107,print);
    caption(@"Gate %",775,575,107,print); caption(@"Offset %",887,575,110,print);
    label(@"Click a pad to toggle   ·   ⌥ click to select   ·   Drag to adjust   ·   Shift for fine control",
          NSMakeRect(30,692,802,28),font(12.5,NSFontWeightMedium),secondary);
}
@end

@interface WerkstattViewFactory : NSObject <AUCocoaUIBase>
@end
@implementation WerkstattViewFactory
- (unsigned)interfaceVersion { return 0; }
- (NSString *)description { return @"Taktwerft W8"; }
- (NSView *)uiViewForAudioUnit:(AudioUnit)inAudioUnit withSize:(NSSize)inPreferredSize {
    return [[TaktwerftEditor alloc] initWithUnit:inAudioUnit];
}
@end
