// Export Apple's native AU class-info format and reload each file in a fresh
// component. This is the same preset interface that Audition's File menu uses.
#import "Host.hpp"
#include <cstdio>
#include <memory>

using namespace audition;

static void failIf(bool condition, const char *message) {
    if (condition) throw std::runtime_error(message);
}

static void exportOne(NSString *component, NSString *directory, int index, NSString *name) {
    auto host=std::make_unique<Host>();
    host->load(component);
    const AUPreset choice{index,(__bridge CFStringRef)name};
    host->set(kAudioUnitProperty_PresentPreset,choice);
    NSDictionary *state=CFBridgingRelease(host->get<CFPropertyListRef>(kAudioUnitProperty_ClassInfo));
    failIf(![state[@"name"] isEqualToString:name] || [state[@"preset-number"] intValue]!=index,"Factory preset identity mismatch");
    NSError *error=nil;
    auto *data=[NSPropertyListSerialization dataWithPropertyList:state format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
    NSString *path=[directory stringByAppendingPathComponent:[name stringByAppendingString:@".aupreset"]];
    if (!data || ![data writeToFile:path options:NSDataWritingAtomic error:&error])
        throw std::runtime_error(error.localizedDescription.UTF8String ?: "Writing preset failed");
    NSData *saved=[NSData dataWithContentsOfFile:path];
    id loaded=saved?[NSPropertyListSerialization propertyListWithData:saved options:NSPropertyListImmutable format:nullptr error:&error]:nil;
    failIf(!loaded,"Reading preset failed");
    auto fresh=std::make_unique<Host>();
    fresh->load(component);
    fresh->set(kAudioUnitProperty_ClassInfo,(__bridge CFPropertyListRef)loaded);
    check(fresh->render(512),"Render recalled factory preset");
    NSDictionary *recalled=CFBridgingRelease(fresh->get<CFPropertyListRef>(kAudioUnitProperty_ClassInfo));
    failIf(![recalled isEqual:state],"Preset failed to round trip");
    int enabledNotes=0;
    for(const auto &lane:fresh->snapshot().pattern.tracks)
        for(int s=0;s<lane.length;s++) enabledNotes+=lane.steps[s].on!=0;
    failIf((index==0)!=(enabledNotes>0),"Unexpected note count");
    std::printf("PASS  %s written and recalled in a fresh AU (%d programmed cells).\n",name.UTF8String,enabledNotes);
}

int main(int argc,char **argv) { @autoreleasepool {
    try {
        failIf(argc!=3,"Usage: export-factory component-path destination-folder");
        auto *component=[NSString stringWithUTF8String:argv[1]];
        auto *directory=[NSString stringWithUTF8String:argv[2]];
        exportOne(component,directory,0,@"Relay Study");
        exportOne(component,directory,1,@"Blank");
    } catch(const std::exception &e) {std::fprintf(stderr,"%s\n",e.what());return 1;}
} }
