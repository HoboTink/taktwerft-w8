// Orthographic material sample for the machined rotary control.
// All knobs share this static image. Value changes rotate only the index mark.
#pragma once
#include "ControlDetents.hpp"
#include "DetentFeedback.hpp"
namespace w8dial {

static double softEdge(double radius, double distance, double feather) {
    return std::clamp((radius - distance) / feather + .5, 0., 1.);
}
static double grain(unsigned x, unsigned y) {
    uint32_t n = x*1973u + y*9277u + 0x68bc21ebu;
    n ^= n >> 16; n *= 0x85ebca6bu; n ^= n >> 13;
    return (n & 1023u)/1023. - .5;
}
static NSImage *material() {
    static NSImage *image = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        constexpr int pixels = 240;
        constexpr double scale = 4.;
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr
            pixelsWide:pixels pixelsHigh:pixels bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
            isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
            bitmapFormat:NSBitmapFormatAlphaNonpremultiplied bytesPerRow:pixels*4 bitsPerPixel:32];
        unsigned char *data = bitmap.bitmapData;
        for (unsigned y=0; y<pixels; ++y) {
            for (unsigned x=0; x<pixels; ++x) {
                const double dx=(x+.5)/scale-30., dy=(y+.5)/scale-29.0;
                // Cast and contact shadows grow softer farther from the knob.
                const double distance=std::hypot(dx-1.4,(dy-3.7)*.99);
                const double blur=std::max(0.,distance-20.0);
                double opacity=.49*std::exp(-.082*blur*blur);
                double red=10., green=12., blue=13.;
                const double radius=std::hypot(dx,dy);
                const double theta=std::atan2(dy,dx);
                const double light=std::cos(theta+2.30);
                const double rib=std::cos(theta*30.);
                const double outline=21.95 + .42*rib;
                const double cover=softEdge(outline,radius,.30);
                if (cover>0.) {
                    const double speck=grain(x,y);
                    const double flank=std::cos(theta*30.+.80);
                    const double tooth=std::max(0.,rib);
                    double luma;
                    if (radius>19.4) {
                        const double outer=softEdge(outline-.5,radius,1.);
                        luma=21.+11.*light+14.*flank+18.*tooth*std::max(0.,light)
                            + 12.*outer + speck*4.;
                    } else if (radius>15.7) {
                        const double chamfer=softEdge(17.95,radius,2.9);
                        luma=42.+22.*light+7.*flank + 15.*chamfer + 3.*speck;
                    } else {
                        // A turned stainless insert reflects the broad softbox in two
                        // opposed lobes. Fine concentric tool marks break the reflection.
                        const double brushed=.5+.5*std::cos(2.*theta+1.02);
                        const double room=.5+.5*std::cos(theta-2.);
                        const double grooves=2.2*std::sin(radius*11.7) + 1.5*std::sin(radius*26.1);
                        luma=107.+109.*std::pow(brushed,.87)+15.*room + grooves + 4.*speck
                            - 5.*radius/15.;
                        if (radius>14.95) luma=178.+65.*light;
                        if (radius>15.42) luma=41.+19.*light;
                    }
                    const double warm=radius<15.7 ? 3.5 : -1.7;
                    double a=cover+opacity*(1.-cover);
                    red=(cover*(luma+warm)+opacity*(1.-cover)*red)/a;
                    green=(cover*luma+opacity*(1.-cover)*green)/a;
                    blue=(cover*(luma-warm*.62)+opacity*(1.-cover)*blue)/a;
                    opacity=a;
                }
                unsigned char *p=data+(y*pixels+x)*4;
                auto byte=[](double v){return static_cast<unsigned char>(std::clamp(std::round(v),0.,255.));};
                p[0]=byte(red); p[1]=byte(green); p[2]=byte(blue); p[3]=byte(opacity*255.);
            }
        }
        bitmap.size=NSMakeSize(60,60);
        image=[[NSImage alloc] initWithSize:bitmap.size];
        [image addRepresentation:bitmap];
    });
    return image;
}
static void stroke(NSPoint a, NSPoint b, NSColor *color, CGFloat width) {
    NSBezierPath *p=[NSBezierPath bezierPath];
    [p moveToPoint:a]; [p lineToPoint:b]; p.lineWidth=width; p.lineCapStyle=NSLineCapStyleRound;
    [color setStroke]; [p stroke];
}
static NSPoint radial(double radius, double angle) {
    return NSMakePoint(30+std::cos(angle)*radius,29+std::sin(angle)*radius);
}
static constexpr double pi=3.14159265358979323846;
static double angleFor(double fraction) { return (135.+270.*fraction)*pi/180.; }

