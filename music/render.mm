// Capture 12 bars through the shipped component, with the same synthesis as Audition.
#import "Host.hpp"
#include "Voices.hpp"
#include <array>
#include <fstream>
#include <iostream>
#include <memory>
#include <vector>
using namespace audition;
using namespace std;
static void require(bool ok,const char *why) { if (!ok) throw runtime_error(why); }
static void put16(ostream &out,int value){out.put(char(value));out.put(char(unsigned(value)>>8));}
static void put32(ostream &out,int value){put16(out,value);put16(out,value>>16);}

int main(int argc,const char *argv[]) { @autoreleasepool {
    try {
        require(argc==3,"Expected the component and the session directory");
        auto root=[NSString stringWithUTF8String:argv[2]];
        auto host=make_unique<Host>();
        host->load([NSString stringWithUTF8String:argv[1]]);
        auto url=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"Night Service.aupreset"]];
        NSDictionary *state=[NSDictionary dictionaryWithContentsOfURL:url error:nil];
        require(state!=nil,"Could not open Night Service");
        host->set(kAudioUnitProperty_ClassInfo,(__bridge CFPropertyListRef)state);
        auto score=host->snapshot().pattern;
        require(score.tracks[4].length==16 && !score.tracks[4].steps[14].on,"Base kick was edited");
        require(score.tracks[4].steps[0].on && score.tracks[4].steps[4].on &&
                score.tracks[4].steps[8].on && score.tracks[4].steps[12].on,"Missing kick beat");
        require(score.hostSync && score.tempo==112 && !score.record,"Host clock and record state");
        const int frames=round(48.*60.*48000./112.), tail=36000, total=frames+tail;
        string dir=argv[2];
        ofstream wave(dir+"/Night Service.wav",ios::binary), log(dir+"/events.tsv");
        require(wave && log,"Could not create music capture");
        wave.write("RIFF",4); put32(wave,total*4+36); wave.write("WAVEfmt ",8); put32(wave,16);
        put16(wave,1); put16(wave,2); put32(wave,48000); put32(wave,192000); put16(wave,4); put16(wave,16);
        wave.write("data",4); put32(wave,total*4);
        Voices voices(48000); array<float,1024>left{},right{};
        array<vector<pair<int,int>>,8> notes;
        bool active[8][128]{}, mix[8][2]{};
        array<double,2> energy{}; double difference=0.,peak=0.;
        int messages=0;
        host->toggle(true);
        for (int at=0; at<total;) {
            if (at==frames) host->toggle(false);
            int n=min<int>(left.size(),(at<frames?frames:total)-at);
            check(host->render(n),"Rendering recalled instrument"); require(!host->malformed,"MIDI token timing");
            for(size_t i=0;i<host->count;++i) {
                auto e=host->events[i]; int ch=e.status&15, op=e.status>>4;
                require(ch<8 && (i==0 || e.frame>=host->events[i-1].frame),"Wire order or routing");
                log<<at+e.frame<<'\t'<<int(e.status)<<'\t'<<int(e.a)<<'\t'<<int(e.b)<<'\n'; ++messages;
                if(op==9 && e.b) {
                    require(!active[ch][e.a],"Unreleased pitch"); active[ch][e.a]=true;
                    notes[ch].push_back({at+e.frame,e.a});
                } else if(op==8 || (op==9 && !e.b)) {
                    require(active[ch][e.a],"Unexpected release"); active[ch][e.a]=false;
                } else if(op==11 && e.a==7 && e.b==score.tracks[ch].volume) mix[ch][0]=true;
                else if(op==11 && e.a==10 && e.b==score.tracks[ch].pan) mix[ch][1]=true;
            }
            perform(voices,*host,left.data(),right.data(),n);
            for(int j=0;j<n;++j) {
                const double a=left[j],b=right[j]; require(isfinite(a) && isfinite(b),"Invalid output sample");
                peak=max(peak,max(abs(a),abs(b))); energy[0]+=a*a; energy[1]+=b*b; difference+=abs(a-b);
                put16(wave,lround(32767*a)); put16(wave,lround(32767*b));
            }
            at+=n;
        }
        int noteCount=0,maxError=0;
        for(int ch=0;ch<8;++ch) {
            const auto &t=score.tracks[ch];
            size_t found=0;
            for(int i=0;i<192;++i) {
                auto s=t.steps[i%t.length];
                if(!s.on) continue;
                require(found<notes[ch].size(),"Missing note");
                int error=abs(notes[ch][found].first-int(llround((i+s.offset*.01)*15.*48000./112.)));
                maxError=max(maxError,error);
                require(error<=1 && notes[ch][found].second==s.note,"Grid time or pitch mismatch");
                ++found;
            }
            require(found && found==notes[ch].size(),"Incorrect pattern cycle");
            require(mix[ch][0] && mix[ch][1],"Missing channel mixer settings");
            require(none_of(begin(active[ch]),end(active[ch]),[](bool on){return on;}),"Hanging note after stop");
            noteCount+=found;
            cout<<"Channel "<<ch+1<<"  length "<<int(t.length)<<"  attacks "<<found<<"\n";
        }
        require(peak<.99 && energy[0]/total>.004 && energy[1]/total>.004 && difference/total>.005,"Stereo level");
        cout<<"PASS  "<<noteCount<<" notes with matching releases; "<<messages<<" messages; max onset error "
            <<maxError<<" sample(s); stereo RMS "<<sqrt(energy[0]/total)<<", "<<sqrt(energy[1]/total)
            <<"; peak "<<peak<<" FS.\n";
    } catch(const exception &e) {cerr<<e.what()<<'\n';return 1;}
} return 0; }
