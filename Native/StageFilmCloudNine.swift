extension StageFilm {
    static let cloudNine = """
    // Trilinear noise from two adjacent, decorrelated slices of the grain tile.
    float weather(float3 p,Field f){
        float2 off=float2(37,97);
        float h=fract(p.y);
        float2 x=p.xz+off*floor(p.y);
        return mix(f.raw(x),f.raw(x+off),h*h*(3-2*h));
    }
    float vaporMass(float3 p,Field f) {
        float macro=weather(p*.138f,f);
        float body=weather(p*.314f+macro*.43f,f);
        return 1.86f-p.y+8.21f*(macro-.44f)+3.68f*(body-.48f);
    }
    float cloudEdge(float3 p,Field f){
        float v=vaporMass(p,f);
        v+=1.73f*(weather(p*.724f,f)-.51f);
        v+=.838f*(weather(p*1.62f,f)-.52f);
        return v;
    }
    kernel void cloudNine(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 eye=float3(t*.67f+1.32f*cos(t*.19f),6.38f+.93f*cos(t*.254f),t*1.49f);
        float3 rd=ray(uv,float3(.21f*sin(t*.16f),-.166f-.068f*cos(t*.17f),1),
                      .91f+.047f*cos(t*.32f),.088f*cos(t*.274f));
        float3 sun=normalize(float3(.417f,.13f+.047f*cos(t*.14f),1));
        float angle=saturate(dot(rd,sun));
        float flare=pow(angle,14.0f);
        float2 air=rd.xz/(max(.0f,rd.y)+.059f);
        float veil=f.cloud(air*float2(.86f,1.93f)+float2(.11f*t,t*.013f));
        float silk=f.cloud(air*float2(1.47f,6.83f)+veil*.83f);
        float3 horizon=mix(float3(.105f,.082f,.218f),float3(.921f,.19f,.078f),flare);
        float3 sky=mix(horizon,float3(.002f,.016f,.084f),smoothstep(.013f,.25f,rd.y));
        sky+=float3(.26f,.113f,.26f)*sq(veil*silk)*(.69f+.71f*u.high)*smoothstep(.0f,.054f,rd.y);
        sky+=float3(.98f,.34f,.123f)*(.24f*flare+.82f*pow(angle,76.0f));
        sky+=float3(1,.71f,.37f)*12.93f*pow(angle,1910.0f);
        float3 col=0;
        float left=1.0f;
        float distance=.71f;
        float jitter=.28f+.44f*hash(float2(p));
        float2 origin=eye.xz;
        for(int i=0;i<86;i++) {
            float stride=.143f+distance*.044f;
            float q=distance+stride*jitter;
            float3 v=eye+rd*q;
            if(left<.008f || q>79 || v.y>10.3f || v.y < -4.3f)break;
            float3 wind=v+float3(.14f*t,.41f*sin(t*.26f),-.018f*t);
            float density=vaporMass(wind,f);
            if(density> -1.58f) {
                density+=1.73f*(weather(wind*.724f,f)-.51f);
                density+=.838f*(weather(wind*1.62f,f)-.52f);
                float detail=.46f*(weather(wind*3.57f+float3(0,t*.21f,0),f)-.54f);
                detail+=.19f*(weather(wind*8.52f,f)-.51f);
                density+=detail;
                if(density>0){
                    float nearby=cloudEdge(wind+sun*.47f,f);
                    float distant=vaporMass(wind+sun*2.4f,f);
                    float facing=saturate(.24f+(density-nearby)*1.12f);
                    float shadow=exp2(-max(0.0f,distant)*.69f);
                    float cover=saturate(.64f+.12f*v.y-.15f*density);
                    float light=facing*(.19f+.81f*shadow)*smoothstep(.62f,4.36f,v.y);
                    float3 ambient=mix(float3(.002f,.009f,.049f),float3(.037f,.079f,.159f),cover);
                    float3 daylight=mix(float3(.56f,.173f,.137f),float3(.97f,.44f,.29f),shadow);
                    float3 scatter=daylight*light*(.43f+.65f*flare+.31f*u.mid);
                    float rim=exp2(-sq(density*2.15f));
                    scatter+=float3(.87f,.29f,.17f)*rim*flare*(.42f+shadow*.65f);
                    // A moving pocket of diffuse light below the cloud tops.
                    float2 center=origin+float2(6.6f*sin(t*.54f),6.2f+2.04f*cos(u.beat*tau/16));
                    float core=exp2(-sq(length(v.xz-center)*.26f));
                    float lift=u.low*.29f+.21f*u.hit;
                    ambient+=float3(.087f,.31f,.913f)*core*lift*(.86f+.14f*sin(u.beat*tau/8));
                    float haze=1.0f-exp(-.014f*q);
                    float3 value=mix(ambient+scatter,horizon,haze);
                    float alpha=1.0f-exp(-min(1.0f,density)*stride*1.63f);
                    col+=value*alpha*left;
                    left*=1.0f-alpha;
                }
            }
            distance+=stride;
        }
        col+=left*sky;
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
