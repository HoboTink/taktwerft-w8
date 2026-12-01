#import "NightService.hpp"
#include <cstdio>
#include <memory>
#include <stdexcept>

int main(int argc, const char *argv[]) { @autoreleasepool {
    try {
        if (argc!=3) throw std::runtime_error("Expected a component and an output .aupreset");
        auto component=[NSString stringWithUTF8String:argv[1]];
        auto filename=[NSString stringWithUTF8String:argv[2]];
        auto host=std::make_unique<audition::Host>();
        host->load(component); night_service::install(*host);
        NSDictionary *state=CFBridgingRelease(host->get<CFPropertyListRef>(kAudioUnitProperty_ClassInfo));
        NSError *error=nil;
        NSData *xml=[NSPropertyListSerialization dataWithPropertyList:state format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
        if (!xml || ![xml writeToFile:filename options:NSDataWritingAtomic error:&error])
            throw std::runtime_error(error.localizedDescription.UTF8String ?: "Could not write pattern");
        auto reader=std::make_unique<audition::Host>(); reader->load(component);
        NSData *disk=[NSData dataWithContentsOfFile:filename];
        id imported=[NSPropertyListSerialization propertyListWithData:disk options:NSPropertyListImmutable format:nullptr error:&error];
        if (!imported) throw std::runtime_error("Could not read saved pattern");
        reader->set(kAudioUnitProperty_ClassInfo,(__bridge CFPropertyListRef)imported);
        audition::check(reader->render(192),"Rendering recalled pattern");
        NSDictionary *recalled=CFBridgingRelease(reader->get<CFPropertyListRef>(kAudioUnitProperty_ClassInfo));
        if (![state isEqual:recalled] || ![recalled[@"name"] isEqualToString:@"Night Service"] || [recalled[@"preset-number"] intValue]!=-1)
            throw std::runtime_error("Music or preset identity changed on recall");
        std::puts("PASS  Native AU user preset written and read back in a second packaged AU; all 512 steps, mix and title match.");
    } catch (const std::exception &e) {fprintf(stderr,"%s\n",e.what());return 1;}
} return 0; }
