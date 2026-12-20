extension StageFilm {
    static let kiln = """
    // Advect the gases upward through a rotating, progressively finer field.
    // Unburnt fuel glows deep red. The hottest boundary tends toward white.
    float turbulence(float3 p,Field f) {
        float2 axis=float2(113,39);
        float z=fract(p.z);
        float2 q=p.xy+axis*floor(p.z);
        return mix(f.raw(q),f.raw(q+axis),z*z*(3-2*z));
    }
    float3 fireColor(float heat){
        float orange=smoothstep(.21f,.83f,heat);
        float white=smoothstep(.66f,1.16f,heat);
        return float3(1.39f,.018f+.58f*orange*orange,.003f+.33f*white*white)*(.41f+1.32f*heat);
    }
    float coals(float2 q,Field f) {
        float4 coarse=f.noise(q*2.3f);
        float4 fine=f.noise(q*7.2f+coarse.xy);
        return .057f+.24f*coarse.r+.197f*fine.b+.048f*f.raw(q*18);
    }
    kernel void kiln(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 eye=float3(.39f*sin(t*.214f),.67f+.071f*cos(t*.274f),.037f*cos(t*.39f));
        float3 rd=ray(uv,float3(.121f*cos(t*.36f),.119f+.044f*sin(t*.46f),1),.81f,.043f*sin(t*.18f));
        float flow=t*.73f;
        float3 gas=0;
        float depth=5.9f;
        float light=1;
        float jitter=.22f+.58f*hash(float2(p));
        float power=.81f+.26f*u.low+.098f*u.mid;
        float3 slag=float3(.002f,.001f,.001f);
        if(rd.y<0) {
            float d=.31f;
            for(int i=0;i<74;i++) {
                float3 x=eye+rd*d;
                float delta=x.y-coals(x.xz,f);
                if(delta<.001f){
                    depth=d;
                    float2 pos=x.xz;
                    float4 raw=f.noise(pos*6.17f);
                    float coarse=f.cloud(pos*13.6f+raw.xy*.77f);
                    float cracks=f.cloud(pos*29.81f+coarse*1.92f);
                    float grit=f.raw(pos*93);
                    float burn=saturate(1.31f-2.48f*x.y);
                    float flake=exp2(-sq((coarse-.59f)*12.71f));
                    float liquid=pow(burn,.89f)*(.089f+.67f*flake+.31f*cracks);
                    float fire=pow(saturate(liquid),3.1f)*power;
                    slag=fireColor(liquid)*fire*3.12f+float3(.037f,.014f,.009f)*grit;
                    slag*=.39f+.61f*smoothstep(.71f,1.68f,x.z);
                    break;
                }
                d+=max(.014f,delta*.42f);
                if(d>depth)break;
            }
        }
        for(int i=0;i<62;i++){
            float d=1.32f+(float(i)+jitter)*.038f;
            if(d>depth || light<.013f)break;
            float3 q=eye+rd*d;
            if(q.y>2.84f)break;
            float vertical=max(0.0f,q.y-.24f);
            float bed=exp2(-sq((q.z-2.43f-.26f*sin(3.1f*q.x+t*.24f))*3.1f));
            float jets=.76f+.27f*cos(4.24f*q.x+1.54f*sin(q.y*2.7f-t*.88f))+.09f*cos(q.x*11.3f);
            float breath=.86f+.14f*sin(q.x*3.62f-u.beat*tau/8);
            float drift=.31f*sin(1.83f*q.y-t*1.09f+q.z*.76f)+.124f*cos(4.8f*q.y-t*1.32f);
            float3 v=float3(q.x+drift*vertical,q.y-flow,q.z+.18f*sin(t*.46f+q.y));
            float wind=turbulence(v*float3(2.81f,2.16f,1.17f),f)-.5f;
            v.x+=.71f*wind*min(1.0f,vertical+.11f);
            v.y+=.24f*(turbulence(v.zxy*3.7f,f)-.5f);
            float broad=turbulence(v*float3(1.67f,.94f,1.43f),f);
            float fuel=bed*(.47f+.84f*broad)*power*breath*jets-.48f*vertical;
            if(fuel<-.24f)continue;
            float eddy=turbulence(v*float3(3.89f,1.91f,3.31f)+broad*1.89f,f);
            float fine=turbulence(v*float3(8.2f,4.1f,6.14f)+eddy*.67f,f);
            float grain=turbulence(v*float3(17.31f,9.51f,11.2f)+fine*.76f,f);
            float noise=1.15f*(broad-.5f)+.73f*(eddy-.5f)+.37f*(fine-.5f)+.18f*(grain-.5f);
            float fire=fuel+noise-.351f;
            float boundary=exp2(-sq((fire-.061f)*20))*smoothstep(.031f,.23f,fuel);
            float soot=smoothstep(.17f,.61f,fire);
            float heat=saturate(.36f-.26f*vertical+.44f*noise+.53f*bed);
            float density=.169f*boundary+.018f*soot;
            float emission=density*heat*heat*1.97f;
            gas+=fireColor(heat)*emission*light;
            light*=exp(-density*.76f);
        }
        float3 col=gas+slag*light;
        for(int i=0;i<5;i++){
            float z=.61f+.47f*float(i);
            float d=(z-eye.z)/rd.z;
            if(d>depth)break;
            float2 x=eye.xy+rd.xy*d;
            float speed=.72f+.39f*cos(z);
            float2 uv=x*float2(11,6.9f)+float2(sin(t*.8f+z),-t*speed*3.81f);
            float4 seed=f.noise(floor(uv)+z*11.1f);
            float2 stream=fract(uv)-.17f-seed.xy*.66f;
            stream.x+=stream.y*.21f;
            float radius=.008f+.033f*seed.z;
            float spark=exp2(-sq(stream.x/radius)-sq(stream.y/(radius*2.21f)));
            float glow=exp2(-sq(length(stream)*5.21f));
            float3 tint=float3(1.44f,.42f,.036f);
            col+=tint*(spark*2.4f+.039f*glow)*pow(seed.w,24.0f)*(.37f+.73f*u.high+.21f*u.hit);
        }
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
