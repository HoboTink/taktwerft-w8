#import "Host.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "Voices.hpp"
#include <atomic>
#include <memory>
#include <algorithm>
using namespace audition;
static bool checking = false;
static int checkResult = 1;

struct Playback {
    Host host;
    Voices voices{48000};
    AudioUnit output = nullptr;
    std::atomic<bool> rolling{false};
    std::atomic<unsigned> audibleBlocks{0};
    ~Playback() {
        if (output) { AudioOutputUnitStop(output); AudioUnitUninitialize(output); AudioComponentInstanceDispose(output); }
    }
    static OSStatus render(void *ref, AudioUnitRenderActionFlags *, const AudioTimeStamp *,
                           UInt32, UInt32 frames, AudioBufferList *io) {
        auto &p = *static_cast<Playback*>(ref);
        if (io->mNumberBuffers != 2) return kAudio_ParamError;
        auto *l = static_cast<float*>(io->mBuffers[0].mData);
        auto *r = static_cast<float*>(io->mBuffers[1].mData);
        if (!l || !r) return kAudio_ParamError;
        const bool rolling = p.rolling.load(std::memory_order_relaxed);
        if (p.host.playing && !rolling) p.host.seek(0);
        p.host.toggle(rolling);
        for (UInt32 pos = 0; pos < frames;) {
            auto n = std::min(frames - pos, Host::maxFrames);
            OSStatus err = p.host.render(n);
            if (err) { std::fill_n(l + pos, frames - pos, 0); std::fill_n(r + pos, frames - pos, 0); return err; }
            perform(p.voices, p.host, l + pos, r + pos, n);
            // Exercise the real device callback silently when running the packaged smoke check.
            if (checking) {
                bool hasSignal = false;
                for (unsigned i = 0; i < n; ++i) hasSignal |= std::abs(l[pos+i]) > .001f;
                if (hasSignal) p.audibleBlocks.fetch_add(1, std::memory_order_relaxed);
                std::fill_n(l+pos,n,0); std::fill_n(r+pos,n,0);
            }
            pos += n;
        }
        return noErr;
    }
    void openOutput() {
        AudioComponentDescription d{kAudioUnitType_Output, kAudioUnitSubType_DefaultOutput, kAudioUnitManufacturer_Apple,0,0};
        auto c = AudioComponentFindNext(nullptr, &d);
        if (!c) throw std::runtime_error("The Mac audio output is unavailable.");
        check(AudioComponentInstanceNew(c, &output), "Opening the Mac audio output");
        AudioStreamBasicDescription fmt{48000,kAudioFormatLinearPCM,
            kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
        check(AudioUnitSetProperty(output,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Input,0,&fmt,sizeof(fmt)), "Setting output format");
        AURenderCallbackStruct cb{render,this};
        check(AudioUnitSetProperty(output,kAudioUnitProperty_SetRenderCallback,kAudioUnitScope_Input,0,&cb,sizeof(cb)), "Connecting audition voices");
        check(AudioUnitInitialize(output), "Preparing audio output");
        check(AudioOutputUnitStart(output), "Starting audio output");
    }
};

@interface TWApp : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end
@implementation TWApp {
    std::unique_ptr<Playback> _p;
    NSWindow *_window;
    NSButton *_hostSwitch;
}
- (void)applicationDidFinishLaunching:(NSNotification *)notice {
    (void)notice;
    try {
        _p = std::make_unique<Playback>();
        NSString *component = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"W8 Unit"];
        _p->host.load(component);
        NSView *editor = _p->host.view();
        NSSize size = editor.frame.size;
        NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height+40)];
        editor.frame = NSMakeRect(0,40,size.width,size.height);
        [content addSubview:editor];
        NSTextField *caption = [NSTextField labelWithString:@"Audition    ·    Eight built-in voices    ·    Host clock 112 BPM"];
        caption.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        [caption sizeToFit]; [caption setFrameOrigin:NSMakePoint(18,12)]; [content addSubview:caption];
        _hostSwitch = [NSButton buttonWithTitle:@"Play host" target:self action:@selector(toggle:)];
        _hostSwitch.frame = NSMakeRect(size.width-126,5,110,30);
        _hostSwitch.toolTip = @"Start or stop the audition host, like pressing Play in Logic.";
        [content addSubview:_hostSwitch];
        _window = [[NSWindow alloc] initWithContentRect:content.frame
                  styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable
                  backing:NSBackingStoreBuffered defer:NO];
        _window.title = @"Taktwerft W8 Studio — Audition"; _window.delegate = self;
        _window.releasedWhenClosed = NO;
        NSScreen *screen = NSScreen.mainScreen;
        if (screen && (size.width > screen.visibleFrame.size.width-10 || size.height+75 > screen.visibleFrame.size.height)) {
            NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,MIN(size.width,screen.visibleFrame.size.width-10),
                                            MIN(size.height+40,screen.visibleFrame.size.height-50))];
            scroll.hasVerticalScroller = YES; scroll.hasHorizontalScroller = YES;
            scroll.documentView = content; [_window setContentSize:scroll.frame.size]; _window.contentView = scroll;
            [content scrollPoint:NSMakePoint(0,NSMaxY(content.bounds))];
        } else _window.contentView = content;
        [_window center];
        if (!checking) { [_window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; }
        _p->openOutput();
        if (checking) {
            [_hostSwitch performClick:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                unsigned blocks = self->_p->audibleBlocks.load();
                checkResult = blocks ? 0 : 1;
                fprintf(blocks ? stdout : stderr, "%s  Packaged Audition opened its bundled AU editor; %u device buffers contained synthesized audio before test muting.\n",
                        blocks ? "PASS" : "FAIL", blocks);
                [self->_hostSwitch performClick:nil]; [NSApp stop:nil];
                [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                    location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
            });
        }
    } catch (const std::exception &e) {
        if (checking) { fprintf(stderr,"FAIL  %s\n",e.what()); exit(1); }
        NSAlert *alert = [[NSAlert alloc] init]; alert.messageText = @"Audition could not start";
        alert.informativeText = [NSString stringWithUTF8String:e.what()]; [alert runModal]; [NSApp terminate:nil];
    }
}
- (void)showError:(NSString *)message {
    NSAlert *a=[NSAlert new]; a.messageText=@"Pattern file"; a.informativeText=message; [a runModal];
}
- (void)openPattern:(id)sender {
    NSOpenPanel *panel=[NSOpenPanel openPanel]; panel.allowedContentTypes=@[[UTType typeWithFilenameExtension:@"aupreset"]];
    if ([panel runModal]!=NSModalResponseOK) return;
    NSError *err=nil; NSData *bytes=[NSData dataWithContentsOfURL:panel.URL options:0 error:&err];
    id state=bytes ? [NSPropertyListSerialization propertyListWithData:bytes options:NSPropertyListImmutable format:nullptr error:&err] : nil;
    CFPropertyListRef plist=(__bridge CFPropertyListRef)state;
    if (!state || AudioUnitSetProperty(_p->host.unit,kAudioUnitProperty_ClassInfo,kAudioUnitScope_Global,0,&plist,sizeof(plist))!=noErr)
        [self showError:err.localizedDescription ?: @"This file does not contain a compatible W8 pattern."];
}
- (void)savePattern:(id)sender {
    NSSavePanel *panel=[NSSavePanel savePanel]; panel.allowedContentTypes=@[[UTType typeWithFilenameExtension:@"aupreset"]];
    panel.nameFieldStringValue=@"My W8 pattern.aupreset";
    if ([panel runModal]!=NSModalResponseOK) return;
    try {
        id value=CFBridgingRelease(_p->host.get<CFPropertyListRef>(kAudioUnitProperty_ClassInfo));
        NSError *err=nil;
        NSData *bytes=[NSPropertyListSerialization dataWithPropertyList:value format:NSPropertyListXMLFormat_v1_0 options:0 error:&err];
        if (!bytes || ![bytes writeToURL:panel.URL options:NSDataWritingAtomic error:&err])
            [self showError:err.localizedDescription ?: @"The file could not be saved."];
    } catch (const std::exception& ex) { [self showError:[NSString stringWithUTF8String:ex.what()]]; }
}
- (void)toggle:(id)sender {
    bool run = !_p->rolling.load(); _p->rolling.store(run);
    _hostSwitch.title = run ? @"Stop host" : @"Play host";
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (void)applicationWillTerminate:(NSNotification *)notice { [_window setContentView:nil]; _p.reset(); }
@end

int main(int argc, char** argv) { @autoreleasepool {
    checking = argc == 2 && !strcmp(argv[1],"--check-audition");
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:checking ? NSApplicationActivationPolicyProhibited : NSApplicationActivationPolicyRegular];
    NSMenu *main = [NSMenu new]; NSMenuItem *item = [main addItemWithTitle:@"Audition" action:nil keyEquivalent:@""];
    NSMenu *app = [NSMenu new]; [app addItemWithTitle:@"Quit Taktwerft W8 Audition" action:@selector(terminate:) keyEquivalent:@"q"];
    item.submenu = app;
    NSMenuItem *file=[main addItemWithTitle:@"File" action:nil keyEquivalent:@""];
    NSMenu *files=[NSMenu new]; files.title=@"File";
    [files addItemWithTitle:@"Open Pattern…" action:@selector(openPattern:) keyEquivalent:@"o"];
    [files addItemWithTitle:@"Save Pattern As…" action:@selector(savePattern:) keyEquivalent:@"s"];
    file.submenu=files; NSApp.mainMenu = main;
    __attribute__((objc_precise_lifetime)) TWApp *delegate = [TWApp new]; NSApp.delegate = delegate; [NSApp run]; (void)delegate;
} return checking ? checkResult : 0; }
