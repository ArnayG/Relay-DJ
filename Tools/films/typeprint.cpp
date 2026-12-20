// A dark print of a negative-switching kinetic type film. Offline, one
// luminance frame in and one RGB frame out. No source pixels hit the stage
// directly. Inverting a white card must leave the same ink on the screen.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <sys/stat.h>
#include <unistd.h>

namespace {
constexpr int W=960, H=540, N=W*H;
using Plane=std::array<float,N>;
using Row=std::array<float,W>;
using Column=std::array<float,H>;
struct RGB { uint8_t r,g,b; };
static_assert(sizeof(RGB)==3);
std::array<uint8_t,N> raw;
std::array<RGB,N> out;
Plane ink, wet, dry, scratch, medium, pool;
float unit(float x) { return std::clamp(x,0.f,1.f); }
float sqr(float x) { return x*x; }
uint8_t byte(float x) { return uint8_t(std::clamp(x,0.f,254.f)+.5f); }

// Separable running sums. This is independent of the size of the bloom.
void spread(const Plane& src,Plane& dst,int r) {
    const float scale=1.f/(2*r+1);
    for(int y=0;y<H;y++) {
        const float* a=src.data()+W*y;
        float* b=scratch.data()+W*y;
        float sum=0;
        for(int x=-r;x<W;x++) {
            if(x+r<W) sum+=a[x+r];
            if(x>r) sum-=a[x-r-1];
            if(x>=0) b[x]=sum*scale;
        }
    }
    Row sum{};
    for(int y=-r;y<H;y++) {
        if(y+r<H) for(int x=0;x<W;x++)sum[x]+=scratch[(y+r)*W+x];
        if(y>r) for(int x=0;x<W;x++)sum[x]-=scratch[(y-r-1)*W+x];
        if(y>=0) for(int x=0;x<W;x++)dst[y*W+x]=sum[x]*scale;
    }
}

// The two ends of the scale exchange places repeatedly in the original.
// Reserve solid colour for small letters. On large blocks or photographs
// expose the border and the details inside it, never the entire rectangle.
void develop(bool neon) {
    static int whiteout=0;
    int sum=0;
    for(uint8_t v:raw)sum+=v;
    const bool reverse=sum>N*127.5f;
    const float coverage=std::min(sum,N*255-sum)/(255.f*N);
    const float density=std::min(1.f,(neon?.135f:.088f)/(coverage+.001f));
    int marked=0;
    for(int y=0;y<H;y++) {
        const int above=std::max(0,y-1)*W,below=std::min(H-1,y+1)*W;
        for(int x=0;x<W;x++) {
            const int i=W*y+x;
            const float type=unit(((reverse?255-raw[i]:raw[i])-14)*.0044f);
            const float dx=std::abs(raw[W*y+std::max(0,x-1)]-raw[W*y+std::min(W-1,x+1)]);
            const float dy=std::abs(raw[above+x]-raw[below+x]);
            const float line=unit((dx+dy-14.f)*.0044f);
            ink[i]=std::min(1.f,density*type+line*(.32f+.46f*(1.f-density)));
            marked+=ink[i]>.12f;
        }
    }
    // Follow a new shape in a few frames and linger across the short blank
    // frames in the music video. Do not restart the shutter on each cut.
    // Solid negative frames in a speed cut carry no new type. Hold the
    // last shaped exposure briefly, then fade if the blank was deliberate.
    whiteout=marked<N/4500 ? whiteout+1:0;
    if(whiteout>0 && whiteout<=7)return;
    for(int i=0;i<N;i++) {
        const float d=ink[i]-wet[i];
        wet[i]+=d*(d>0?(neon?.56f:.41f):.31f);
        dry[i]+=(wet[i]-dry[i])*.145f;
    }
    spread(wet,medium,4);
    spread(dry,pool,25);
}

void print(float t,float bass,float air,bool neon) {
    Row lobe,spectral,arc,groove;
    Column mist,line;
    // Different colours across individual light bars. Movement is continuous
    // through cuts. Musical energy modulates the reflected light, not exposure.
    for(int x=0;x<W;x++) {
        const float u=(x-W*.5f)/H;
        arc[x]=.12f*std::sin(2.38f*u-.33f*t)+.05f*std::cos(5.7f*u+.19f*t);
        lobe[x]=.5f+.5f*std::sin(4.6f*u+.61f*t+.68f*std::sin(.37f*t+u));
        spectral[x]=.5f+.5f*std::sin(8.f*u-.34f*t+2.1f*arc[x]);
        groove[x]=x%4==0?.78f:1.f;
    }
    for(int y=0;y<H;y++) {
        const float v=(y-H*.5f)/H;
        mist[y]=1.f/(1.f+11.f*sqr(v-.055f*std::sin(.36f*t)));
        line[y]=.5f+.5f*std::cos(26.f*v+.74f*t);
    }
    for(int y=0;y<H;y++) {
        const float v=(y-H*.5f)/H;
        for(int x=0;x<W;x++) {
            const int i=y*W+x;
            const float rim=std::max(0.f,wet[i]-medium[i]);
            const float soft=medium[i]*.52f+dry[i]*.48f;
            const float wake=pool[i]*(.60f+.24f*bass)+soft*.15f;
            const float blade=1.f/(1.f+510.f*sqr(v+arc[x]+.22f-.47f*lobe[x]));
            const float body=.80f*wet[i]+.16f*dry[i]+.80f*rim;
            const float shine=blade*(body+soft)*(.45f+.26f*air);
            const float haze=mist[y]*(.32f+.68f*lobe[x])*(.62f+line[y]*.32f);
            float r,g,b;
            if(neon) {
                // Phosphor on black gauze. The horizontal reflections only
                // appear beside marks the source has actually exposed.
                const float mesh=groove[x]*(y%4==0?.77f:1.f);
                const float glass=1.68f*body/(.73f+body)*mesh;
                const float bar=pool[i]*mesh*(.49f+.51f*line[y]);
                const float green=unit(1.43f*spectral[x]*sqr(lobe[x])-.15f);
                const float cyan=unit(sqr(1.f-spectral[x])*1.8f-.54f);
                r=9+38*haze+glass*(239-198*green-169*cyan)+65*wake+64*shine;
                g=4+6*haze+glass*(36+207*green+97*cyan)+bar*74+115*shine;
                b=15+24*haze+glass*(135+91*cyan-90*green)+95*wake+99*shine;
            } else {
                // A narrow cold glint crosses the edge of a brushed letter.
                // The older impression remains in a warm, darker register.
                const float foil=body*(.78f+.18f*line[y]+.08f*lobe[x]);
                const float oxide=std::max(0.f,dry[i]-wet[i])*(.4f+.6f*spectral[x]);
                r=9+13*haze+178*foil+78*oxide+54*shine+15*wake;
                g=11+14*haze+193*foil+26*wake+74*shine;
                b=19+24*haze+198*foil+38*wake+90*shine+12*oxide;
            }
            out[i]={byte(r),byte(g),byte(b)};
        }
    }
}
} // namespace

int main(int argc,char** argv) {
    if((argc!=3 && argc!=4) || (std::strcmp(argv[1],"foil") && std::strcmp(argv[1],"phosphor"))) return 2;
    auto music=std::fopen(argv[2],"rb");
    if(!music)return 3;
    const bool neon=!std::strcmp(argv[1],"phosphor");
    int frames=0;
    for(;;) {
        if(argc==4 && frames%15==0) {
            struct stat info{};
            while(!stat(argv[3],&info) && std::time(nullptr)-info.st_mtime<6)sleep(3);
        }
        size_t n=std::fread(raw.data(),1,N,stdin);
        if(!n && std::feof(stdin))break;
        if(n!=N)return 4;
        std::array<float,2> band{};
        if(std::fread(band.data(),sizeof(float),2,music)!=2)return 5;
        develop(neon);
        print(frames/30.f,unit(band[0]),unit(band[1]),neon);
        if(std::fwrite(out.data(),sizeof(RGB),N,stdout)!=N)return 6;
        ++frames;
    }
    std::fclose(music);
    return frames>0 && !std::fflush(stdout) ? 0:7;
}
