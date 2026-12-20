extension StageFilm {
    static let oldGrowth = """
    // The same opening in the canopy lights the bark, forest floor and
    // intervening air. Wind transports the small gaps along the branches.
    float clearing(float3 p,float3 sun,float t,Field f) {
        float2 q=p.xz+sun.xz*(10.37f-p.y)/sun.y;
        q+=float2(sin(t*.71f+q.x*.29f),cos(t*.62f+q.y*.37f))*.081f;
        float n=f.noise(q*.43f).x*.62f+f.noise(q*1.21f).z*.26f+f.raw(q*3.82f)*.12f;
        return smoothstep(.433f,.637f,n);
    }
    float3 woodland(float3 eye,float3 rd,float3 sun,float t,Field f,thread float &depth) {
        const float gap=1.68f;
        float rise=pow(saturate(dot(sun,rd)),8.0f);
        float3 surface=mix(float3(.041f,.129f,.091f),float3(1.4f,1.2f,.73f),rise);
        if(rd.y<-.017f) {
            depth=min(depth,-eye.y/rd.y);
            float3 p=eye+rd*depth;
            float2 q=p.xz;
            float4 buds=f.noise(q*3.68f);
            float litter=f.cloud(q*12+buds.xy);
            float path=abs(q.x-.31f*sin(q.y*.67f))+.63f*(buds.x-.5f);
            float grass=smoothstep(.23f,.69f,path);
            float3 soil=mix(float3(.077f,.052f,.026f),float3(.051f,.089f,.017f),grass);
            float coverage=clearing(p,sun,t,f);
            surface=soil*(.34f+.83f*litter)*(.24f+2.67f*coverage);
            surface+=float3(.11f,.13f,.029f)*smoothstep(.57f,.72f,litter)*grass*coverage;
            // Ground the trunks with irregular radial roots and contact shade.
            float cell=floor(q.x/2.31f);
            for(int j=-1;j<=1;j++){
                float row=floor(q.y/gap)+float(j);
                float z=(row+.19f+.63f*hash(float2(row,17)))*gap;
                float4 pattern=f.noise(float2(cell,row));
                float center=(cell+.24f+.52f*pattern.x)*2.31f+.053f*sin(row*1.84f);
                float2 foot=q-float2(center,z);
                float radius=.092f+.31f*sq(pattern.z);
                float span=length(foot)/radius;
                float roots=cos(atan2(foot.y,foot.x)*7+buds.x+row);
                float cut=smoothstep(1.76f,5.1f,span+.51f*roots+.55f*buds.y);
                surface*=.084f+.916f*cut;
            }
        }
        float first=floor(eye.z/gap);
        for(int i=0;i<30;i++){
            float row=first+float(i);
            float z=(row+.19f+.63f*hash(float2(row,17)))*gap;
            float at=(z-eye.z)/rd.z;
            if(at<.31f)continue;
            if(at>=depth) break;
            float3 p=eye+rd*at;
            float pitch=2.31f;
            float cell=floor(p.x/pitch);
            float4 layout=f.noise(float2(cell,row));
            float center=(cell+.24f+.52f*layout.x)*pitch;
            center+=p.y*(layout.y-.5f)*.106f+.053f*sin(p.y*2.11f+row*1.84f);
            float dx=p.x-center;
            float2 uv=float2(dx,p.y)+float2(cell*13.49f,row*6.31f);
            float4 coarse=f.noise(uv*float2(6,2.68f));
            float radius=(.092f+.31f*layout.z*layout.z)*
                        (.96f-.018f*min(p.y,11.0f)+exp2(-sq(p.y*1.39f)));
            radius+=.043f*(coarse.y-.5f);
            float width=abs(dx)/radius;
            bool trunk=width<1.0f;
            float space=abs(dx);
            // Broken limbs, a crown and the near-ground fern layer.
            float crown=.79f*p.y+layout.w+(dx<0?.61f:.12f);
            float branch=hash(float2(floor(crown)+row*7.6f,cell+.31f*sign(dx)));
            float lift=abs(fract(crown)-.16f-(.19f+.34f*branch)*space+.124f*coarse.x);
            float limbSize=saturate(1.0f-(.61f+branch*.32f)*space);
            bool limb=p.y>2.68f && branch>.25f && lift<(.048f+.042f*branch)*limbSize && limbSize>.19f;
            bool leaves=false;
            float foliage=0;
            if(!trunk && !limb && (p.y>2.41f || p.y<1.09f)) {
                float2 foliageUV=uv+float2(.041f*sin(t*1.07f+p.y*1.81f+row),.019f*cos(t*.87f+cell));
                float noise=f.noise(foliageUV*3.52f).y;
                float bits=f.raw(foliageUV*18.4f);
                float spray=f.raw(foliageUV*44.7f);
                foliage=.51f*noise+.27f*bits+.22f*spray;
                float cut=.84f-.21f*smoothstep(2.6f,6.83f,p.y)-.22f*exp2(-sq(lift*4.19f));
                if(p.y<1.09f) {
                    float h=(.18f+.89f*noise)*smoothstep(.12f,.93f,abs(p.x));
                    cut=.51f+.45f*smoothstep(.06f,h+.12f,p.y);
                    cut+=.12f*(1.0f-smoothstep(.1f,.84f,abs(p.x)));
                }
                leaves=foliage>cut;
            }
            if(!trunk && !limb && !leaves)continue;
            float light=clearing(p,sun,t,f);
            if(leaves){
                float back=.29f+.71f*rise;
                surface=mix(float3(.004f,.014f,.007f),float3(.19f,.27f,.042f),
                            sq(light)*back*foliage)*(.38f+coarse.z);
            } else {
                float2 barkUV=uv*float2(31.0f,2.74f)+coarse.xy;
                float fibers=f.raw(barkUV)*.65f+.35f*f.raw(barkUV*3.49f);
                float rim=pow(saturate(width),8.0f)*(dx>0?1:.19f);
                surface=float3(.021f,.018f,.013f)*(.37f+.91f*fibers)*(.63f+coarse.w);
                if(trunk) {
                    float form=saturate(.53f+dx/max(radius,.01f)*.48f);
                    surface*=.36f+form*.97f+fibers*.43f;
                    surface+=float3(.23f,.13f,.046f)*rim*(.18f+light*.76f)*fibers;
                    surface*=.37f+.63f*smoothstep(.0f,.69f,p.y);
                }
            }
            depth=at;
            break;
        }
        return surface;
    }
    kernel void oldGrowth(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 eye=float3(.153f*sin(t*.39f),1.48f+.146f*cos(t*.412f),.81f*t);
        float3 rd=ray(uv,float3(.092f*sin(t*.26f),.186f+.098f*cos(t*.29f),1),
                      .819f,.027f*sin(t*.41f));
        float3 sun=normalize(float3(.36f+.139f*sin(t*.127f),.421f,1));
        float depth=45.0f;
        float3 col=woodland(eye,rd,sun,t,f,depth);
        float align=saturate(dot(sun,rd));
        float glow=pow(align,9.0f);
        float3 warm=float3(1.0f,.78f,.32f),sky=float3(.052f,.104f,.102f);
        float stride=min(27.0f,depth)/23.0f;
        float shafts=0.0f;
        float jitter=.38f+.24f*hash(float2(p));
        for(int i=0;i<23;i++){
            float d=(float(i)+jitter)*stride;
            float3 r=eye+rd*d;
            float beam=clearing(r,sun,t,f);
            shafts+=beam*exp(-.139f*d)*(.61f+.71f*f.raw(r.xz*.68f));
        }
        float energy=.57f+.32f*u.mid+.19f*u.low+.15f*u.hit;
        float mist=1.0f-exp(-.091f*depth);
        col=mix(col,sky*(.41f+.75f*glow),mist);
        col+=warm*shafts*stride*energy*(.021f+.089f*glow);
        col+=float3(1,.78f,.45f)*pow(align,42.0f)*.19f*mist;
        col+=float3(1,.89f,.61f)*pow(align,1384.0f)*4.7f*smoothstep(6.5f,19.3f,depth);
        for(int i=0;i<6;i++){
            float z=floor(eye.z)+1.0f+float(i);
            float d=(z-eye.z)/rd.z;
            if(d>depth)break;
            float2 q=(eye.xy+rd.xy*d)*4.2f+float2(t*.274f,.21f*sin(t*.83f+z));
            float4 seed=f.noise(floor(q)+float2(13.1f*z,7.2f*z));
            float2 offset=fract(q)-.12f-seed.zw*.76f;
            float scale=.014f+.017f*seed.y;
            float motes=exp2(-dot(offset,offset)/sq(scale))*pow(seed.x,8.0f);
            col+=warm*motes*(.18f+.72f*u.high)*smoothstep(.14f,.81f,d);
        }
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
