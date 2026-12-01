// Drives the returned Cocoa factory view as a host would, in a private offscreen window.
#import "../host/Host.hpp"
#import "../src/PanelLabel.hpp"
#include <algorithm>
#include <cstring>
#include <iostream>
#include <memory>
using namespace audition;
static void require(bool ok, const char *message) { if (!ok) throw std::runtime_error(message); }
static NSView *find(NSView *v, NSString *name) {
    if ([v.identifier isEqualToString:name]) return v;
    for (NSView *sub in v.subviews) { NSView *result=find(sub,name); if(result) return result; }
    return nil;
}
static void idle() { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.08]]; }
static void press(NSView *view, NSString *idn) {
    NSButton *button=(NSButton *)find(view,idn);
    if(![button isKindOfClass:NSButton.class] || !button.enabled)
        throw std::runtime_error(std::string("Unavailable editor control: ") + idn.UTF8String);
    [button performClick:nil];
}
static void typeValue(NSView *v, NSString *name, NSString *value) {
    NSTextField *field=(NSTextField*)find(v,name);
    require([field isKindOfClass:NSTextField.class] && field.editable,"Editable numeric field");
    [v.window makeFirstResponder:field];
    NSText *editor=field.currentEditor;
    require(editor!=nil,"Mac text editor opened");
    editor.string=value;
    [v.window makeFirstResponder:nil];
}
static void key(NSWindow *w, unsigned short code, NSString *chars) {
    NSEvent *e=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
          windowNumber:w.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code];
    [w.firstResponder keyDown:e];
}
static void picture(NSView *v, NSString *directory, NSString *name) {
    [v layoutSubtreeIfNeeded]; [v displayIfNeeded];
    NSBitmapImageRep *bitmap=[v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:bitmap];
    NSData *png=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    require(png.length>15000 && [png writeToFile:[directory stringByAppendingPathComponent:name] atomically:YES],"Saving native screenshot");
}
// Exercise the nil-safe text path directly in an isolated bitmap context. The
// original exception report redacted which value was missing at draw time.
static void drawWithoutOptionalAttributes() {
    const NSSize size=NSMakeSize(160,42);
    NSBitmapImageRep *image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr
        pixelsWide:160 pixelsHigh:42 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
        isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    auto *bytes=image.bitmapData;
    require(bytes!=nullptr,"Bitmap for drawing fallback label");
    const auto length=image.bytesPerRow*image.pixelsHigh;
    memset(bytes,0,length);
    [NSGraphicsContext saveGraphicsState];
    @try {
        NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:image];
        w8::drawPanelLabel(@"Studio",NSMakeRect(0,0,size.width,size.height),nil,nil,NSTextAlignmentCenter,0);
    } @finally {
        [NSGraphicsContext restoreGraphicsState];
    }
    require(std::any_of(bytes,bytes+length,[](uint8_t byte){return byte!=0;}),
            "Optional attributes fall back to legible rendered text");
}

