extension StageFilm {
    static let sounding = """
    // A pair of moorings disappears into the swell. Alternate oval links
    // occupy perpendicular planes and interlock across each repeat boundary.
    struct Mooring {
        float3 axis,anchor;
        float scale,time;
        float3 local(float3 p) const {
            float3 r=normalize(cross(float3(0,0,1),axis));
            p-=anchor;
            return float3(dot(p,r),dot(p,axis),dot(p,cross(r,axis)))/scale;
        }
        float dist(float3 p) const {
            const float slot=.812f;
            float3 q=local(p);
            q.x+=.18f*sin(q.y*.346f+time);
            q.xz=turn(q.xz,.19f*q.y+time*.47f);
            float a=abs(fract(q.y/(2*slot)+.5f)-.5f)*2*slot;
            float b=slot-a;
            float da=length(float2(length(float2(q.x,max(0.0f,a-.19f)))-.31f,q.z));
            float db=length(float2(length(float2(q.z,max(0.0f,b-.19f)))-.31f,q.x));
            return (min(da,db)-.091f)*scale;
        }
        float trace(float3 ro,float3 rd,float end) const {
            float2 a=local(ro).xz,b=local(ro+rd).xz-a;
            float k=dot(b,b);
            if(k<1e-5f) return end;
            float axisAt=-dot(a,b)/k;
            float2 closest=a+b*axisAt;
            float bound=.64f*.64f-dot(closest,closest);
            if(bound<=0.0f) return end;
            float depth=sqrt(bound/k);
            float s=max(0.0f,axisAt-depth);
            float far=min(axisAt+depth,end);
            for(int j=0;j<42 && s<far;j++){
                float h=dist(ro+rd*s);
                if(h<.001f) return s;
                s+=h*.81f;
            }
            return end;
        }
        float3 normal(float3 p) const {
            float2 e=float2(.002f,-.002f);
            return normalize(e.xyy*dist(p+e.xyy)+e.yyx*dist(p+e.yyx)
                           +e.yxy*dist(p+e.yxy)+e.xxx*dist(p+e.xxx));
        }
    };

    float swell(float2 x,float t,float drive,Field f) {
        float2 drift=float2(.38f,-.26f)*t;
        float h=sin(dot(x,float2(.88f,.56f))+t*.86f)*.29f;
        h+=sin(dot(x,float2(-1.21f,1.68f))+t*.73f)*.12f;
        float2 q=turn(x,1.14f);
        h+=(f.noise(x*.91f+drift*.91f).r-.5f)*.36f;
        h+=(f.noise(q*1.83f-drift).g-.5f)*.19f;
        h+=(f.noise(x*4.77f+drift*1.22f).b-.5f)*.061f;
        h+=(f.noise(q*9.27f-drift*2.17f).a-.5f)*.025f;
        return h*drive;
    }

    float particles(float3 ro,float3 rd,float end,float t,Field f){
        float sum=0;
        for(int j=1;j<=8;j++) {
            float z=.69f+float(j)*1.28f;
            float d=(z-ro.z)/rd.z;
            if(d>end) break;
            float3 p=ro+rd*d;
            float2 flow=p.xy*4.5f+float2(-.61f*cos(t*.69f+j*1.7f),-.41f*t);
            float4 seed=f.noise(floor(flow)+float(j)*13.0f);
            float2 dev=fract(flow)-.19f-.62f*seed.xy;
            float r=sq(d*(.003f+.005f*seed.w)+.004f);
            sum+=exp2(-dot(dev,dev)/r)*pow(seed.z,9.0f)*.94f*(1.0f-smoothstep(1.3f,12.0f,d));
        }
        return sum;
    }
    kernel void sounding(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 ro=float3(.93f*sin(t*.214f),-8.4f+.50f*cos(t*.357f),.97f*sin(t*.19f));
        float3 target=float3(.12f*sin(t*.25f),.60f+.074f*cos(t*.21f),.88f);
        float3 rd=ray(uv,target,.812f,.104f*sin(t*.38f));
        float drive=.826f+.061f*u.mid+.045f*u.low;
        float distance=min(49.0f,-ro.y/max(.055f,rd.y));
        for(int i=0;i<3;i++) {
            float h=swell(ro.xz+rd.xz*distance,t,drive,f);
            distance=min(49.0f,(h-ro.y)/max(.055f,rd.y));
        }
        float3 solar=normalize(float3(.064f+.15f*sin(t*.27f),.72f,.69f));
        float3 key=normalize(float3(solar.x*.75f,.856f,solar.z*.75f));
        float lobe=saturate(dot(key,rd));
        float glow=pow(lobe,8.0f);
        float3 blue=float3(.019f,.34f,.47f);
        float3 cyan=float3(.34f,.97f,.95f);
        float3 deep=float3(.001f,.010f,.019f);
        float3 col=deep;
        Mooring a={normalize(float3(.341f,.641f,.739f)),float3(-3.46f,-9.11f,1.55f),1.02f,t*.48f};
        Mooring b={normalize(float3(-.379f,.80f,.41f)),float3(8.8f,-13.2f,8.2f),.79f,t*.31f};
        float first=a.trace(ro,rd,distance);
        float second=b.trace(ro,rd,first);
        if(second<distance) {
            Mooring chain=(second<first)?b:a;
            distance=second;
            float3 p=ro+rd*distance;
            float3 n=chain.normal(p);
            float3 v=chain.local(p);
            float4 pit=f.noise(v.xy*43+v.z*19);
            float crust=f.cloud(v.yz*7.8f+v.x);
            n=normalize(n+(pit.rgb-.5f)*(.27f+.19f*crust));
            float3 r=reflect(rd,n);
            float highlight=pow(saturate(dot(r,key)),16.0f);
            float rim=pow(1.0f-saturate(dot(n,-rd)),4.0f);
            float face=saturate(dot(n,key));
            float rust=smoothstep(.4f,.75f,crust);
            float3 mineral=mix(float3(.08f,.20f,.235f),float3(.21f,.158f,.105f),rust);
            col=(.4f+.74f*pit.r)*mineral*(.012f+.41f*face*face);
            col+=cyan*(.12f+.89f*pit.b)*(rim*.13f+highlight*.46f);
        } else if(rd.y>.15f) {
            float2 q=ro.xz+rd.xz*distance;
            float eps=.014f+distance*.00054f;
            float h=swell(q,t,drive,f);
            float3 n=normalize(float3(h-swell(q+float2(eps,0),t,drive,f),eps,
                                      h-swell(q+float2(0,eps),t,drive,f)));
            float3 incoming=refract(rd,-n,1.333f);
            float sun=pow(saturate(dot(incoming,solar)),47.0f);
            float refracted=saturate(length(incoming));
            float bounced=saturate(dot(reflect(rd,n),float3(key.x,-key.y,key.z)));
            col=blue*(.047f+.21f*sq(bounced));
            col+=cyan*refracted*(.075f+pow(saturate(dot(incoming,solar)),6.0f)*.14f);
            col+=float3(.91f,1.0f,.83f)*sun*5.1f;
            col*=.33f+1.78f*glow;
        }
        float scatter=0;
        float2 drift=float2(t*.37f,-t*.21f);
        float extent=min(24.0f,distance);
        for(int j=0;j<19;j++){
            float d=(float(j)+.5f)*extent/19.0f;
            float3 p=ro+rd*d;
            float2 entry=p.xz-key.xz*(p.y/key.y);
            float wave=f.noise(entry*.41f+drift*.68f).r;
            float caustic=f.noise(turn(entry*1.62f,.67f)+drift+wave).y;
            float net=pow(1.0f-abs(caustic*2.0f-1.0f),4.0f);
            scatter+=exp(-.104f*d)*(.09f+.87f*net)*(.18f+wave*wave);
        }
        float haze=1.0f-exp(-distance*.083f);
        float kick=.72f+u.low*.23f+u.hit*.56f+u.high*.24f;
        float veil=scatter*extent/19.0f;
        float3 fog=deep*(.72f+1.21f*rd.y)+blue*glow*.24f;
        col=mix(col,fog,haze);
        col+=cyan*glow*sq(glow)*.21f*veil*kick;
        col+=blue*(.046f+.27f*glow)*veil*kick;
        col+=cyan*particles(ro,rd,distance,t,f)*(.35f+.55f*u.high)*(.55f+glow);
        col*=.86f+.27f*u.mid+.24f*u.hit;
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
