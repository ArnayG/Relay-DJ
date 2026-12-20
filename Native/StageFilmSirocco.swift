extension StageFilm {
    static let sirocco = """
    // Oblique slip faces give the dunes a long windward slope and a
    // knife-edge leeward face. The fine ripples follow the same wind.
    float slip(float a) {
        float g=sin(a+.34f*sin(2*a+.98f));
        return 1.0f-sqrt(g*g+.00072f);
    }
    float dune(float2 p,Field f){
        float2 q=turn(p,.76f);
        float2 drift=f.noise(q*.051f).xy;
        float a=.148f*q.x+.81f*cos(.124f*q.y)+.43f*drift.x;
        float b=.241f*q.x-.106f*q.y+drift.y*1.06f;
        float major=slip(a),minor=slip(b);
        return .28f+major*(1.94f+.42f*drift.y)+.75f*minor+.43f*drift.x;
    }
    float sand(float2 p,float detail,Field f) {
        float2 q=turn(p,.71f);
        float noise=f.raw(q*1.56f);
        float phase=q.x*26.1f+sin(q.y*2.73f)+2.6f*noise+5.6f*f.noise(q*.76f).x;
        float corrugation=sin(phase)*(.28f+noise*.81f)+.19f*cos(phase*1.91f+.84f*noise);
        return dune(p,f)+(.0049f*corrugation+.004f*noise)*detail;
    }
    float3 basin(float3 rd,float3 eye,float3 sun,float t,Field f) {
        float2 uv=rd.xy/max(.1f,rd.z);
        float alt=max(0.0f,rd.y);
        float delta=length(rd-sun);
        float2 plane=rd.xz/(.082f+alt)*float2(.52f,1.19f);
        float2 wind=float2(-t*.12f,t*.036f);
        float sky=f.cloud(plane+wind);
        float cloud=f.cloud(plane*float2(2.14f,6.23f)+wind+sky*1.84f);
        float3 col=mix(float3(.96f,.54f,.261f),float3(.026f,.138f,.225f),smoothstep(.018f,.272f,alt));
        float vapor=smoothstep(.34f,.69f,.6f*sky+.4f*cloud);
        col+=float3(.22f,.18f,.15f)*vapor;
        col+=float3(1,.69f,.39f)*(.47f*exp2(-sq(delta*4.9f))+3.1f*exp2(-sq(delta*17)));
        col+=float3(7.1f,5.9f,4.72f)*(1.0f-smoothstep(.027f,.030f,delta));
        float2 slope=float2(uv.x,uv.y);
        for(int row=0;row<3;row++){
            float k=float(row);
            float x=slope.x*(3.47f+k)+.009f*eye.x;
            float q=f.cloud(float2(x,13.62f*k));
            float cliff=smoothstep(.54f,.61f,q);
            float spire=f.raw(float2(x*42.1f,k))*.014f;
            float h=(.022f+.116f*cliff+.09f*q+spire)*(1.0f-.31f*k);
            if(slope.y<h){
                float strata=f.noise(float2(x*61.0f,slope.y*202.1f)).x;
                float3 ridge=float3(.251f,.117f,.081f)*(.75f+.28f*strata);
                float3 fog=float3(.86f,.437f,.215f);
                col=mix(ridge,fog,clamp(.54f-.24f*k+.76f*exp2(-sq(slope.y*8.4f)),0.0f,1.0f));
            }
        }
        return col;
    }
    kernel void sirocco(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 eye=float3(4.13f*sin(t*.164f)+t*.94f,4.29f+1.12f*sq(sin(t*.27f)),t*2.51f);
        float3 rd=ray(uv,float3(.141f*cos(t*.23f),-.14f+.079f*sin(t*.221f),1),
                      .87f+.077f*cos(t*.192f),.061f*sin(t*.381f));
        float3 sun=normalize(float3(-.51f,.216f+.012f*sin(t*.113f),.846f));
        float d=.52f,prior=0;
        bool land=false;
        if(rd.y<0.0f) {
            for(int j=0;j<124;j++){
                float3 p=eye+rd*d;
                float h=p.y-dune(p.xz,f);
                if(h<0){land=true;break;}
                prior=d;
                d+=max(.059f+d*.013f,h*.95f);
                if(d>135)break;
            }
        }
        float drift=f.cloud(rd.xy*float2(5.31f,9.4f)+float2(t*.26f,t*.017f));
        float3 col=0;
        if(!land) col=basin(rd,eye,sun,t,f);
        else{
            for(int j=0;j<6;j++){
                float test=(d+prior)*.5f;
                float3 p=eye+rd*test;
                if(p.y>dune(p.xz,f))prior=test;
                else d=test;
            }
            float3 p=eye+rd*d;
            float2 x=p.xz;
            float eps=.012f+.00085f*d;
            float detail=1.0f-smoothstep(5.6f,37.0f,d);
            float h=sand(x,detail,f);
            float3 n=normalize(float3(h-sand(x+float2(eps,0),detail,f),eps,
                                       h-sand(x+float2(0,eps),detail,f)));
            float visibility=1,at=.12f;
            for(int j=0;j<12;j++){
                float distance=h+sun.y*at-dune(x+sun.xz*at,f);
                visibility=min(visibility,saturate(.36f+4.73f*distance/at));
                at*=1.65f;
            }
            float grain=(.61f+.64f*f.raw(x*71))*detail+(1-detail);
            float luma=max(0.0f,dot(sun,n));
            float sheen=pow(saturate(dot(reflect(rd,n),sun)),17.0f);
            float3 amber=float3(1.45f,.51f,.12f);
            float3 shade=float3(.039f,.016f,.022f)*(.67f+.31f*n.y);
            float3 light=amber*luma*1.37f+float3(.64f,.34f,.11f)*sheen;
            col=grain*(shade+light*visibility*(.79f+.44f*u.mid+.17f*u.hit));
            float smoke=smoothstep(2.31f,3.16f,p.y)*(.05f+.37f*drift);
            float gust=f.cloud(x*float2(.21f,.39f)+float2(-t*.83f,t*.26f));
            col+=float3(1,.63f,.32f)*smoke*gust*(.17f+1.14f*u.high);
            float haze=1.0f-exp(-.018f*d);
            col=mix(col,float3(.79f,.37f,.16f),haze*haze*(.76f+.43f*drift));
        }
        // Grains travel along the ridge tops, away from the prevailing light.
        float salt=f.raw(uv*float2(198,540)+t*float2(-8.6f,.86f));
        col+=float3(1,.61f,.31f)*pow(salt,11.0f)*pow(drift,3.0f)*(.14f+u.high*.47f);
        col+=float3(1,.61f,.23f)*exp2(-sq(length(rd-sun)*3.33f))*(.092f+.226f*u.low);
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