static void exerciseAccessibleRedraw(NSView *root, Host& host) {
    NSArray<NSString *> *controls=@[@"Select track 5, Kick", @"pad-5-15",
        @"Arm MIDI recording on the selected track", @"Snap newly recorded notes to the nearest sixteenth",
        @"Show steps 17–32", @"Show steps 1–16", @"Enable track 5, Kick"];

    press(root,@"Show steps 1–16");
    const auto before=host.snapshot().pattern;
    for (int pass=0;pass<2;++pass) {
        for (NSString *identifier in controls) {
            NSButton *key=(NSButton *)find(root,identifier);
            require([key isKindOfClass:NSButton.class] && key.enabled, "Accessible control exists");
            [key highlight:YES];
            NSBitmapImageRep *pixels=[key bitmapImageRepForCachingDisplayInRect:key.bounds];
            [key cacheDisplayInRect:key.bounds toBitmapImageRep:pixels];
            [key highlight:NO];
            id element=NSAccessibilityUnignoredDescendant(key);
            if (![element isAccessibilityElement] || ![[element accessibilityRole] isEqual:NSAccessibilityButtonRole] ||
                NSIsEmptyRect([element accessibilityFrame]))
                throw std::runtime_error(std::string("Unavailable accessibility button: ")+identifier.UTF8String);
            // AppKit may return NO even when its native cell dispatches the action.
            [element accessibilityPerformPress];
            [root displayIfNeeded];
            check(host.render(512),"Render after accessibility press");
            if ([identifier hasPrefix:@"Show steps "]) {
                NSButton *firstPad=(NSButton *)find(root,@"pad-2-1");
                NSString *label=firstPad.accessibilityLabel;
                NSString *step=[identifier isEqual:@"Show steps 17–32"] ? @"step 17," : @"step 1,";
                require([label containsString:step],"Accessibility page switch exposes the expected steps");
            }
        }
        const auto data=host.snapshot().pattern;
        const bool first=pass==0;
        require(data.selectedTrack==4 && bool(data.record)==(bool(before.record)^first) &&
                bool(data.quantize)==(bool(before.quantize)^first) &&
                bool(data.tracks[4].enabled)==(bool(before.tracks[4].enabled)^first) &&
                bool(data.tracks[4].steps[14].on)==(bool(before.tracks[4].steps[14].on)^first),
                "Accessibility actions reach the selected pad, lane and capture controls");
    }
}
int main(int argc,char **argv) { @autoreleasepool {
    try {
        if(argc!=3) throw std::runtime_error("Usage: editor_tests /absolute/Plugin.component capture-directory");
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        auto host=std::make_unique<Host>(); host->load([NSString stringWithUTF8String:argv[1]]);
        check(host->render(512),"First AU render");
        NSView *v=host->view(); NSWindow *w=[[NSWindow alloc] initWithContentRect:v.frame
                 styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed=NO; w.contentView=v; [w display]; idle();
        NSString *dir=[NSString stringWithUTF8String:argv[2]];
        picture(v,dir,@"Taktwerft W8.png");
        const bool before=host->snapshot().pattern.tracks[0].steps[1].on;
        press(v,@"pad-1-2"); require(host->snapshot().pattern.tracks[0].steps[1].on!=before,"Pad click toggles the AU state");
        key(w,124,[NSString stringWithFormat:@"%C",(unichar)NSRightArrowFunctionKey]);
        require(w.firstResponder == find(v,@"pad-1-3"),"Right arrow moves pad focus");
        bool third=host->snapshot().pattern.tracks[0].steps[2].on; key(w,49,@" ");
        require(host->snapshot().pattern.tracks[0].steps[2].on!=third,"Space toggles focused cell");
        press(v,@"Select track 3, Glass");
        press(v,@"Set the selected track to 32 steps");
        press(v,@"Show steps 17–32");
        press(v,@"pad-3-8");
        typeValue(v,@"Step velocity",@"113"); typeValue(v,@"Step note name or MIDI number",@"78");
        typeValue(v,@"Track pan, MIDI CC 10",@"87");
        auto track=host->snapshot().pattern.tracks[2];
        require(track.length==32 && track.steps[23].on && track.steps[23].velocity==113 && track.steps[23].note==78 &&
                track.pan==87 && host->snapshot().pattern.tracks[0].length==16,"Second page field editing and independent length");
        press(v,@"Enable track 5, Kick"); require(!host->snapshot().pattern.tracks[4].enabled,"Mute single track");
        press(v,@"Use the internal tempo"); typeValue(v,@"Tempo in beats per minute",@"126.5");
        press(v,@"Arm MIDI recording on the selected track"); press(v,@"Snap newly recorded notes to the nearest sixteenth");
        press(v,@"Start or arm the sequencer");
        for (int i=0;i<31;++i) check(host->render(4096),"Run");
        idle();
        auto s=host->snapshot();
        require(s.playing && s.pattern.record && !s.pattern.quantize && s.effectiveTempo==126.5,"Play, arm, quantize and tempo through UI");
        picture(v,dir,@"Editing a track.png");
        press(v,@"Pause at the current sequence position"); check(host->render(512),"Pause"); idle();
        require(host->snapshot().paused,"Pause button");
        press(v,@"Stop and reset the sequence"); check(host->render(512),"Stop"); idle();
        require(!host->snapshot().playing && !host->snapshot().armed,"Stop button");
        @try {
            drawWithoutOptionalAttributes();
            exerciseAccessibleRedraw(v,*host);
        } @catch(NSException *exception) {
            throw std::runtime_error(std::string("Accessibility drawing exception: ")+
                                     (exception.reason.UTF8String ?: "unknown reason"));
        }
        std::cout << "PASS Optional label attributes and highlighted controls across 14 native accessibility presses.\n";
        w.contentView=nil; [w close];
        std::cout << "PASS Cocoa view discovery, native pad actions, arrow and Space keys, page navigation, numeric entry, per-track switches, record, quantize, tempo and transport. Two native screenshots saved.\n";
    } catch(const std::exception &e) { std::cerr<<e.what()<<"\n"; return 1; }
} return 0; }
