#include <metal_stdlib>
using namespace metal;

// Two scales of the same LED face. The fine lamps carry the type and the
// cabinets carry time-delayed energy from the three bands of the deck.
struct Console {
    float4 size,clock,bands,mix,title,design,dye,focus,nib,swing,relay,bars[32];
};
constexpr sampler lights(coord::normalized,address::clamp_to_zero,filter::linear);

float3 prism(float h) {
    float3 ramp=clamp(abs(fract(h+float3(0,2.f/3.f,1.f/3.f))*6.f-3.f)-1.f,0.f,1.f);
    return .067f+.933f*powr(ramp,float3(1.28f));
}

// Secondary light rigs share the same vocal mask and the last two seconds
// of real low/mid/high energy. No global exposure jump on a kick.
float3 delayed(constant Console &v, float offset) {
    float mark=clamp(offset,0.f,30.995f);
    uint sample=uint(floor(mark));
    return mix(v.bars[sample].xyz,v.bars[sample+1].xyz,fract(mark));
}
float nearLine(float x,float aperture){
    float d=x/aperture;
    return 1.f/(1.f+d*d);
}
float3 tinta(float a,float b,float seed) {
    return mix(prism(a),prism(b),.5f+.5f*sin(seed*6.283185f));
}
float mote(float2 a) {
    float3 h=fract(float3(a.xyx)*float3(.1031f,.1030f,.0973f));
    h+=dot(h,h.yzx+33.33f);
    return fract((h.x+h.y)*h.z);
}
float plume(float2 a){
    float2 p=floor(a),f=fract(a);
    f=f*f*(3.f-2.f*f);
    return mix(mix(mote(p),mote(p+float2(1,0)),f.x),
               mix(mote(p+float2(0,1)),mote(p+1.f),f.x),f.y);
}
// A suspended bank of optical fibres. Each plane of the curtain samples
// a different part of the last two seconds of audio. The film supplies
// the colour and direction of the light, never a full-frame flash.
float3 curtain(constant Console &v,float2 p,float aspect,float2 uv) {
    float cue=smoothstep(.03f,.42f,v.mix.x)*(1.f-smoothstep(.58f,.97f,v.mix.x));
    // The two deck phases are mixed as rotating vectors. A vocal switch
    // can happen on any beat without moving a light to the opposite wing.
    float4 orbit=v.swing;
    float2 aim=(v.focus.xy-.5f)*float2(1.07f,.43f);
    float2 q=p-aim*float2(.73f,.48f);
    float floorY=.316f+.025f*orbit.y;
    float mirror=smoothstep(floorY-.002f,floorY+.003f,q.y);
    float grain=mote(floor(uv*v.size.xy));
    float gloss=(q.y-floorY)*mirror;
    q.y-=2.f*gloss;
    q.x+=gloss*((grain-.5f)*.26f+.050f*sin(uv.y*373.f+orbit.z));
    float action=mix(.18f,v.focus.z,v.dye.w);
    float wave=orbit.x*.14f;
    float roll=cue*(v.mix.w>.5f ? -1.f:1.f);
    float2 air=q*float2(2.8f,3.9f)+float2(.36f,-.21f)*orbit.xy;
    float mist=.48f*plume(air)+.36f*plume(air*2.83f+orbit.zw*.14f)+.16f*plume(air*8.2f);
    float3 lamp=mix(mix(float3(.26f,.57f,1.f),float3(1.f,.27f,.13f),
                          .5f+.5f*orbit.y),v.dye.xyz,v.dye.w);
    float3 opposite=mix(lamp.yzx,1.09f-lamp,.58f);
    float3 glass=mix(float3(.89f,.96f,1.f),lamp,.32f);
    float3 outLight=float3(0);
    float pixel=1.f/max(180.f,v.size.y);
    for(int j=0;j<5;j++) {
        float k=float(j);
        float depth=1.04f+.38f*k;
        float bend=1.53f*k+orbit.z*cos(k)+orbit.w*sin(k)+wave*k;
        float x=q.x*depth+.23f*(orbit.x*cos(k)+orbit.y*sin(k))+q.y*wave;
        x+=.075f*sin(5.f*q.y+bend)*(.45f+.49f*action);
        x+=roll*(.64f*q.y+.25f*sin(q.y*7.14f+bend));
        float cell=x*28.f;
        float column=floor(cell)+.5f;
        float dx=abs(cell-column)/(28.f*depth);
        float s=column/28.f;
        float rand=mote(float2(column,k+11.f));
        float3 bands=delayed(v,abs(s*10.7f+5.2f*sin(bend*.43f))+3.6f*k);
        float arc=sin(s*3.34f+bend)+.31f*cos(s*7.1f-.72f*bend);
        float centerY=(-.11f+arc*(.20f+.06f*bands.z)+.11f*(sin(s*1.7f)*orbit.w-cos(s*1.7f)*orbit.z))/depth;
        float ray=(q.y-centerY)*depth;
        float reach=.072f+.27f*bands.x+.065f*rand+.060f*bands.y;
        float core=nearLine(dx,pixel*.56f+.00039f/depth);
        float veil=nearLine(dx,.0051f/depth);
        float caustic=nearLine(ray,.0035f+pixel*depth);
        float body=nearLine(ray,reach*.77f);
        float trail=nearLine(ray,reach*2.41f);
        float gate=1.f-smoothstep(.46f,1.48f,abs(s));
        float gleam=nearLine(s-.65f*sin(bend*.84f),.10f+bands.z*.21f);
        float intensity=gate*(.37f+.82f*rand+.50f*bands.y+gleam)*exp2(-.49f*k);
        float3 tint=mix(lamp,opposite,smoothstep(-.49f,.77f,s+.26f*sin(bend))*.74f);
        float light=(.88f*core+.12f*veil)*body;
        light+=veil*(.074f+.15f*mist)*trail;
        // The focus trace is brighter where the folded plane is edge-on.
        outLight+=intensity*(tint*light+glass*caustic*(.19f+core*(.46f+bands.z)));
    }
    float horizon=nearLine(q.y-floorY,.009f);
    outLight*=1.f-mirror*(.66f+.29f*grain);
    outLight+=lamp*(.014f+.12f*mist*mist)*nearLine(q.y+.08f,.32f);
    outLight+=glass*horizon*.027f*(.4f+mist);
    float3 result=1.f-exp2(-outLight*(1.08f+.92f*mist));
    return max(float3(0),result+(grain-.5f)*.023f);
}
// Each pendant has eight separately metered sections. Its edge picks up
// the neighbouring pane, like light refracting through cut glass.
float3 paneLight(constant Console &v,constant float4 *cells,int column,float y) {
    float s=clamp(y*8.f-.5f,0.f,7.f);
    int a=int(s);
    int x=clamp(column,0,15);
    float4 raw=mix(cells[x+16*a],cells[x+16*min(7,a+1)],smoothstep(.0f,1.f,fract(s)));
    float l=(float(x)-7.5f)/8.f;
    float3 bands=delayed(v,(.41f*abs(l)+y*.51f)*31.f);
    float colour=.86f+.16f*l+.19f*y+.142f*v.swing.x+v.clock.z;
    float3 fallback=prism(colour)*(.12f+dot(bands,float3(.36f,.39f,.24f)));
    float w=raw.w;
    float3 rgb=raw.xyz/max(.001f,w);
    float high=max(rgb.r,max(rgb.g,rgb.b)),low=min(rgb.r,min(rgb.g,rgb.b));
    // Preserve silver and black instead of turning every night scene blue.
    float3 tint=(rgb-low*.78f)/max(.085f,high-low*.78f);
    float3 rays=(.91f*tint+.09f)*(.09f+1.13f*high);
    return mix(fallback,rays,w);
}

