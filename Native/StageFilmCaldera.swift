extension StageFilm {
    static let caldera = """
    // A winding lava channel cut into a ridged height field. The coarse
    // surface finds the line of sight, a finer field supplies fracture normals.
    float channel(float z) {
        return 2.4f*sin(.136f*z)+1.25f*cos(.272f*z)+.46f*sin(.51f*z);
    }
    float ridge(float n) {return 1.0f-sqrt(sq(n*2.0f-1.0f)+.0045f);}
    float basalt(float2 x,Field f) {
        float valley=abs(x.x-channel(x.y));
        float2 q=x*.045f;
        float a=ridge(f.noise(q).x);
        q=turn(q*2.12f,.946f);
        float b=ridge(f.noise(q).y);
        q=turn(q*2.08f,.946f);
        float c=ridge(f.noise(q).z);
        float block=(.45f+.55f*sq(a))*(.81f+.19f*b);
        float h=(a*a*.68f+b*.38f+c*.18f)*block;
        float bank=smoothstep(.1f,18.0f,valley);
        float edge=f.raw(turn(x*.91f,.85f))*.32f+f.raw(x*1.84f)*.13f;
        return -.98f+edge+.46f*valley/(1.0f+.075f*valley)+h*(1.27f+bank*10.5f);
    }
    float rock(float2 p,Field f) {
        float2 q=turn(p*1.11f,.67f);
        float n=ridge(f.noise(q).r)*.124f;
        n+=ridge(f.noise(turn(q*2.58f,.93f)).g)*.056f;
        n+=ridge(f.noise(turn(q*6.74f,1.83f)).b)*.029f;
        n+=f.raw(turn(p*17.43f,.57f))*.011f;
        return basalt(p,f)+n;
    }
    float3 dusk(float3 rd,float3 sun,float t,float drive,Field f) {
        float delta=length(rd-sun);
        float elevation=max(.012f,rd.y+.075f);
        float2 plane=rd.xz/elevation*float2(1.07f,.69f);
        float2 drift=float2(t*.053f,-t*.012f);
        float billow=f.cloud(plane*.41f+drift);
        float broken=f.cloud(plane*1.39f+drift+billow*1.88f);
        float storm=f.cloud(plane*3.14f-drift*.69f+broken*1.8f);
        float clouds=saturate((.54f*billow+.29f*broken+.17f*storm-.41f)*5.3f);
        float heat=exp2(-sq(delta*2.29f));
        float sunDisk=1.0f-smoothstep(.061f,.063f,delta);
        float ambient=1.0f-smoothstep(.04f,.68f,elevation);
        float3 col=mix(float3(.023f,.009f,.015f),float3(1.45f,.16f,.019f),pow(ambient,4.2f));
        col+=float3(1.0f,.28f,.052f)*heat*.76f*ambient;
        col+=float3(1,.26f,.045f)*drive*exp2(-sq(delta*6.0f))*.84f;
        float stratus=f.cloud(float2(rd.x*5.7f,rd.y*165.0f)+drift);
        col+=sunDisk*float3(13,4.6f,1.23f)*drive*(.19f+.81f*stratus);
        col+=float3(.71f,.19f,.023f)*exp2(-sq(delta*9))*(.52f+stratus);
        col*=.04f+.96f*pow(1.0f-clouds,2.1f);
        float sill=clouds*(1-clouds)*4.0f;
        col+=sill*float3(.49f,.039f,.003f)*(.2f+heat)*ambient;
        col+=float3(.009f,.004f,.012f)*clouds;
        return col;
    }
    kernel void caldera(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float z=t*2.26f;
        float3 eye=float3(channel(z)+.92f*sin(t*.43f),4.52f+.84f*cos(t*.29f),z);
        float3 look=float3(.48f*channel(z+17.0f)-eye.x,-1.99f+.77f*sin(t*.21f),17.0f);
        float3 rd=ray(uv,look,.91f-.05f*sin(t*.26f),.078f*sin(t*.42f));
        float3 sun=normalize(float3(.113f+.13f*cos(t*.173f),.157f,1.0f));
        float drive=.66f+.63f*u.low+.42f*u.mid+u.hit*.67f;
        float3 coal=float3(1,.082f,.006f);
        float3 col=0;
        float d=.5f,last=0.0f;
        bool terrain=false;
        for(int step=0;step<240;step++) {
            float3 p=eye+rd*d;
            float above=p.y-max(0.0f,basalt(p.xz,f));
            if(above<0){terrain=true;break;}
            last=d;
            d+=max(.0065f*d+.021f,above*.229f);
            if(d>124.0f || p.y>19.0f) break;
        }
        float heat=pow(saturate(dot(rd,sun)),14.0f);
        if(!terrain) {
            col=dusk(rd,sun,t,drive,f);
        } else {
            for(int j=0;j<6;j++){
                float test=(d+last)*.5f;
                float3 x=eye+rd*test;
                if(x.y>max(0.0f,basalt(x.xz,f))) last=test;
                else d=test;
            }
            float3 p=eye+rd*d;
            float2 q=p.xz;
            float elevation=basalt(q,f);
            float warp=f.cloud(q*1.12f+float2(0,t*.6f));
            float detail=f.cloud(q*4.9f+warp*2.2f+float2(0,t*1.57f));
            if(elevation<.005f) {
                float mantle=warp*.46f+detail*.39f+f.cloud(q*11.7f+detail*3.0f+float2(0,t*3.7f))*.15f;
                float splits=1.0f-smoothstep(.006f,.049f,abs(mantle-.565f));
                float core=pow(saturate(-elevation*1.54f),.54f);
                float lava=core*(.028f+.41f*pow(detail,3.0f)+splits*2.24f);
                float tracer=.63f+.37f*sin(q.y*1.11f-u.beat*.7854f+warp);
                col=coal*lava*(1.16f+drive*tracer)+float3(2.1f,.83f,.083f)*sq(splits)*core*tracer;
                col+=float3(.031f,.005f,.002f);
            } else {
                float eps=.015f+d*.0016f;
                float h=rock(q,f);
                float3 n=normalize(float3(h-rock(q+float2(eps,0),f),eps,h-rock(q+float2(0,eps),f)));
                float crack=f.raw(q*5.3f)*.51f+f.raw(q*12.73f)*.28f+f.raw(q*23.6f)*.21f;
                float shadow=1.0f;
                float step=.22f;
                for(int i=0;i<7;i++) {
                    float occ=basalt(q+sun.xz*step,f)-p.y-sun.y*step;
                    shadow=min(shadow,saturate(.77f-occ*3.2f/step));
                    step*=2.15f;
                }
                float rim=pow(1.0f-saturate(dot(-rd,n)),3.0f);
                float light=saturate(dot(n,sun));
                float shade=.21f+.79f*crack;
                float hot=pow(saturate(1.0f-p.y*.87f),3.0f);
                float spec=pow(saturate(dot(reflect(rd,n),sun)),12.0f);
                float3 stone=float3(.009f,.010f,.016f)*(.22f+.78f*n.y);
                stone+=float3(.48f,.073f,.013f)*shadow*(light*.43f+spec*1.12f+rim*.098f);
                stone+=coal*hot*(.076f+.23f*crack)*drive;
                col=stone*shade;
            }
            float mist=1.0f-exp(-d*.023f);
            float smoke=f.cloud(uv*7.8f+float2(t*.132f,t*-.064f));
            float3 veil=coal*drive*(.055f+.38f*heat)*(.49f+smoke*.67f);
            veil+=float3(.019f,.009f,.021f);
            col=mix(col,veil,mist*mist);
        }
        // Small ember trains rise from the channel. They move in world depth,
        // have a short vertical trail and disappear behind the nearest ridge.
        float3 ash=0;
        for(int i=1;i<=4;i++){
            float spacing=4.0f;
            float slice=(floor(eye.z/spacing)+float(i))*spacing;
            float ahead=(slice-eye.z)/rd.z;
            if(ahead>min(terrain?d:20.0f,15.95f)) break;
            float3 point=eye+rd*ahead;
            float2 local=float2(point.x-channel(slice),point.y);
            float drift=sin(1.71f*t+.81f*slice)*.47f;
            float2 grid=local*float2(3.6f,2.63f)-float2(drift,t*1.86f);
            float4 seed=f.noise(floor(grid)+slice).rgba;
            float2 offset=(fract(grid)-.17f-seed.xy*.66f);
            offset.x+=.16f*offset.y;
            float streak=exp2(-sq(offset.x*41.0f)-sq(offset.y*16.0f));
            float fade=smoothstep(1.8f,4.3f,ahead)*(1.0f-smoothstep(10.0f,15.95f,ahead));
            float cloud=exp2(-sq(local.x*.27f)-sq((point.y-1.23f)*.38f));
            ash+=float3(1,.27f,.033f)*streak*fade*cloud*sq(seed.w)*u.high*2.3f;
        }
        col+=ash;
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