static double knobAngle(const w8::DetentScale &scale,int value) {
    // The note encoder has twelve positions per revolution. The adjacent readout carries the octave.
    return scale.semitones() ? (-90.+(value%12)*30.)*pi/180. : angleFor(scale.fraction(value));
}
static void drawKnob(const w8::DetentScale &scale,int value,bool enabled,bool focused) {
    const int last=scale.semitones()?11:scale.high;
    for (int mark=scale.low;mark<=last;++mark) {
        if (!scale.isMark(mark)) continue;
        double angle=knobAngle(scale,mark);
        bool major=scale.isAnchor(mark);
        stroke(radial(25.1,angle),radial(major?28.25:27.5,angle),
               ink(0x283436,enabled?.87:.44),major?1.5:1.);
    }
    [material() drawInRect:NSMakeRect(0,0,60,60) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
        fraction:enabled?1.:.60 respectFlipped:YES hints:nil];
    double angle=knobAngle(scale,value);
    stroke(radial(8.1,angle),radial(19.1,angle),ink(0x302c26,enabled?.95:.55),3.7);
    stroke(radial(8.5,angle),radial(18.6,angle),ink(enabled?0xffbf78:0xd1c4ad),1.75);
    if (focused) {
        [ink(0x007286) setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(5.5,4.5,49,49)];
        ring.lineWidth=1.6; [ring stroke];
    }
}
static constexpr double faderMargin=10.;
static double faderX(CGFloat width,const w8::DetentScale &scale,int value) {
    return faderMargin + scale.fraction(value)*(width-2*faderMargin);
}
static void drawFader(NSRect bounds,const w8::DetentScale &scale,int value,bool enabled,bool focused) {
    const CGFloat w=NSWidth(bounds);
    // The slot lip reflects the panel, with a dark recessed channel above it.
    const NSRect slot=NSMakeRect(faderMargin-2.,10.5,w-2*faderMargin+4.,6.);
    box(NSOffsetRect(slot,0,.95),ink(0xf4f2e8,.8),3.);
    box(slot,ink(0x14191c),3.);
    box(NSInsetRect(slot,1.2,1.2),ink(0x080c0f),2.);
    box(NSMakeRect(NSMinX(slot)+2.,NSMinY(slot)+4.,NSWidth(slot)-4.,.65),ink(0x6a7374),.35);
    for (int mark=scale.low;mark<=scale.high;++mark) {
        if (!scale.isMark(mark)) continue;
        bool anchor=scale.isAnchor(mark);
        const CGFloat x=faderX(w,scale,mark);
        stroke(NSMakePoint(x,24.),NSMakePoint(x,anchor?30.6:27.5),ink(0x243034,enabled?.85:.38),anchor?1.4:.9);
        if (scale.field==werk::EditField::Pan && mark==64)
            box(NSMakeRect(x-2.3,30.,4.6,1.5),ink(0x273336),.75);
    }
    const CGFloat x=faderX(w,scale,value);
    const NSRect cap=NSMakeRect(x-8.75,1.,17.5,21.8);
    box(NSOffsetRect(cap,1.4,2.4),ink(0x11171a,.23),3.5);
    box(NSOffsetRect(cap,.8,1.4),ink(0x11171a,.34),3.);
    box(cap,ink(0x171c1d),2.8);
    auto *top=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cap,1.,1.) xRadius:2 yRadius:2];
    auto *alloy=[[NSGradient alloc] initWithColors:@[ink(0xc5c5b9),ink(0x777e7b),ink(0x434a4a),ink(0x22282a)]];
    [alloy drawInBezierPath:top angle:90];
    for (CGFloat y=4.5;y<21.;y+=3.) {
        for (CGFloat dx : {-5.7,2.5}) {
            box(NSMakeRect(x+dx,y,3.3,.55),ink(0x1a2122,.88),.25);
            box(NSMakeRect(x+dx,y+.65,3.3,.4),ink(0xdce0d6,.68),.2);
        }
    }
    box(NSMakeRect(x-1.45,3.,2.9,17.3),ink(0x292d29),1.);
    box(NSMakeRect(x-.75,3.4,1.5,16.5),ink(enabled?0xffbe76:0xb8ab91),.65);
    if (focused) rim(NSInsetRect(bounds,.8,.6),0x007286,3.5,1.5);
}
static void glass(NSRect bounds, BOOL enabled) {
    box(NSOffsetRect(bounds,0,.7),ink(0xe5e4d8,.9),3.8);
    box(bounds,ink(0x3a4140),3.8);
    NSRect inner=NSInsetRect(bounds,1.15,1.2);
    NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:inner xRadius:2.6 yRadius:2.6];
    NSGradient *g=[[NSGradient alloc] initWithColors:@[ink(0x141e21),ink(0x253034),ink(0x20292b)]];
    [g drawInBezierPath:shape angle:90];
    box(NSMakeRect(NSMinX(inner)+2,NSMinY(inner)+1,NSWidth(inner)-4,.55),ink(0xe2e8df,enabled?.24:.13),.3);
}
}

