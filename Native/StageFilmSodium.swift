extension StageFilm {
    static let sodium = """
    // Closest approach between a camera ray and the finite shaft cast by a
    // moving head. Position along the beam controls divergence and falloff.
    float stageShaft(float3 ro,float3 rd,float end,float3 base,float3 aim){
        float3 r=ro-base;
        float a=dot(rd,aim),b=dot(r,rd);
        float t=(dot(r,aim)-b*a)/max(.002f,dot(aim,aim)-a*a);
        float d=t*a-b;
        if(t<-.05f || t>1.15f || d<0.0f || d>end+1.25f) return 0.0f;
        float3 v=r+d*rd-t*aim;
        float w=.20f+.87f*t;
        float profile=dot(v,v)/(w*w);
        float cone=exp2(-1.95f*profile)+.18f*exp2(-.27f*profile);
        float edge=smoothstep(-.04f,.018f,t)*(1.0f-smoothstep(.88f,1.13f,t));
        return cone*edge*smoothstep(0.0f,1.25f+w,d)*smoothstep(-w,w,end-d)*exp(-.051f*d)/(1.0f+4.5f*t);
    }

    float3 stageBeams(float3 ro,float3 rd,float distance,constant Drive &u){
        float3 shafts=0;
        const float bay=5.75f;
        float first=floor(ro.z/bay)-1;
        float cycles=tau*u.beat/8.0f;
        for(int n=0;n<17;n++) {
            float k=first+float(n);
            if(k*bay>ro.z+rd.z*distance+5.4f) break;
            float wag=sin(u.t*.54f+.59f*k);
            float depth=3.4f*sin(k*2.67f+u.t*.76f);
            float chase=pow(.5f+.5f*cos(cycles-.88f*k),4.0f);
            float power=.12f+chase*(1.65f+u.low+u.hit*1.6f);
            float3 fixture=float3(5.83f,7.19f,k*bay);
            float3 tilt=float3(-6.42f-5.74f*wag,-7.19f,depth);
            float a=stageShaft(ro,rd,distance,fixture,tilt);
            fixture.x=-fixture.x;
            tilt.x=6.54f+4.78f*wag+1.13f*cos(k+u.t*.94f);
            tilt.z=-depth;
            float b=stageShaft(ro,rd,distance,fixture,tilt);
            shafts+=power*(a*float3(1,.32f,.043f)+b*float3(1,.41f,.056f));
        }
        return shafts;
    }
    kernel void sodiumHall(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
    // The puddles trace a second view of the same steelwork. Shafts accumulate
    // through the visible bays and stop at the first opaque truss, wall or cable.
        float t=u.t;
        float3 eye=float3(1.22f*sin(t*.237f),1.32f+.30f*sin(t*.287f),t*1.42f);
        float3 dir=ray(uv,float3(-eye.x*.034f+.046f*sin(t*.34f),.103f+.047f*cos(t*.18f),1),
                       .92f+.056f*sin(t*.257f)-.012f*u.hit,.032f*sin(t*.32f));
        float3 ro=eye,rd=dir;
        const float3 warm=float3(1,.274f,.052f), sky=float3(.38f,.63f,.77f);
        const float bay=5.75f;
        const float wall=9.1f;
        const float roof=10.3f;
        float distance=74.0f;
        float floorAt=0.0f,wet=0.0f;
        float3 concrete=0.0f;
        if(dir.y*distance < -ro.y) {
            float d=-ro.y/dir.y;
            float3 at=ro+dir*d;
            if(abs(at.x)<wall-.015f) {
                floorAt=d;
                // Primary occlusion before the floor reflection begins.
                if(abs(at.x)>6.09f) {
                    for(float k=floor(ro.z/bay)+1.0f;k*bay<at.z;k+=1.0f){
                        float x=abs(ro.x+(k*bay-ro.z)*dir.x/dir.z);
                        if(abs(x-6.35f)<.24f || x>8.58f){floorAt=0;break;}
                    }
                }
            }
        }
        if(floorAt>0.0f) {
            ro+=floorAt*dir;
            float2 xz=ro.xz;
            float4 grain=f.noise(xz*float2(9,48));
            float4 ripple=f.noise(xz*float2(2,12)+grain.xy*.5f);
            float water=f.cloud(xz*float2(.65f,1.15f)+ripple.gb*.08f);
            wet=smoothstep(.32f,.61f,water);
            float scatter=(1.0f-smoothstep(2.0f,38.0f,floorAt));
            float2 n=(grain.rg-.5f)*.072f*scatter+(ripple.ba-.5f)*.058f;
            n+=.014f*(f.noise(xz*.8f).xy-.5f);
            n*=mix(1.45f,.20f,wet);
            float3 normal=normalize(float3(n.x,1,n.y));
            rd=reflect(dir,normal);
            rd.y=max(.001f,rd.y);
            float fresnel=pow(1.0f+dir.y,3.0f);
            float pore=f.raw(xz*62);
            float2 seam=abs(fract(xz/float2(3.5f,bay))-.5f);
            float crack=.3f+.7f*smoothstep(.001f,.0045f,min(seam.x,seam.y));
            float pool=exp(-sq((abs(xz.x)-3.4f)*1.1f))*(.3f+smoothstep(.14f,.20f,seam.y));
            concrete=crack*(.17f+.83f*pore)*(.7f+.7f*grain.g)*(1.0f-.7f*wet)*
                     (warm*(.007f+.11f*pool)+sky*.008f);
            float rail=abs(abs(xz.x)-3.85f);
            float slots=abs(fract(xz.y*4.0f)-.5f);
            if(rail<.13f){
                concrete*=.17f;
                if(rail<.083f && slots>.08f) concrete+=sky*.027f;
                if(rail>.098f && rail<.118f) concrete+=warm*(.06f+.82f*pow(saturate(.5f+.5f*sin(1.5f*u.beat-xz.y)),3.0f));
                crack=.08f;
            }
            wet=((.06f+.55f*wet)*(.8f-.6f*fresnel)+.86f*fresnel)*crack;
            distance-=floorAt;
        }
        float3 surface=0;
        // The far end is a backlit loading door in smoke.
        float3 end=ro+rd*distance;
        float2 gates=abs(float2(end.x,end.y-3.1f));
        float shutter=1.7f+1.25f*cos(t*.73f)+u.low+u.hit*.45f;
        float door=(1.0f-smoothstep(3.0f,3.2f,gates.x))*(1.0f-smoothstep(shutter,shutter+.12f,gates.y));
        float shutters=.31f+.69f*smoothstep(.08f,.14f,abs(fract((end.y-t*.18f)*.98f)-.5f));
        float2 bands=abs(gates-float2(3.48f,3.74f));
        surface=warm*.12f+door*float3(8.5f,4.5f,1.5f)*(1+u.low*1.8f+3.0f*u.hit)*shutters;
        if(bands.x<.12f && gates.y<3.7f) surface+=4.0f*warm;
        float3 lamp=warm*(.32f+u.mid*.59f+u.hit*.61f);
        float tw=(copysign(wall,rd.x)-ro.x)/(rd.x+.00001f);
        if(tw>0 && tw<distance){
            distance=tw;
            float3 p=ro+rd*tw;
            float z=abs(fract(p.z/bay)-.5f);
            float2 ru=p.zy*float2(.38f,.61f);
            float rust=f.cloud(ru);
            float ribs=fract(p.z*3.67f);
            surface=(.11f+.86f*rust)*(.001f+.013f*smoothstep(.58f,.66f,ribs))*(sky+warm);
            if(p.y>5.45f && p.y<9.68f && z<.385f) {
                float grid=min(abs(fract(p.y*1.16f)-.5f),abs(fract(p.z*1.39f)-.5f));
                float pane=hash(floor(ru*float2(1.39f/.38f,1.16f/.61f)));
                float dirt=f.noise(ru*7.3f).x;
                float open=smoothstep(.026f,.055f,grid)*(1.0f-(1.0f-smoothstep(.002f,.035f,abs(z-.131f))));
                float3 tint=p.x<0 ? float3(1,.47f,.107f):sky*.40f;
                pane*=.30f+.70f*hash(float2(floor(p.z/bay),sign(p.x)));
                surface=tint*(.13f+2.7f*pane*pane)*(.37f+rust+.27f*dirt)*open;
            }
            if(abs(p.y-4.55f)<.34f && z<.32f) {
                float vents=step(.34f,fract(p.y*6));
                surface=lamp*(.2f+f.raw(p.zy*4.0f))*.42f*vents;
            }
            if(p.y<3.67f && z<.34f){
                float fold=smoothstep(.17f,.44f,fract(p.y*5.3f));
                surface=(warm*.014f+.008f*sky)*(.1f+rust*fold);
                float led=abs(z-.33f);
                surface+=warm*exp(-130.0f*led)*(.14f+.56f*abs(sin(t-.91f*floor(p.z/bay))));
            }
            if(abs(p.y-5.14f)<.18f || abs(p.y-5.87f)<.026f ||
               (p.y<5.9f && p.y>5.2f && abs(fract(p.z)-.5f)<.04f))surface*=.02f;
        }
        if(rd.y>0 && ro.y+distance*rd.y>roof) {
            distance=(roof-ro.y)/rd.y;
            float3 p=ro+rd*distance;
            surface=sky*.013f*f.cloud(p.xz*5);
            if(abs(p.x)<1.65f && abs(fract(p.z/bay)-.5f)<.43f) {
                surface=sky*(.15f+.21f*f.cloud(p.xz*.5f));
                if(abs(fract(p.z*1.37f)-.5f)<.03f || abs(fract(p.x)-.5f)<.04f)surface*=.15f;
            }
        }
        float3 scatter=0;
        float nearest=0.0f;
        float first=floor(ro.z/bay)+1.0f;
        float smoke=f.cloud(uv*5.5f+float2(t*.11f,t*.04f));
        float heartbeat=.55f+.45f*cos(tau*u.beat/8);
        for(int i=0;i<15;i++){
            float k=first+float(i);
            float d=(k*bay-ro.z)/rd.z;
            float dz=min(d,distance)-nearest;
            if(dz<0.0f) break;
            float3 p=ro+rd*(nearest+dz*.50f);
            float absX=abs(p.x);
            float x=absX-6.35f;
            // Banks of motorised fixtures rake through the dust. Each bay has
            // a fixed phase, so the chase has depth as the camera passes it.
            float reveal=pow(saturate(.5f+.5f*cos(u.beat*tau/8-.88f*k)),4.0f);
            float power=.14f+reveal*(1.25f+u.low+u.hit*1.2f);
            float horizon=(1.0f-smoothstep(3.9f,7.2f,p.y));
            float dusty=.24f+smoke*1.2f;
            float lowBeam=exp(-sq(p.y-1.15f)*11.0f);
            float haze=.043f*exp(-.044f*(nearest+.5f*dz))*dz;
            scatter+=haze*dusty*(lamp*(.058f+lowBeam*.075f*reveal)+sky*.008f)
                     *(.40f+horizon*.55f+.12f*heartbeat);
            if(d>=distance) break;
            nearest=d;
            p=ro+rd*d;
            absX=abs(p.x);
            x=absX-6.35f;
            float steel=.0019f+.003f*f.raw(p.xy*8)+.008f*smoothstep(.20f,.235f,abs(x));
            float tube=min(abs(x)-.24f,abs(absX-8.77f)-.19f);
            float flange=abs(abs(p.y-8.67f)-.62f);
            float spine=abs(p.y-8.67f);
            float diag=abs(abs(fract(p.x/2.1f)-.5f)*2.47f+p.y-9.29f);
            bool iron=tube<0 || (p.y>7.9f && p.y<9.4f && (flange<.105f || spine<.054f ||
                      diag<.072f || abs(fract(p.x/1.05f)-.5f)<.026f));
            iron=iron || (abs(p.y-7.47f+abs(absX-5.45f))<.103f && absX>4.64f && absX<6.41f);
            if(absX<6.2f) {
                float droop=(.7f+.56f*sin(k*3.7f))*(1-sq(absX/6.2f));
                float wire=abs(p.y-(7.91f-droop));
                iron=iron || wire<.019f || abs(wire-.12f)<.012f;
            }
            if(abs(x)<.175f && p.y>.55f && p.y<4.53f) {
                float heating=.3f+.7f*reveal;
                float fixture=fract(p.y*1.57f+.18f);
                heating*=smoothstep(.03f,.09f,fixture)*(.42f+.58f*hash(float2(k,floor(p.y*1.57f))));
                float strip=(1.0f-smoothstep(.02f,.09f,abs(x)));
                surface=lamp*(.25f+strip*(1.0f+power*4.7f))*heating;
                distance=d;
                break;
            }
            if(abs(x+.52f)<.41f && abs(p.y-7.19f)<.34f) {
                float2 local=float2(x+.52f,p.y-7.19f);
                float bulb=length(local);
                float fins=step(.13f,fract(local.y*13.0f));
                surface=lamp*power*(.024f+15.0f*(1.0f-smoothstep(.199f,.231f,bulb))*fins);
                distance=d;
                break;
            }
            if(iron) {
                surface=steel*(warm+sky*.23f)*(.45f+power*.67f);
                distance=d;
                break;
            }
        }
        float3 shafts=stageBeams(ro,rd,distance,u);
        float mixture=(.14f+smoke*.69f)*(.75f+.33f*u.mid+.41f*u.hit);
        float3 col=scatter+surface*exp(-.045f*distance)+mixture*shafts;
        if(floorAt>0.0f) {
            float transmit=exp(-.036f*floorAt);
            col=mix(lamp*.063f+sky*.006f,concrete+col*wet,transmit);
            col+=mixture*stageBeams(eye,dir,floorAt,u);
        }
        float center=length(dir.xy*float2(1,1.38f)-float2(0,.045f));
        col+=warm*(.085f+u.low*.24f+.35f*u.hit)*exp(-6.0f*center)*smoothstep(2.0f,38.0f,distance+floorAt);
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
