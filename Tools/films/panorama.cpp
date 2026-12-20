// Offline rectilinear projection. The source is a decoded, moving sphere.
// Work in the camera basis so a shot can cross the 180-degree meridian.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <ctime>
#include <sys/stat.h>
#include <vector>

namespace {
constexpr int W=1792,H=896,OUT=960,HEIGHT=540,STEP=10;
constexpr float rad=3.14159265359f/180.f;
struct XY { float x,y; };
struct Pose { float yaw,pitch,fov; };

bool onAir(const char* marker) {
    struct stat info{};
    return !stat(marker,&info) && std::time(nullptr)-info.st_mtime<7;
}
float wrap(float x) {return x-W*std::floor(x/W);}
float nearest(float x,float center) {return x-W*std::round((x-center)/W);}
bool render(Pose pose,const unsigned char *input,unsigned char *out) {
    if (!(std::abs(pose.yaw)<720 && std::abs(pose.pitch)<40 && pose.fov>45 && pose.fov<127)) return false;
    const float sy=std::sin(rad*pose.yaw),cy=std::cos(rad*pose.yaw);
    const float sp=std::sin(rad*pose.pitch),cp=std::cos(rad*pose.pitch);
    const float lens=2*std::tan(.5f*rad*pose.fov)/OUT;
    // Project the vertices of a fine mesh once, then interpolate within a
    // cell. At this resolution the mesh is smaller than one source pixel.
    XY mesh[HEIGHT/STEP+1][OUT/STEP+1];
    for(int j=0;j<=HEIGHT/STEP;j++) for(int i=0;i<=OUT/STEP;i++) {
        float x=(STEP*i+.5f-OUT*.5f)*lens, y=(HEIGHT*.5f-STEP*j-.5f)*lens;
        float z=cp-sp*y, up=sp+cp*y;
        float lon=std::atan2(cy*x+sy*z,cy*z-sy*x), lat=std::atan2(up,std::sqrt(z*z+x*x));
        mesh[j][i]={W*(.5f+lon/(360.f*rad))-.5f,H*(.5f-lat/(180.f*rad))-.5f};
    }
    for(int y=0;y<HEIGHT;y++) for(int x=0;x<OUT;x+=STEP) {
        const int j=y/STEP,i=x/STEP;
        float v=(y%STEP)/float(STEP);
        XY a=mesh[j][i],b=mesh[j][i+1],c=mesh[j+1][i],d=mesh[j+1][i+1];
        float px=a.x+v*(nearest(c.x,a.x)-a.x),py=a.y+v*(c.y-a.y);
        float dx=(nearest(b.x,px)*(1-v)+nearest(d.x,px)*v-px)/STEP;
        float dy=(b.y*(1-v)+d.y*v-py)/STEP;
        for(int n=0;n<STEP;n++,px+=dx,py+=dy) {
            float sx=std::min(float(W)-.0002f,std::max(0.f,wrap(px)));
            float ty=std::min(float(H-1)-.0002f,std::max(0.f,py));
            int u=int(sx),t=int(ty),next=(u+1)%W;
            float fx=sx-u,fy=ty-t;
            const auto *first=input+3*(t*W+u),*second=input+3*(t*W+next);
            for(int k=0;k<3;k++) {
                float l=first[k]+fx*(second[k]-first[k]);
                float h=first[k+3*W]+fx*(second[k+3*W]-first[k+3*W]);
                *out++=static_cast<unsigned char>(l+fy*(h-l)+.5f);
            }
        }
    }
    return true;
}
}
int main(int argc,char** argv) {
    if (argc!=3) return 2;
    FILE* path=std::fopen(argv[1],"rb");
    if(!path) return 3;
    std::vector<unsigned char> frame(W*H*3),print(OUT*HEIGHT*3);
    Pose p{};
    int count=0;
    while(true){
        if(count%6==0 && onAir(argv[2])) {std::fprintf(stderr,"Pausing for live audio\n");return 4;}
        auto received=std::fread(frame.data(),1,frame.size(),stdin);
        if(!received && std::feof(stdin)) break;
        if(received!=frame.size() || !std::fread(&p,sizeof(p),1,path) ||
           !render(p,frame.data(),print.data()) ||
           std::fwrite(print.data(),1,print.size(),stdout)!=print.size()) return 5;
        count++;
    }
    return count>0 && !std::fflush(stdout) ? 0:6;
}
