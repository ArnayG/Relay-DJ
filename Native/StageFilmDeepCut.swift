extension StageFilm {
    static let deepCut = """
    float rails(float z){return 3.61f*sin(z*.057f)+1.33f*cos(z*.117f);}
    float3 railPoint(float3 p){return float3(p.x-rails(p.z),p.y,p.z);}
    float clearance(float3 p){
        float wall=3.89f-length(p.xy-float2(0,3.08f));
        float pipe=length(float2(abs(p.x)-3.47f,p.y-2.49f))-.149f;
        float tray=max(abs(p.x)-.61f,6.39f-p.y);
        float rail=max(abs(abs(p.x)-.816f)-.063f,p.y-.16f);
        return min(min(wall,p.y),min(pipe,min(tray,rail)));
    }
    kernel void deepCut(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float z=t*5.7f;
        float3 eye=float3(rails(z)+.22f*sin(t*.297f),1.34f+.32f*sin(t*.43f),z);
        float3 target=float3(rails(z+7.3f)-eye.x,.62f+.28f*cos(t*.226f),7.3f);
        float3 rd=ray(uv,target,.71f+.026f*sin(t*.41f),.038f*sin(t*.52f));
        float d=.38f;
        bool solid=false;
        float3 r=0;
        for(int j=0;j<83;j++) {
            r=railPoint(eye+rd*d);
            float h=clearance(r);
            if(h<.002f+d*.00031f){solid=true;break;}
            d+=max(.011f+d*.00067f,h*.93f);
            if(d>116.0f)break;
        }
        const float3 ice=float3(.76f,.94f,1);
        const float3 signal=float3(1.37f,.027f,.009f);
        float3 col=0;
        if(solid){
            float x=abs(r.x);
            float a=atan2(r.x,r.y-3.08f);
            float theta=abs(a);
            float2 coord=float2(a*3.89f,r.z);
            float joints=abs(fract(r.z*.611f)-.5f);
            float panel=abs(fract(a*3.82f+.25f*floor(r.z*.611f))-.5f);
            float lamp=abs(fract(r.z/8.2f+.12f*sign(a))-.5f);
            float chase=.5f+.5f*cos(r.z*.191f-u.beat*tau/8);
            float3 snow=ice*(.31f+(.21f+.36f*chase)*(.64f+.36f*u.mid));
            float spill=exp2(-sq(lamp*4.23f));
            float shade=.17f+.83f*spill;
            float rust=f.cloud(coord*float2(.74f,2.14f));
            float pits=f.raw(coord*34);
            float patina=pow(.45f+rust,2.0f)*(.51f+.86f*pits);
            float seam=min(smoothstep(.0f,.025f,joints),smoothstep(.0f,.046f,panel));
            float3 concrete=mix(float3(.039f,.046f,.051f),float3(.104f,.093f,.073f),rust);
            col=concrete*patina*shade*(.18f+.82f*seam);
            float bolt=length(float2(panel-.081f,joints-.076f));
            if(bolt<.031f)col*=bolt>.018f?2.71f:.17f;
            if(joints<.042f)col+=ice*(.048f*shade)*smoothstep(.012f,.024f,joints);
            float strip=abs(theta-1.16f);
            if(strip<.089f)col*=.18f;
            if(lamp<.23f && strip<.046f){
                float louver=abs(fract(r.z*13.0f)-.5f);
                col=snow*(5.33f+.66f*u.high)*(louver<.067f?.41f:1.0f);
            }
            col+=snow*spill*exp2(-sq(strip*5.2f))*.74f;
            // Heavy gauge cable trays run through the segmented lining.
            if(theta>1.39f && theta<1.72f){
                float conduit=abs(fract(theta*18.1f)-.5f);
                col*=.22f;
                col+=ice*shade*(.021f+.19f*exp2(-sq((conduit-.34f)*13)));
                if(joints<.028f)col=ice*.141f*shade;
            }
            if(theta>.47f && theta<.711f) {
                float channel=smoothstep(.41f,.47f,abs(fract(theta*22)-.5f));
                col=ice*shade*(.022f+.112f*channel)*(.56f+.46f*pits);
            }
            if(r.y>6.37f && x<.64f) {
                float rung=abs(fract(r.z*2.83f)-.5f);
                float grille=.023f+.17f*step(rung,.066f)+.081f*step(.52f,x);
                col=ice*grille*shade;
            }
            if(abs(x-3.47f)<.164f && abs(r.y-2.49f)<.173f) {
                float spec=exp2(-sq((r.y-2.56f)*33));
                col=ice*shade*(.016f+.49f*spec);
                if(joints<.067f)col*=.19f;
                if(joints<.017f)col+=ice*.17f*shade;
            }
            if(theta>1.87f && theta<2.16f){
                float clampLight=abs(theta-2.04f);
                float live=pow(chase,2.0f)*(.41f+.41f*u.low+.21f*u.hit);
                col+=signal*live*exp2(-sq(clampLight*21))*.28f;
                if(clampLight<.012f && joints>.068f)col+=signal*(.27f+live);
            }
            if(r.y<.19f){
                float grain=f.raw(r.xz*22.0f);
                float base=f.cloud(r.xz*4.46f);
                float ballast=.26f+.81f*base+.36f*grain;
                float sleeper=abs(fract(r.z*1.46f)-.5f);
                float flange=abs(x-.816f);
                float grit=pow(saturate(.57f*base+.65f*grain),2.0f);
                col=float3(.089f,.083f,.072f)*grit*shade*1.18f;
                if(x<1.45f && sleeper<.196f){
                    float worn=f.raw(r.xz*float2(6,33));
                    col=float3(.084f,.061f,.044f)*(.28f+.77f*worn)*shade;
                    col*=smoothstep(.0f,.057f,.196f-sleeper);
                }
                if(flange<.24f)col*=.22f;
                if(flange<.148f && sleeper<.13f)col=ice*.19f*(.41f+.68f*grain)*shade;
                if(flange<.084f && r.y>.018f){
                    float steel=r.y>.141f?.16f+.43f*exp2(-sq(flange*28.0f)):.034f;
                    col=ice*(.041f+.97f*sq(shade))*steel*(.72f+.38f*base);
                }
                if(x>1.98f)col=concrete*ballast*shade;
                if(abs(x-1.83f)<.046f)col=ice*.127f*shade;
                if(abs(x-1.83f)<.026f && joints<.11f)col=signal*.27f*shade;
            }
        }
        float mist=1-exp(-d*.024f);
        float haze=f.cloud(rd.xy*4.7f+float2(.51f*t,.09f*t));
        col=mix(col,float3(.069f,.094f,.112f)*(.43f+haze),mist);
        col+=ice*(.12f+.22f*u.low)*exp2(-sq(length(uv)*10.7f))*mist;
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