namespace w8dial {
static void trimKey(NSRect b, BOOL enabled) {
    NSRect well=NSInsetRect(b,.5,1.);
    box(well,ink(0x514f49),3.);
    NSRect cap=NSInsetRect(well,.9,1.1);
    cap.size.height-=1.;
    auto *shape=[NSBezierPath bezierPathWithRoundedRect:cap xRadius:2.4 yRadius:2.4];
    auto *gradient=[[NSGradient alloc] initWithStartingColor:ink(enabled?0xf6f1df:0xd2d0c6)
                                             endingColor:ink(enabled?0xc3bfaf:0xb8b7af)];
    [gradient drawInBezierPath:shape angle:90];
    box(NSMakeRect(NSMinX(cap)+2,NSMinY(cap)+.6,NSWidth(cap)-4,.65),ink(0xffffff,.72),.3);
}
}

@interface TaktwerftDial : NSView
@property(nonatomic,weak) TaktwerftNumber *owner;
@property(nonatomic) werk::EditField field;
@end

@implementation TaktwerftDial {
    CGFloat _lastAxis;
    w8::DetentDrag _gesture;
    BOOL _tracking;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return self.owner.available; }
- (BOOL)canBecomeKeyView { return [self acceptsFirstResponder]; }
- (BOOL)becomeFirstResponder { self.needsDisplay=YES; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { self.needsDisplay=YES; return [super resignFirstResponder]; }
- (w8::DetentScale)scale {
    return {_field,int(self.owner.low),int(self.owner.high)};
}
- (void)drawRect:(NSRect)dirty {
    auto scale=[self scale]; auto *n=self.owner;
    bool focused=self.window.isKeyWindow && self.window.firstResponder==self;
    int value=std::clamp(int(std::round(n.amount)),scale.low,scale.high);
    if (scale.linear()) w8dial::drawFader(self.bounds,scale,value,n.available,focused);
    else w8dial::drawKnob(scale,value,n.available,focused);
}
- (BOOL)applyValue:(double)value {
    auto *n=self.owner;
    if (!n.available || !n.change || !std::isfinite(value)) return NO;
    double snapped=std::clamp(std::round(value),n.low,n.high);
    if (snapped!=n.amount) n.change(snapped);
    return YES;
}
- (void)moveBy:(double)delta fine:(BOOL)fine {
    auto next=_gesture.move([self scale],delta,fine);
    if ([self applyValue:next.value] && next.crossed) w8::performDetent(self,next.anchor);
}
- (void)mouseDown:(NSEvent *)event {
    if (!self.owner.available) return;
    [self.window makeFirstResponder:self];
    _tracking=YES;
    auto scale=[self scale];
    NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
    _lastAxis=scale.linear()?p.x:-p.y;
    int current=int(self.owner.amount);
    _gesture.begin(current);
    if (scale.linear() && !(event.modifierFlags & NSEventModifierFlagShift)) {
        CGFloat centre=w8dial::faderX(NSWidth(self.bounds),scale,current);
        if (std::abs(p.x-centre)>9.) {
            double travel=NSWidth(self.bounds)-2.*w8dial::faderMargin;
            [self moveBy:(p.x-centre)*(scale.high-scale.low)/travel fine:NO];
        }
    }
}
- (void)mouseDragged:(NSEvent *)event {
    if (!_tracking || !self.owner.available) return;
    auto scale=[self scale];
    NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
    CGFloat axis=scale.linear()?p.x:-p.y;
    double gain=(scale.high-scale.low)/142.;
    if (scale.linear()) gain=(scale.high-scale.low)/(NSWidth(self.bounds)-2.*w8dial::faderMargin);
    if (scale.semitones()) gain=.25; // Four points of knob travel per semitone.
    BOOL fine=(event.modifierFlags & NSEventModifierFlagShift)!=0;
    [self moveBy:(axis-_lastAxis)*gain*(fine?.20:1.) fine:fine];
    _lastAxis=axis;
}
- (void)mouseUp:(NSEvent *)event { _tracking=NO; }
- (void)keyDown:(NSEvent *)event {
    if (!self.owner.available) { [super keyDown:event]; return; }
    switch (event.keyCode) {
        case 123: case 125: [self applyValue:self.owner.amount-1.]; break;
        case 124: case 126: [self applyValue:self.owner.amount+1.]; break;
        case 115: [self applyValue:self.owner.low]; break;
        case 119: [self applyValue:self.owner.high]; break;
        default: [super keyDown:event]; break;
    }
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilitySliderRole; }
- (id)accessibilityValue { return @(self.owner.amount); }
- (id)accessibilityMinValue { return @(self.owner.low); }
- (id)accessibilityMaxValue { return @(self.owner.high); }
- (BOOL)isAccessibilityEnabled { return self.owner.available; }
- (BOOL)accessibilityPerformIncrement { return [self applyValue:self.owner.amount+1.]; }
- (BOOL)accessibilityPerformDecrement { return [self applyValue:self.owner.amount-1.]; }
- (void)setAccessibilityValue:(id)value {
    if ([value isKindOfClass:NSNumber.class]) [self applyValue:[(NSNumber *)value doubleValue]];
}
@end
