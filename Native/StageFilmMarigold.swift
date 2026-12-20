extension StageFilm {
    // A processional courtyard. Each arcade is a plane in metres. The
    // recessed screens, hanging oil lamps, and their reflection share one
    // ray so their perspective survives pans, a low jib, and a moving lens.
    static let marigold = """
    float3 courtLamp(float2 q,float wobble,float power){
        float2 p=q+float2(.029f*wobble,.052f*wobble);
        float d=dot(p,p);
        float3 light=float3(2.6f,.79f,.11f)*(.0075f/(.0043f+d)+.011f*exp2(-d*.85f));
        light+=float3(5.8f,2.8f,.82f)*exp2(-d*230);
        return power*light;
    }
    float courtScreen(float2 q,float r){
        q*=r;
        float2 tile=abs(fract(q)-.5f);
        float a=max(tile.x,tile.y);
        float b=(tile.x+tile.y)*.7071068f;
        float c=max(a*.71f,b-.057f);
        float filigree=smoothstep(.21f,.239f,c)*(1-smoothstep(.285f,.297f,c));
        return filigree+.24f*smoothstep(.3f,.38f,a);
    }
    float3 courtRoom(float3 ro,float3 rd,constant Drive &u,Field f){
        float3 orange=float3(1,.284f,.038f),pale=float3(1.0f,.746f,.35f);
        float3 side=float3(.097f,.011f,.009f);
        float3 light=float3(0);
        float time=u.t,power=.68f+.24f*u.mid+.25f*u.hit;
        const float bay=6.8f;
        float first=floor(ro.z/bay)+1;
        float depth=36;
        // A carved lattice on the outer gallery receives low raking light.
        if(abs(rd.x)>.0001f) {
            float at=(8.34f-sign(rd.x)*ro.x)/abs(rd.x);
            if(at<52){
                float3 p=ro+rd*at;
                float height=p.y;
                float hot=exp2(-sq((height-3.37f)*.49f));
                float cut=courtScreen(p.zy,2.1f);
                float mask=1.0f-smoothstep(5.1f,5.33f,height);
                float fixture=fract(p.z/bay);
                float lamp=exp2(-sq(6.5f*(fixture-.5f)));
                side+=mask*orange*(.035f+.76f*cut)*(.17f+hot)*(.22f+lamp);
                side*=.47f+.82f*f.raw(p.zy*13.19f);
                side+=courtLamp(float2((fixture-.5f)*bay,height-1.19f),0,power)*mask;
                depth=at;
            }
        }
        // Behind the arches is a backlit rosette, mirrored in a dark pool.
        if(depth>=36){
            float2 end=(ro+rd*36).xy-float2(0,3.46f);
            float a=atan2(end.y,end.x),r=length(end);
            float ring=abs(r-2.1f-.32f*cos(12*a));
            side=float3(.053f,.003f,.014f)+pale*(exp(-ring*12)+.081f*exp(-ring));
            side+=orange*courtScreen(end,1.06f)*exp2(-r*.62f);
        }
        for(int m=0;m<7;m++){
            float row=first+float(m);
            float t=(row*bay-ro.z)/rd.z;
            if(t>=depth)break;
            float2 p=(ro+rd*t).xy;
            if(p.y<0)continue;
            float2 q=float2(abs(p.x),p.y);
            float sway=sin(time*.58f+row*.81f);
            // Wide scalloped arch with contrasting gold inlay.
            float2 arc=float2(q.x,max(0.0f,q.y-3.26f));
            float theta=atan2(arc.y,arc.x+.0001f);
            float scallop=.095f*(1-cos(24*theta));
            float rim=length(arc)+scallop-4.93f;
            float inner=abs(rim-.17f);
            float floorTrim=exp(-max(q.y,0.0f)*1.86f);
            if(rim>0){
                float sandstone=f.cloud(p*3.42f);
                float band=exp(-inner*38)+.74f*exp(-abs(rim-.395f)*60);
                float trim=.46f+.43f*cos(theta*72);
                float flute=.52f+.44f*cos(q.x*31.53f);
                float3 material=float3(.32f,.078f,.026f)*(.32f+sandstone*1.08f);
                material+=pale*(band+.22f*exp(-2.7f*inner)*trim+.16f*flute);
                material*=.37f+.73f*floorTrim+.23f*pow(abs(sin(q.y*1.3f)),6.0f);
                float raised=courtScreen(p,2.62f)*smoothstep(.5f,.66f,rim);
                material+=orange*(raised*.61f+.18f*exp(-rim*7.3f));
                material+=courtLamp(float2(q.x-5.31f,q.y-2.14f),sway,power);
                side=material;depth=t;break;
            }
            // Scalloped swags of marigolds are separate from the bulbs.
            float hang=6.68f-1.6f*sq(q.x/4.9f)+.15f*cos(q.x*2+row)+sway*.077f;
            float2 beads=float2((fract(p.x/.177f)-.5f)*.177f,p.y-hang);
            float petals=length(beads)+.015f*f.raw(p*31);
            if(petals<.124f){
                side=orange*(.61f+.46f*f.raw(p*47))*(.88f+.22f*cos(p.x*4));
                depth=t;break;
            }
            float dx=fract((p.x+.036f*sway)/.57f)-.5f;
            float2 cord=float2(dx*.57f,p.y-hang+.32f);
            light+=courtLamp(cord,sway,.18f*power);
            // Rows of suspended brass lanterns, individual candle flames.
            float2 bulb=float2(q.x-3.77f-.06f*sway,q.y-3.76f-.67f*cos(row*.81f));
            float wire=(1-smoothstep(.011f,.025f,abs(bulb.x)))*smoothstep(.27f,.32f,bulb.y);
            float lampR=.21f-.119f*smoothstep(.17f,.38f,abs(bulb.y));
            float frame=(1-smoothstep(.012f,.025f,abs(abs(bulb.x)-lampR)))*(1-smoothstep(.36f,.39f,abs(bulb.y)));
            light+=float3(.27f,.085f,.015f)*(wire+frame);
            light+=courtLamp(bulb,sway,power*1.4f)*exp2(-t*.031f);
            float2 table=float2(q.x-3.15f,q.y-.31f);
            light+=courtLamp(table,cos(row+time*3.73f),1.7f*power);
            float column=exp2(-sq((q.x-4.54f)*2.7f))*.39f*exp2(-p.y*.69f);
            light+=orange*column*power;
        }
        float fog=1.0f-exp2(-depth*.029f);
        return light+mix(side,float3(.125f,.019f,.039f),fog*.72f);
    }
    kernel void marigold(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                       texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 ro=float3(.93f*sin(t*.28f),1.33f+.52f*sin(t*.14f),t*.79f);
        float3 rd=ray(uv,float3(-ro.x*.044f,.047f+.039f*cos(t*.31f),1),.78f+.044f*sin(.31f*t),.018f*sin(.46f*t));
        float3 light;
        if(rd.y<-.0001f){
            float dist=-ro.y/rd.y;
            float3 at=ro+rd*dist;
            float4 rough=f.noise(at.xz*7.37f);
            float tile=max(abs(fract(at.x*.61f)-.5f),abs(fract(at.z*.61f)-.5f));
            float border=1-smoothstep(.49f,.50f,tile);
            float pool=1-smoothstep(1.67f,1.77f,abs(at.x));
            float2 bump=f.noise(at.xz*float2(8,18)+float2(0,t*.83f)).xy-.5f;
            float3 refl=rd*float3(1,-1,1);
            refl.xy+=mix((rough.xy-.5f)*.021f,bump*.031f,pool);
            light=courtRoom(ro*float3(1,-1,1),refl,u,f);
            light*=mix(.19f*border,.59f,pool)+.36f*pow(1-abs(rd.y),6.0f);
            light+=float3(.051f,.024f,.009f)*border*rough.z;
            light+=float3(.61f,.24f,.033f)*exp(-abs(abs(at.x)-1.8f)*44);
        }else{light=courtRoom(ro,rd,u,f);}
        dst.write(half4(half3(light*(.89f+.36f*u.low)),0),p);
    }
    """
}