float3 glassWall(constant Console &v,constant float4 *cells,float2 p,float aspect,float2 uv){
    float still=v.clock.w;
    float2 o=mix(v.swing.xy,float2(0.f,1.f),still);
    float2 winch=v.swing.zw*(1.f-still);
    float grain=mote(floor(uv*v.size.xy));
    float push=sin(v.mix.x*3.141593f)*(1.f-still);
    float turn=push*(v.mix.w>.5f ? -1.f:1.f);
    float x=p.x/max(.01f,aspect);
    float wing=abs(x)*2.f;
    float floorY=.252f+.068f*wing*wing+.019f*o.y;
    float mirror=smoothstep(floorY-.002f,floorY+.003f,p.y);
    float depth=max(0.f,p.y-floorY);
    float tide=plume(float2(uv.x*42.f,uv.y*228.f+o.y));
    float y=p.y-2.f*depth+(tide-.5f)*depth*.19f;
    x+=depth*((grain-.5f)*.115f+(tide-.5f)*.12f);
    // At one end of the phrase, the centre lifts into a proscenium.
    // Opposite it, two banks open out like the leaves of a folding screen.
    // Use the blended physical position, never a clock that wraps at a cut.
    float arch=smoothstep(-.1f,.89f,o.y)*(1.f-still);
    float fan=smoothstep(.12f,.84f,-o.y)*(1.f-still);
    float spread=.91f+.25f*fan-.08f*arch;
    float perspective=x*(spread+.12f*x*x+(y+.08f)*(.62f*fan-.48f*arch));
    perspective+=.081f*y*(o.x+turn)+.036f*turn;
    float address=8.f+16.f*perspective;
    int col=int(floor(address));
    float rib=fract(address)-.5f;
    float gate=mote(float2(col+93,6.17f));
    float edge=abs(float(col)-7.5f)*.125f;
    float3 head=delayed(v,abs(float(col)-7.5f)*2.81f);
    float rise=.065f*sin(o.x*2.6f+float(col)*.76f)+.038f*gate;
    float shoulder=saturate(1.f-edge*edge);
    float bottom=floorY-.014f-(1.f-arch)*(.053f+.042f*winch.x);
    bottom-=arch*.29f*shoulder*shoulder+fan*.128f*edge*edge;
    float top=-.408f+rise+(.05f*head.y+.062f*winch.y)*(1.f-still);
    top+=.076f*fan*shoulder+.135f*push*(.5f+.5f*sin(float(col)*.8f));
    top=min(top,bottom-.143f);
    float z=saturate((y-top)/(bottom-top));
    float envelope=smoothstep(top-.006f,top+.003f,y)*(1.f-smoothstep(bottom-.003f,bottom+.006f,y));
    envelope*=1.f-smoothstep(7.98f,8.28f,abs(address-8.f));
    float blade=sin(2.45f*o.x+gate+float(col)*.51f-4.1f*turn);
    float span=.314f+.127f*blade;
    float wall=envelope*(1.f-smoothstep(span,span+.016f,abs(rib)));
    float3 tint=paneLight(v,cells,col,z);
    float3 side=paneLight(v,cells,col+(rib>0.f ? 1:-1),z);
    float3 spectral=mix(tint,side,.3f*abs(rib));
    float seam=nearLine(abs(rib)-span+.012f,.014f);
    float facet=fract((rib+.5f)*11.f);
    float filament=nearLine(facet-.52f,.075f);
    float lens=.14f+.45f*filament+.39f*nearLine(rib-.16f*blade,.104f);
    float motor=.41f+.17f*o.y+.25f*sin(.42f*float(col)+o.x);
    float flare=nearLine(z-motor,.11f+.06f*head.z);
    float3 light=spectral*wall*lens*(.45f+flare+.45f*head.x);
    light+=mix(spectral,float3(1),.34f)*seam*envelope*(.17f+.92f*flare);
    float sheen=nearLine(y-bottom,.009f)+.7f*nearLine(y-top,.006f);
    light+=sheen*wall*(tint+.35f)*(.65f+.84f*head.z);
    // Recessed up-light and a bank of slowly raking spots. Their cones
    // scatter through the haze behind the panes, never across the room.
    float2 wind=p*float2(3.42f,2.63f)+float2(o.y,-o.x)*.64f;
    float gas=plume(wind+plume(1.76f*wind)*1.21f);
    float air=.055f+.48f*gas*gas;
    float3 fog=(tint+side)*air*(.25f+.27f*flare);
    for(int k=0;k<4;++k) {
        float anchor=(float(k)-1.5f)*.241f;
        float path=floorY-y;
        float u=anchor+path*(.23f*sin(2.72f*o.y+float(k)*1.37f)+turn*.51f-.61f*anchor);
        float beam=nearLine(x-u,.0031f+.037f*path);
        float3 lamp=paneLight(v,cells,k*4+1,.84f);
        float scatter=beam+.23f*nearLine(x-u,.017f+.12f*path);
        float spark=nearLine(x-u,.0034f)*nearLine(path,.007f);
        fog+=(.2f+lamp)*(air*scatter*(1.83f-path)*(.68f+head.y)+spark*1.28f);
    }
    float wet=nearLine(y-floorY,.013f+.035f*tide);
    fog+=wet*tint*nearLine(rib,.23f)*(.13f+.37f*head.z);
    light+=fog*(1.f-.55f*wall);
    light*=1.f-mirror*(.62f+.26f*tide);
    light+=tint*.024f*mirror;
    return (1.f-exp2(-light*1.87f))*(1.f-.08f*still)+.015f*grain;
}
float3 rig(int take,constant Console &v,float2 p,float aspect,float3 matrix,
           float lamp,float edge,float tint,float3 level,float2 uv,constant float4 *cells) {
    if(take<2)return matrix;
    if(take==5)return curtain(v,p,aspect,uv);
    if(take==6)return glassWall(v,cells,p,aspect,uv);
    float beat=v.clock.x;
    float theta=beat*.125f+v.clock.z*6.283185f;
    float phrase=.5f-.5f*cos(.19634954f*beat);
    float handoff=sin(v.mix.x*3.14159265f);
    float roll=(v.mix.w>.5f ? -1.f:1.f)*handoff;
    float2 q=p;
    q.x+=roll*.18f*sin(p.y*4.2f-theta*.81f);
    float aperture=.96f/max(180.f,v.size.y);
    float3 c=0;
    // Low-frequency moving air and fine, stable particles are shared by
    // the two sources, so their shafts occupy the same volume.
    float2 air=q*3.85f+float2(theta*.39f,-.14f*theta);
    float mass=plume(air)*.54f+plume(air*2.91f+theta*.38f)*.3f+plume(air*9.7f)*.16f;
    float gas=.39f+1.28f*mass;
    float texture=mote(floor(uv*v.size.xy))-.5f;
    if(take==2) {
        // A ribbon of fine reflected filaments. Successive points on the
        // line see successively older sounds as the wave travels outward.
        float y=q.y;
        float x=q.x;
        float shift=.135f*cos(theta*.61f);
        float delay=abs(x+shift)*22.f;
        float3 a=delayed(v,delay);
        float3 b=delayed(v,delay+3.f);
        float tremor=(a.z-b.z)*.031f+sin(x*13.f+theta)*.007f;
        float3 cold=tinta(.50f,.69f,tint);
        float3 warm=tinta(.023f,.095f,tint+.13f);
        float strand=0.f, haze=0.f, previousY=0.f;
        for(int i=0;i<9;i++){
            float s=(float(i)-4.f)*.25f;
            float f1=sin(x*3.9f+theta*1.68f+s*(.46f+.72f*phrase));
            float f2=sin(x*7.1f-theta*1.43f+.34f*s*s);
            float bend=x*.094f*sin(theta*.82f)+tremor;
            float wave=f1*(.108f+.19f*a.x)+f2*(.052f+.072f*b.y)+bend+.048f*s;
            float dist=y-wave;
            if(i>0){
                float width=max(.0007f,abs(wave-previousY));
                float ribbon=(y-min(wave,previousY))/width;
                float threads=.5f+.5f*cos(25.13274f*ribbon+x*.4f);
                float fade=smoothstep(0.f,.09f,ribbon)*(1.f-smoothstep(.91f,1.f,ribbon));
                float spec=powr(.5f+.5f*cos(x*4.3f+theta*2.3f-.35f*s),5.f);
                c+=mix(cold,warm,abs(s))*(.061f+.16f*spec+.058f*threads)*fade*(.58f+gas*.58f);
            }
            previousY=wave;
            float pulse=.22f+.55f*a.y+.33f*a.z+.15f*sin(theta+2.f*x+.3f*s);
            float width=aperture*(.58f+a.z*.65f)+.00052f;
            float core=nearLine(dist,width);
            float bloom=nearLine(dist,.012f+width*2.f);
            float spill=nearLine(dist,.046f);
            float3 hue=mix(cold,warm,smoothstep(.24f,.92f,abs(s)+tremor));
            float specular=powr(.5f+.5f*cos(theta*1.92f-x*6.f+s*.17f),6.f);
            c+=(hue*(1.12f*core+.22f*bloom+.046f*spill)+.46f*core*specular)*pulse;
            strand+=core;haze+=spill;
        }
        c+=cold*haze*.016f*gas+.11f*strand;
        c*=.84f+.24f*lamp;
    } else if(take==3) {
        // Opposed arrays of lasers in haze. The two vanishing points move
        // along a truss. Their tilt and displacement are independent.
        float base=.46f+.12f*sin(theta*.94f);
        float3 beam=tinta(.51f,.63f,tint+.37f);
        float3 bounce=tinta(.965f,.061f,tint);
        float fog=.54f+.21f*sin(q.x*9.f+q.y*6.f+theta)+.14f*cos(q.x*25.f-q.y*19.f-theta*.73f);
        for(int pass=0;pass<2;pass++){
            float side=pass==0 ? -1.f:1.f;
            float2 origin=float2(side*(base+.045f*cos(theta+side)),.376f+.065f*sin(theta*.52f+side));
            float2 d=origin-q;
            float range=max(.008f,length(d));
            float a=atan2(d.x*side,d.y);
            float3 response=delayed(v,float(pass)*5.f+3.f*abs(q.x));
            float sweep=.48f+.55f*sin(theta*1.36f+side*.54f)+.15f*cos(beat*.39f+side);
            float opening=.49f+.24f*phrase+.27f*response.x;
            float angular=(a-sweep)/opening;
            float blades=angular*6.f;
            float beamDistance=abs(blades-round(blades))*opening*range/6.f;
            float envelope=1.f-smoothstep(.79f,1.09f,abs(angular));
            float shutter=smoothstep(-.15f,.6f,sin(round(blades)*1.3f+theta*1.1f+side));
            float power=(.15f+.6f*response.y+.38f*response.z)*(.35f+.65f*shutter);
            float line=nearLine(beamDistance,.00056f+aperture*.69f);
            float smoke=nearLine(beamDistance,.0065f+.003f*response.y);
            float3 hue=pass==0 ? beam:bounce;
            float falloff=1.f/(1.f+range*1.33f);
            c+=(hue*(2.37f*line+.48f*smoke+.155f*gas)+.2f*line)*power*envelope*falloff*(.45f+fog)*gas;
            c+=(hue*.88f+.29f)*nearLine(range,.008f)*1.6f+hue*nearLine(range,.073f)*.23f;
            float veil=exp2(-4.f*angular*angular);
            float curtain=.5f+.5f*cos(9.f*blades+theta*.73f);
            c+=hue*gas*falloff*veil*(.049f+.042f*curtain+.062f*response.x);
            c+=hue*nearLine(d.y,.002f)*nearLine(d.x,.087f)*.6f;
            // A subtle reflection below the fixtures gives the stage depth.
            c+=hue*nearLine(d.x,.037f)*.115f*smoothstep(.37f,.51f,q.y);
        }
        c+=.029f*beam*(1.f-smoothstep(.08f,.62f,abs(q.y+.12f)))*fog;
        c*=.92f+.13f*lamp;
    } else {
        // Side-lit, nested shutters. Perspective draws separate radial
        // voice, percussion and bass traces from a long exposure.
        float2 origin=float2(.154f*sin(theta*.93f),.074f*cos(theta*.6f));
        float2 d=q-origin;
        float r=length(d);
        float angle=atan2(d.y,d.x);
        float3 amber=tinta(.013f,.12f,tint+.41f);
        float3 moon=tinta(.53f,.64f,tint);
        float3 response=delayed(v,abs(angle)*4.f+9.f*r);
        float caustic=plume(float2(r*42.f,angle*6.f+theta));
        float orbit=angle+.8f*theta;
        float corona=powr(.5f+.5f*sin(orbit*27.f+5.f*sin(angle*4.f-theta*.42f)+r*8.f),3.f);
        float ellipse=length(float2(d.x,d.y*1.45f+d.x*.25f));
        float ribbon=nearLine(ellipse-.44f-.05f*sin(orbit*2.f),.047f);
        c+=moon*ribbon*gas*(.052f+.15f*caustic)*(.45f+.6f*response.x);
        c+=amber*(.063f+.09f*corona)*gas*nearLine(r-.256f,.18f);
        float center=.156f+.027f*sin(theta*.7f);
        float rim=nearLine(r-center,.0014f+aperture);
        float occult=smoothstep(center-.009f,center+.003f,r);
        for(int i=0;i<5;i++) {
            float t=float(i);
            float speed=i%2==0 ? 1.f:-1.f;
            float a=angle+theta*speed*(.51f+t*.12f);
            float3 band=delayed(v,t*4.7f+abs(sin(angle*2.f))*.95f);
            float radius=center+.031f+t*.063f+.022f*sin(3.f*a+theta+t)+.022f*band.x;
            float dr=r-radius;
            float arc=.5f+.5f*sin(a*(3.f+float(i%2)*2.f)+t);
            float split=smoothstep(.42f,.54f,arc);
            float slat=powr(.5f+.5f*cos(angle*(90.f+12.f*t)-theta*speed*2.f),3.f);
            float3 tone=mix(amber,moon,smoothstep(.05f,3.9f,t));
            float core=nearLine(dr,.0017f+aperture*.55f);
            float layer=nearLine(dr,.011f+.014f*band.y);
            c+=tone*(.24f+.79f*band.z+.34f*band.x)*split*(1.35f*core+layer*(.12f+.56f*slat));
        }
        float glint=powr(.5f+.5f*cos(angle-theta*1.3f),18.f);
        c=c*occult+mix(amber,float3(1,.87f,.70f),glint)*(.81f*rim+.22f*nearLine(r-center,.042f)*occult)*(.43f+1.25f*glint);
        c+=moon*(.096f+.13f*response.y)*nearLine(r-center,.31f)*occult;
        c*=.77f+.31f*lamp;
    }
    float3 bias=float3(.008f,.009f,.015f);
    c*=1.05f+.42f*mass+.067f*texture;
    c+=float3(.008f,.013f,.023f)*gas*(.78f+texture*.42f);
    return bias+1.f-exp2(-max(c,0.f)*2.19f);
}

