extension StageFilm {
    static let helix = """
    // A single rounded, milled yoke folded about its spindle. Twist varies
    // continuously with angle so there are no discontinuities at sector seams.
    struct Rotor {
        float angle,open,travel;
        float3 map(float3 p) const {
            float phi=atan2(p.y,p.x)+angle;
            float cell=tau/32.0f;
            float a=(fract(phi/cell+.5f)-.5f)*cell;
            float r=length(p.xy);
            float2 local=r*float2(cos(a),sin(a));
            float bend=phi*3.0f+travel;
            float twist=.27f+.71f*sin(bend)+open*.52f+.23f*cos(phi*2.0f-travel);
            float2 q=turn(float2(local.x-1.64f-open*.057f,p.z-.21f*cos(bend)),twist);
            float2 v=abs(q)-float2(.18f,.60f);
            float profile=length(max(v,0.0f))+min(max(v.x,v.y),0.0f)-.19f;
            float2 edge=float2(abs(profile)-.091f,abs(local.y)-.043f);
            float dist=length(max(edge,0.0f))+min(max(edge.x,edge.y),0.0f)-.022f;
            return float3(dist,profile,local.y);
        }
        float march(float3 origin,float3 direction,float limit,int steps) const {
            float at=0;
            for(int i=0;i<steps;i++) {
                float3 p=origin+direction*at;
                float r=length(p.xy);
                float d=map(p).x;
                if(d<.00085f) return at;
                at+=max(.00049f,max(.58f-r,d*clamp(r*.29f,.23f,.68f)));
                if(at>limit) break;
            }
            return limit;
        }
        float3 normal(float3 p) const {
            const float2 h=float2(.0016f,-.0016f);
            return normalize(h.xyy*map(p+h.xyy).x+h.yyx*map(p+h.yyx).x
                           +h.yxy*map(p+h.yxy).x+h.xxx*map(p+h.xxx).x);
        }
        float ambient(float3 p,float3 n) const {
            float a=saturate(map(p+n*.067f).x/.067f);
            float b=saturate(map(p+n*.174f).x/.174f);
            float c=saturate(map(p+n*.38f).x/.38f);
            return .075f+.925f*(.16f*a+.28f*b+.56f*c);
        }
    };
    float3 softbox(float3 r,float t,float power) {
        r.xz=turn(r.xz,.38f*sin(t*.38f));
        float rim=exp2(-sq((r.y-.81f)*7));
        float strip=exp2(-sq((r.x+.64f)*38));
        float strip2=exp2(-sq((r.x+.71f)*83));
        float blue=exp2(-sq((r.y+.41f)*9));
        float line=exp2(-sq((r.z-.42f)*36));
        float3 col=float3(.002f,.005f,.007f);
        col+=float3(.84f,.93f,1.0f)*(rim*.51f+strip*1.9f+strip2*.88f+line*.33f);
        col+=float3(.44f,.74f,.92f)*blue*power*.83f;
        col+=float3(1.0f,.37f,.08f)*power*exp2(-sq((r.x-.91f)*27))*.73f;
        col+=float3(.83f,.96f,1)*power*exp2(-sq((r.z+.89f)*36))*.84f;
        return col;
    }
    kernel void helix(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float yaw=.55f+.81f*sin(t*.247f);
        float tilt=.39f*cos(t*.203f);
        float depth=4.22f+1.19f*sin(t*.281f)-.049f*u.hit;
        float3 ro=depth*float3(sin(yaw)*cos(tilt),sin(tilt),-cos(yaw)*cos(tilt));
        float3 target=float3(1.06f*sin(.31f*t),.72f*cos(.37f*t),0);
        float3 rd=ray(uv,target-ro,1.043f,.23f*sin(t*.141f));
        Rotor motor={.34f*t,.46f*u.low+.39f*u.mid+.15f*u.hit,.86f*t};
        float coc=1.28f;
        float3 col=float3(.0015f,.0025f,.005f);
        float boost=.36f+.39f*u.low+.38f*u.mid+u.hit*.64f;
        float3 spot=normalize(float3(.18f,-.08f,1.0f));
        float center=length(uv-.11f*float2(sin(.23f*t),cos(.27f*t)));
        col+=float3(.018f,.035f,.049f)*boost*exp2(-sq(center*3.7f))*(.64f+.61f*f.cloud(uv*4.8f+t*.21f));
        col+=float3(.04f,.07f,.095f)*pow(saturate(dot(spot,rd)),32.0f)*boost;
        // Intersect the bounding sphere before searching for the first plate.
        float d=dot(ro,rd);
        float disc=d*d-dot(ro,ro)+sq(2.94f);
        if(disc>0.0f) {
            float root=sqrt(disc);
            float3 start=ro-rd*(d+root);
            float dist=motor.march(start,rd,2.0f*root,142);
            if(dist<2.0f*root) {
                float3 x=start+rd*dist;
                float eyeDepth=max(.4f,dist-d-root);
                float focus=depth-1.18f+.52f*cos(t*.41f);
                coc=clamp(.62f+abs(eyeDepth-focus)/eyeDepth*4.7f,.72f,3.11f);
                float3 mat=motor.map(x);
                float3 n=motor.normal(x);
                float2 grain=(f.noise(x.xz*83+x.y*147).xy-.5f);
                float lathe=sin(510.0f*mat.y+grain.x*1.16f);
                float dust=f.noise(x.zy*36+x.x*41).y;
                n=normalize(n+float3(grain,lathe)*.008f);
                float3 r=reflect(rd,n);
                float ambient=motor.ambient(x,n);
                float fresnel=pow(1-saturate(dot(-rd,n)),3.0f);
                float spec=.57f+.37f*fresnel;
                float3 light=softbox(r,t,boost);
                float3 bounce=x+n*.005f;
                float next=motor.march(bounce,r,.93f,19);
                if(next<.93f){
                    float3 n2=motor.normal(bounce+r*next);
                    float3 spill=softbox(reflect(r,n2),t,boost);
                    light=mix(light,spill*.46f,1.0f-smoothstep(.61f,.93f,next));
                }
                col=light*ambient*spec*(.93f+.043f*lathe+.11f*dust)+.001f;
                col+=float3(.017f,.029f,.041f)*ambient*(.20f+.80f*max(0.0f,n.y));
                // A recessed tungsten strip sits inside the chamfer.
                float inlay=1.0f-smoothstep(.002f,.0075f,abs(mat.y-.056f));
                float groove=1.0f-smoothstep(.007f,.012f,abs(mat.y-.056f));
                float chase=.5f+.5f*cos(3.0f*atan2(x.y,x.x)-tau*u.beat/8);
                col*=1.0f-groove*.89f;
                col+=float3(1,.29f,.044f)*inlay*(.003f+pow(chase,7.0f)*(.86f+u.hit));
            }
        }
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),half(coc)),p);
    }

    """
}
