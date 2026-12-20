extension StageFilm {
    // A private camera, outside the manual scene bank. This is a full HDR
    // negative. It shares the optics, bloom and display pass with the films.
    static let lyricID = -2
    static let lyricExposure = """
    float veilGrit(Field f,float2 p){
        float a=f.cloud(p);
        a+=.044f*f.noise(turn(p*15.7f,.61f)).b+.021f*f.noise(p*34.2f).r;
        return a-.53f;
    }
    // In-focus dust, shallow-focus grain and soft forward scatter have
    // different drift rates. All three fields are fixed in the moving space.
    float veilAsh(float2 p,float t,float seed,float extra) {
        float light=0;
        for(int i=0;i<3;i++){
            float j=float(i);
            float2 q=turn(p,.34f*j+.5f*seed)*(11.0f+13.0f*j);
            q+=float2((1.27f+j*.47f)*t, .84f*t+j*8.9f+seed*31.5f);
            float2 cell=floor(q);
            float a=hash(cell),b=hash(cell-14.44f);
            float2 dv=fract(q)-.5f-(float2(a,b)-.5f)*.64f;
            float l=dot(dv,dv);
            float aperture=mix(106.0f,860.0f,smoothstep(.0f,1.2f,j));
            float lit=exp2(-l*aperture)*(.08f+.92f*sq(sin(a*6.28f+t*.76f)));
            light+=lit*smoothstep(.945f-extra,.99f,b)*(.06f+.32f*j);
        }
        return light;
    }
    kernel void lyricExposure(texture2d<float> tiles [[texture(0)]],
                     texture2d<half,access::write> dst [[texture(1)]],
                     constant Drive &u [[buffer(0)]],uint2 xy [[thread_position_in_grid]]) {
        Field f{tiles};
        float2 size=float2(dst.get_width(),dst.get_height());
        float2 uv=(float2(xy)+.5f-size*.5f)*float2(1,-1)/size.y;
        int family=int(u.air.x);
        float seed=u.air.y,s=u.air.z,tauSeed=seed*tau;
        float rate=u.lens.y,accent=u.lens.z,advance=u.lens.w;
        float forward=max(s,0.0f);
        float open=1.0f-exp2(-3.7f*forward);
        float blast=smoothstep(-.065f,.09f,s)*exp2(-1.78f*forward);
        float hit=.45f*u.hit+.55f*accent;
        float t=rate*(s*.54f+advance*.078f+open*.28f)+seed*5.23f;
        float tilt=u.lens.x+.045f*sin(.58f*t)+.08f*rate*open;
        float2 p=turn(uv,tilt)*(1.10f-.125f*open-.017f*hit);
        float2 drift=float2(.051f*t+seed*32.0f,.072f*t-7*seed);
        float2 center=float2(.16f*sin(t*.44f+tauSeed),.061f*cos(t*.6f));
        float2 z=p-center;
        float r=length(z);
        float2 unit=z/max(.0001f,r);
        float2 warp=(f.noise(p*1.73f+drift).gb-.5f)*.33f;
        float mist=veilGrit(f,turn(p+warp,.81f)*2.21f-drift*.6f);
        float3 ink=u.key.rgb,lit=u.fill.rgb,white=mix(lit,float3(1),.76f);
        float3 color=(.012f+.035f*ink)*exp2(3.2f*mist-.7f*dot(p,p));
        float dust=0;
        if(family==0){
            // A pair of wind-sheared surfaces held together through the
            // pickups. Light leaks through a hairline in the emulsion. The
            // last consonant opens a long dark gulf between the surfaces.
            float breakUp=(.33f+.27f*mist)*open;
            float tension=.042f*accent+.009f*advance;
            float2 w=p;
            w.y-=.043f*sin(w.x*3.2f+t)+warp.y*.48f;
            float side=w.y<0?-1.0f:1.0f;
            float y=abs(w.y);
            float x=w.x+side*.15f*t;
            float ridge=breakUp*(.77f+.18f*cos(4*x+t))+.022f*(1-open);
            float d=y-ridge;
            float3 face=mix(ink,lit,.12f+.24f*(1+side));
            float2 sheet=float2((x+.27f*side)*2.6f,d*5.6f-side*.2f*t);
            float cloud=veilGrit(f,sheet+2*warp);
            float folds=veilGrit(f,sheet*float2(1.78f,2.72f)+cloud*1.35f+t*.07f);
            float edge=d-(.12f+.09f*blast)*cloud-.04f*folds;
            float vapor=exp2(-abs(edge)*10.0f+cloud*4.3f+folds*2.4f);
            float rim=exp2(-abs(edge)*205.0f);
            float layers=.0f;
            for(int i=0;i<6;i++){
                float k=float(i);
                float dd=edge-.010f*k*k+.04f*sin(4.0f*x+t+.48f*k)*sin(.7f*k)+.026f*folds;
                layers+=exp2(-abs(dd)*(133.0f-11.0f*k))*(.7f-.085f*k);
            }
            color+=face*(vapor*.48f+layers*(.36f+tension*4))*(.69f+.42f*u.mid);
            color+=white*(rim*.72f+exp2(-abs(edge)*69.0f)*.12f)*exp2(4.3f*folds+cloud*1.9f);
            color+=lit*exp2(-y*(35+220*open)-sq(x)*3.9f)*(1.05f+2.8f*accent+blast*2.7f)*(1.0f-.93f*open);
            color+=lit*(.84f*blast+.07f*accent)*exp2(-y*7.3f-sq(w.x)*1.8f);
            dust=.19f+.38f*open;
        }else if(family==1){
            // Gauze. Oblique translucent ribbons in a slow crosswind, seen
            // nearly edge on. A lateral fold carries the syllable across.
            for(int i=0;i<18;i++){
                float a=float(i)*.05882f;
                float2 w=p+float2(a*.64f-t*.21f,.54f*a);
                float flutter=f.noise(w*2.1f+drift).x-.5f;
                float fold=sin(w.x*3.6f+a*2.5f+.8f*t+flutter*.63f);
                float d=p.y-.36f*fold-.85f*(a-.5f)-.3f*flutter;
                d+=.155f*cos(w.x*4.7f-1.61f*t-a*2.1f)*(.66f+open);
                float l=exp2(-abs(d)*(32.0f+16.0f*a))+.13f*exp2(-abs(d)*6);
                float crest=exp2(-abs(d)*247.0f);
                float silk=sq(.5f+.5f*sin(fold*5.6f+w.x*7+t*1.74f));
                color+=mix(ink,lit,a*a)*(.044f+silk*.26f+blast*.12f)*(l+.66f*crest);
            }
            color+=ink*(.21f+.16f*hit)*exp2(mist*3.6f-abs(p.y)*5);
            dust=.33f;
        }else if(family==2){
            // Light diffracts around a dark lens and strikes a bed of haze.
            float2 v=z+float2(.17f*cos(t*.54f),.27f-.23f*open);
            float rad=length(v);
            float edge=rad-(.39f+.067f*sin(.64f*t)+.046f*blast);
            float rim=exp2(-abs(edge)*260);
            float2 n=v/max(.001f,rad);
            float filament=veilGrit(f,n*5.8f+v*1.2f+drift);
            float leak=.11f+.89f*pow(saturate(.5f+dot(n,float2(cos(t*.3f),sin(t*.3f)))*.5f),4.0f);
            float penumbra=exp2(-abs(edge)*10+filament*2.8f+mist*3.2f);
            color+=ink*exp2(-abs(edge)*3.1f+mist*4.0f)*.31f;
            color+=lit*leak*penumbra*(.92f+blast*.68f);
            color+=white*(3.4f*rim+exp2(-abs(edge)*40.0f+filament*3.2f))*leak;
            color*=mix(.04f,1.0f,smoothstep(-.06f,.008f,edge));
            dust=.32f;
        }else if(family==3){
            // Refraction through several caustic layers, no drawn ripples.
            float2 ray=p*float2(2.5f,5.3f);
            float3 gleam=0;
            for(int i=0;i<5;i++){
                float k=float(i);
                float2 q=ray+drift*.63f;
                for(int j=0;j<4;j++){
                    float b=float(j);
                    q+=.47f*sin(q.yx*1.38f+t*.86f+b+float2(b*k*.073f,.73f));
                    q=turn(q,1.03f)*1.09f;
                }
                float h=abs(sin(q.y*.78f+.51f*k));
                gleam+=mix(ink,lit,k*.19f)*(.016f/(.03f+h*h)+.11f*exp2(-127.0f*h));
                ray+=.19f+warp;
            }
            float bend=exp2(3.7f*mist-1.45f*abs(p.y));
            color+=gleam*bend*(.72f+.29f*blast+.16f*hit);
            dust=.19f;
        }else if(family==4){
            // A slow flight through separated volumes of star dust.
            float3 fog=0;
            for(int i=0;i<7;i++){
                float k=float(i)/6;
                float2 q=turn((p+float2(t*(.12f+k*.08f),0))*(1+.46f*k),.21f*k);
                float n=veilGrit(f,q*float2(1.5f,3.6f)+2.6f*warp+drift+k*.86f);
                float filament=q.y-.31f*sin(q.x*2.95f+1.62f*k+t*.34f)+.34f*n;
                float l=exp2(-abs(filament)*(5.0f+19*k)+n*4.4f);
                fog+=mix(ink,lit,k*k)*l*(.14f+.05f*blast);
            }
            color+=fog*exp2(2.3f*mist);
            dust=1.05f;
        }else if(family==5){
            // Backlit plumes disperse in a pressure wave. The front travels
            // in music time and never resets between the individual words.
            float2 g=turn(z,.43f*sin(t*.41f)+.48f*warp.x)*(1.67f-.26f*open);
            float2 q=g+warp*1.4f;
            float n=veilGrit(f,3.18f*q+drift);
            float plume=veilGrit(f,7.3f*q+2.1f*n+drift*.7f);
            float radius=.24f+.34f*open+.04f*hit;
            float d=length(g)-radius+.36f*n+.18f*plume;
            float l=exp2(-abs(d)*7.7f+plume*4.8f+mist*3.2f);
            float core=exp2(-abs(d)*42.0f+plume*4.2f+n*2.5f);
            color+=ink*(.32f+exp2(-r*2.7f))*(.73f+hit*.5f)*exp2(-abs(d)*2.5f+n*3.1f);
            color+=lit*(.42f*l+.53f*core)*(1+blast*.63f);
            color+=white*exp2(-abs(d)*112.0f+plume*4.9f)*.31f;
            dust=.43f;
        }else if(family==6){
            // Slips of dispersed spectrometer light. Irregular widths and
            // depth pull the lens through a long bank of glass.
            for(int i=0;i<23;i++){
                float k=float(i);
                float a=hash(float2(k,seed));
                float2 q=turn(p,.08f+.45f*(a-.5f)+sin(t*.61f+k)*.13f);
                float y=fract(a+.038f*t*(.76f+a)+.16f*open);
                float e=q.y-1.85f*(y-.5f);
                float l=exp2(-abs(e)*(29+97*a))+.8f*exp2(-abs(e)*280);
                float c=exp2(-sq((q.x-.9f*cos(k+t*.51f))*(2.1f+a*3.7f)));
                float3 hue=mix(ink,lit,smoothstep(-.04f,.02f,e+a*.031f));
                color+=hue*l*(.08f+c*(.8f+.36f*blast))*exp2(mist*3.1f);
            }
            dust=.28f;
        }else{
            // An accretion current around an empty core. Radius changes the
            // angular velocity. A negative score reverses the current.
            float2 q=turn(unit,-t*.81f+2.86f*log(r+.078f)+.64f*warp.x);
            float path=r+mist*.059f;
            float n=veilGrit(f,q*2.4f+drift+path*5.33f);
            float strands=veilGrit(f,q*4.5f+drift*.7f+path*36.0f+n*2.7f);
            float wind=exp2(n*5.6f+strands*3.85f);
            float edge=path-.201f+.086f*open+.073f*n;
            float3 hue=mix(ink,lit,smoothstep(-.29f,.68f,q.x+mist));
            color+=hue*wind*(.37f*exp2(-abs(edge)*7.8f)+.12f*exp2(-r*2.6f));
            color+=white*wind*exp2(-abs(edge)*103.0f)*.53f;
            color*=smoothstep(-.12f,.0f,edge);
            dust=.68f;
        }
        float ash=veilAsh(p*(1.0f-.042f*open),t,seed,dust*.11f);
        color+=mix(lit,white,.6f)*ash*(.24f+dust*1.65f)*(.72f+.56f*u.high);
        color*=.79f+.13f*u.low+.21f*hit;
        color*=1.0f-.24f*exp2(-sq(uv.y)*13.0f-sq(uv.x)*3.1f);
        dst.write(half4(half3(min(color,float3(18))),0),xy);
    }
    """
}