kernel void diode(constant Console &v [[buffer(0)]],
                  device uchar4 *frame [[buffer(1)]],
                  constant float4 *cells [[buffer(2)]],
                  texture2d<float> letters [[texture(0)]],
                  uint2 xy [[thread_position_in_grid]]) {
    float2 size=v.size.xy;
    float aspect=size.x/size.y;
    float2 uv=(float2(xy)+.5f)/size;
    float2 p=(uv-.5f)*float2(aspect,1);
    float beat=v.clock.x, seed=v.clock.z;
    float still=v.clock.w, low=v.bands.x, mid=v.bands.y, high=v.bands.z;
    // A dot must remain larger than two pixels, even on small previews.
    float rows=clamp(8.f*floor(size.y/32.f+.5f),64.f,144.f);
    float2 matrix=p*rows;
    float2 center=(floor(matrix)+.5f)/rows;
    float2 d=fract(matrix)-.5f;
    float2 panel=floor(matrix/8.f);
    float2 q=(panel+.5f)*8.f/rows;
    float2 seam=abs(fract(matrix/8.f)-.5f);
    float radius=length(d);
    float lamp=(1.f-smoothstep(.24f,.54f,radius))*.77f+.23f*exp2(-radius*radius*3.f);
    float edge=1.f-smoothstep(.416f,.507f,max(seam.x,seam.y));
    float phase=beat*.21f+seed*6.283185f;
    float change=sin(v.mix.x*3.141593f);
    float direction=v.mix.w<.5f ? 1.f:-1.f;
    float dist=length(q-float2(.16f*sin(phase),.13f*cos(phase*.6f)));
    float travel=(q.x+.78f)*12.3f;
    float across=clamp(travel,0.f,30.99f);
    uint col=uint(floor(across));
    float3 prev=mix(v.bars[col].rgb,v.bars[col+1].rgb,fract(across));
    float spread=clamp(dist*25.f,0.f,30.99f);
    uint ring=uint(floor(spread));
    float3 echo=mix(v.bars[ring].rgb,v.bars[ring+1].rgb,fract(spread));
    float3 level=mix(prev,echo,.44f+.39f*sin(phase*.39f));
    float channel=fract(dot(panel,float2(.31f,.19f))+.3f*seed);
    float weight=dot(level,float3(.39f,.36f,.25f));
    float wave=sin(q.x*5.7f+phase*1.83f)*(.10f+.14f*level.x);
    wave+=cos(phase*.74f-q.x*8.28f)*(.074f+.12f*level.z);
    float point=1.f-smoothstep(.045f,.12f+weight*.44f,abs(q.y+wave));
    float drop=1.f-smoothstep(.032f,.23f,abs(dist-.16f-.44f*echo.x));
    float pulse=.5f+.5f*cos(q.x*6.8f+q.y*9.31f+phase*1.6f);
    float accent=1.f-smoothstep(.02f,.12f,abs(q.x-direction*(v.mix.x-.5f)*2.15f-.14f*sin(q.y*8.1f+v.mix.z)));
    // There is no global strobe. Cabinet light follows the trail of the
    // music, with a sweep through the room on an actual deck handoff.
    float field=mix(point,drop,.5f+.5f*sin(phase*.27f-seed*2.f));
    float response=clamp(.25f+weight*1.07f+.13f*high,.26f,1.f);
    float fill=.5f+.5f*cos(6.5f*q.x+4.1f*q.y-phase*.77f+2.4f*sin(q.y*5.36f+phase));
    float value=(.065f+field*1.21f+pulse*.18f+fill*fill*.51f)*response;
    float openGate=smoothstep(channel*.21f,channel*.21f+.13f,value);
    value=mix(value,value*openGate,.71f)+accent*change*.46f;
    value*=.82f+.18f*edge;
    float drifting=seed*.26f+.035f*beat+.27f*q.x+.19f*q.y+.087f*sin(phase-q.y*4.35f);
    float hue=.865f+drifting+.24f*change*direction+v.mix.y*.12f;
    float3 light=prism(hue);
    float radiance=1.f-exp2(-value*2.54f);
    float3 cabinets=light*radiance*(.41f+.84f*lamp)*(.24f+.76f*edge);
    int look=int(v.design.x+.5f),prior=int(v.design.y+.5f);
    float begin=smoothstep(.0f,2.25f,fmod(max(beat,0.f),64.f));
    int bridge=int(v.relay.x+.5f);
    float cover=v.relay.y;
    float3 current=rig(cover>=1.f ? bridge:look,v,p,aspect,cabinets,lamp,edge,v.design.w,level,uv,cells);
    if(begin<1.f && prior!=look && cover<1.f) {
        float3 before=rig(prior,v,p,aspect,cabinets,lamp,edge,v.design.z,level,uv,cells);
        current=mix(before,current,begin);
    }
    if(v.size.z>0.f && v.dye.w>0.f && cover<1.f) {
        // Pull the colours of the fixtures towards the highlights in the
        // current shot. Preserve both text contrast and musical dynamics.
        if(look<5) {
            float lum=max(current.r,max(current.g,current.b));
            float3 reflected=mix(v.dye.xyz,float3(.95f,.97f,1.f),.19f);
            float strength=v.dye.w*(look==1 ? .43f:.57f);
            current=mix(current,lum*reflected,strength);
        }
    }
    if(cover>0.f && cover<1.f && look!=bridge)
        current=mix(current,rig(bridge,v,p,aspect,cabinets,lamp,edge,v.design.w,level,uv,cells),cover);
    cabinets=current;
    float fade=v.title.z;
    float3 dark=float3(.009f,.007f,.018f);
    float3 image=dark+cabinets*mix(look>=5 ? .86f:1.06f,.86f,cover);
    if(v.title.x>0.f && v.relay.z>=4.f) {
        // Project the original, shaped lettering onto the suspended light.
        // One slanted glint reads across the current word. Its position
        // comes from the vocal clock and the actual typeset bounds.
        float2 fit=float2(.5625f,1.f)*max(1.f,1.74f/aspect);
        float2 f=p*fit+.5f;
        float beginWord=v.nib.x-.008f,endWord=v.nib.y+.008f;
        float midWord=(v.nib.z+v.nib.w)*.5f;
        float z=f.x+.112f*(f.y-midWord);
        float nib=mix(beginWord-.026f,endWord+.026f,v.title.y);
        float same=smoothstep(v.nib.z-.026f,v.nib.z,f.y)*(1.f-smoothstep(v.nib.w,v.nib.w+.026f,f.y));
        float advance=1.f-smoothstep(nib-.007f,nib+.007f,z);
        float read=mix(1.f-step(midWord,f.y),advance,same);
        float glint=nearLine(z-nib,.011f)*same;
        float mark=letters.sample(lights,f).r;
        float halo=0.f;
        for(int j=0;j<6;j++) {
            float a=1.04719755f*j;
            float2 k=float2(cos(a),sin(a))*fit*.0058f;
            halo+=letters.sample(lights,f+k).r/6.f;
        }
        float3 crest=mix(float3(1.f,.72f,.46f),v.dye.rgb,.72f*v.dye.w);
        float3 stock=mix(crest*.42f+.49f,float3(1.f,.965f,.88f),read);
        float3 word=stock*(.74f+.26f*read)+glint*(crest+.15f);
        // Keep the room at a steady exposure as lines come and go. Dim
        // only the light directly behind the pen stroke.
        float3 base=dark+cabinets*(.86f-.51f*halo);
        base+=halo*crest*(.12f+.18f*read+.58f*glint);
        image=mix(image,mix(base,word,mark),fade);
    } else if(v.title.x>0.f) {
        // Read a quantized glyph and leave a faint spill in the adjacent
        // lamps. The mask keeps the same word edges through every syllable.
        float2 fit=float2(.5625f,1.f)*max(1.f,1.74f/aspect);
        float2 f=center*fit+.5f;
        float2 delta=fit/rows;
        float code=letters.sample(lights,f).r*4.f;
        float number=round(code);
        float lit=smoothstep(.24f,.72f,code);
        float active=1.f-step(.45f,abs(number-v.title.x));
        float awaiting=step(v.title.x+.45f,number);
        float gain=.79f+.18f*active*v.title.y-.40f*awaiting;
        float colour=.87f+.097f*sin(.094f*beat+seed*4.f)-.145f*center.x+.061f*center.y;
        float3 type=prism(colour+.027f*v.title.y);
        if(look==2)type=mix(float3(.64f,.81f,1.f),float3(.98f,.85f,.64f),smoothstep(-.33f,.65f,center.x));
        if(look==3)type=mix(float3(.97f,.49f,.38f),float3(.90f,.97f,1.f),.58f+.29f*center.x);
        if(look==4)type=mix(float3(1.f,.56f,.15f),float3(1.f,.92f,.62f),smoothstep(-.5f,.42f,-center.y));
        type=mix(type,.63f*v.dye.xyz+.37f,v.dye.w*(.42f+.28f*active));
        type=mix(type,float3(1.f,.91f,.89f),.125f+.27f*active*v.title.y);
        float bleed=0;
        for (int j=0;j<6;j++) {
            float a=1.04719755f*j;
            float2 k=delta*float2(cos(a),sin(a))*1.66f;
            bleed+=smoothstep(.03f,.18f,letters.sample(lights,f+k).r)/6.f;
        }
        // Voice gets the negative space. Lamps bleed through the last
        // syllable and fill the next rest using the same physical grid.
        float depth=.047f+.054f*mid+.038f*high+.12f*change;
        if(look!=1)depth=.52f+.16f*high+.21f*change;
        float3 base=dark+cabinets*depth+bleed*type*.15f;
        float3 word=type*(.28f+.89f*lamp)*gain*(.96f+.04f*edge)+bleed*type*.17f;
        image=mix(image,mix(base,word,lit),fade);
    }
    float falloff=1.f-.24f*smoothstep(.18f,1.12f,length(p));
    image=mix(image,image*.76f,still);
    // Only a directed break needs the aperture. The second window and the
    // uninterrupted LED show both keep the original opaque output.
    float coverage=1.f;
    if(v.size.w<1.f){
        float amount=v.size.w;
        float2 aim=mix(float2(.5f),clamp(v.focus.xy,.18f,.82f),.73f*v.dye.w);
        float2 offset=(uv-aim)*float2(aspect,1.f);
        float drift=sin(phase*.46f+seed*6.28f);
        float order=.5f;
        float width=.16f;
        if(look==1){
            // Let complete cabinets take the picture, in bands from the wings.
            float row=sin(panel.y*.75f+phase*.4f);
            order=1.f-abs(2.f*q.x/aspect)+.13f*row-.1f*prev.y;
            width=.14f;
        } else if(look==2){
            // Thread through the negative space around the singer's shoulder.
            float y=uv.y+.095f*sin(5.f*offset.x+phase)+.027f*sin(17.f*p.x+phase*.6f);
            order=mix(y,1.f-y,step(.5f,seed))+.046f*prev.z;
        } else if(look==3){
            // Two banks of light open into the actual fan of the gantry.
            float angle=atan2(abs(p.x)-.36f*aspect,max(.025f,1.02f-uv.y));
            order=.46f+.3f*angle+.16f*uv.y+.047f*sin(18.f*angle+phase);
            width=.12f;
        } else if(look==4){
            // Hold the focal point until the iris closes.
            order=1.f-length(offset)*1.23f+.06f*sin(9.f*offset.x+phase*.5f);
            width=.19f;
        } else if(look==6){
            // Open the wall as adjacent columns, first at the bright centre.
            float column=floor(16.f*uv.x)+.5f;
            order=abs(column-8.f)*.116f+.09f*uv.y+.047f*prev.y;
            width=.13f;
        } else {
            // The fall of the fibres follows the last two seconds of audio.
            float hem=.076f*sin(9.f*p.x+drift)+.052f*sin(21.f*p.x+seed*5.f);
            order=uv.y+hem+.08f*(prev.x-prev.z)+.027f*sin(161.f*center.x);
        }
        float boundary=.21f+.58f*saturate(order);
        float reveal=smoothstep(boundary-width,boundary+width,amount);
        coverage=mix(amount,reveal,.84f);
        float glow=4.f*reveal*(1.f-reveal);
        image+=glow*(.035f+.12f*lamp)*mix(float3(.88f,.77f,.61f),v.dye.rgb,v.dye.w);
    }
    float3 premult=saturate(image.bgr*falloff)*coverage;
    frame[xy.y*uint(size.x)+xy.x]=uchar4(float4(premult,coverage)*255.f+.5f);
}
