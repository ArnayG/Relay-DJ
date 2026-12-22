// The source remains on the deck's audio clock. Exposure, lens and the
// second camera use the music clock. No point geometry or synthetic figures.
float3 dkNegative(float3 code){
    // Undo the display curve before compositing into Relay's HDR print pass.
    float3 y=min(powr(saturate(code),float3(2.2)),.989f);
    float3 a=2.51f-2.43f*y,b=.03f-.59f*y;
    return (sqrt(b*b+.56f*a*y)-b)/max(.001f,2.f*a);
}
float dkLuma(float3 c){return dot(c,float3(.24f,.68f,.08f));}
kernel void dakitiExposure(constant Drive &u [[buffer(0)]],
             texture2d<float> tiles [[texture(0)]],
             texture2d<half,access::write> dst [[texture(1)]],
             texture2d<float> source [[texture(2)]],
             texture2d<float> shortGate [[texture(3)]],
             texture2d<float> longGate [[texture(4)]],
             texture2d<half> harbor [[texture(5)]],
             texture2d<float> ink [[texture(6)]],
             constant float &pen [[buffer(1)]],
             constant float &softness [[buffer(3)]],
             constant float4 &draw [[buffer(4)]],
             texture2d<float> brush [[texture(7)]],
             uint2 xy [[thread_position_in_grid]]) {
    float2 size=float2(dst.get_width(),dst.get_height());
    float2 uv=(float2(xy)+.5f)/size;
    float2 aperture=uv-.5f;
    float aspect=size.x/size.y;
    float2 p=aperture*float2(aspect,1.);
    float seconds=u.air.z, handoff=u.air.x;
    float beat=u.beat;
    float bass=u.low;
    float pickup=smoothstep(.03f,.43f,handoff);
    float take=smoothstep(.46f,.58f,handoff);
    float plunge=exp2(-pow(abs(handoff-.50f)*21.,2.));
    float edge=dot(p,p);
    // A downbeat can catch an edge. Never zoom or relight the full
    // picture on a kick. The one slow push belongs to the dive itself.
    float local=fract(beat*.0625f);
    float focus=exp2(-local*26.)*bass;
    float2 framing=float2(min(1.,aspect*.5625f),min(1.,1.77778f/aspect));
    float2 lens=aperture*framing*(1.-.067f*plunge);
    float2 q=lens+.5f;
    float3 raw=source.sample(imageLinear,q).rgb;
    float lum=dkLuma(raw);
    float3 blue=float3(.118f,.67f,.91f), amber=float3(1.,.375f,.145f);
    // Leave an in-focus exposure between accents. Delayed exposures move
    // with actual gestures. Static architecture stays sharp.
    float3 a=shortGate.sample(imageLinear,q).rgb;
    float3 b=longGate.sample(imageLinear,q).rgb;
    float motion=smoothstep(.038f,.32f,length(raw-a)+.34f*length(raw-b));
    float density=motion*(.34f+.11f*focus)*(1.f+.53f*softness);
    float3 wake=max(float3(0.),a-raw*.67f)*blue*.74f+max(float3(0.),b-raw*.74f)*amber*.54f;
    float3 base=mix(raw,a,.22f*density)+wake*density;
    // Scattered highlights sample the actual image, not white overlays.
    float3 gauze=0;
    for(int i=0;i<10;i++){
        float th=2.39996f*float(i);
        float radius=(.003f+.0019f*float(i))*(.84f+edge+plunge);
        float3 c=source.sample(imageLinear,q+radius*float2(cos(th)*.5625f,sin(th))).rgb;
        gauze+=c*c*.10f;
    }
    float3 film=dkNegative(clamp(base,0.,1.));
    float warm=smoothstep(-.06f,.27f,raw.r-raw.b);
    float cool=1.-warm;
    float breath=.5f+.5f*sin(beat*.392699f);
    film*=float3(.90f+.24f*warm,.95f,.98f+.15f*cool);
    film+=float3(.0015f,.0035f,.007f)+(.076f+.036f*breath)*gauze;
    film+=powr(gauze,float3(2.35f))*(.49f)*mix(blue,amber,warm);
    film+=.046f*motion*(1.-lum)*mix(blue,amber,breath)*bass;
    film*=.97f;
    // Catch the sunset booth's uprights and the moving reflections between
    // them. The light dies away on the following cut.
    float booth=smoothstep(26.55f,27.27f,seconds)*(1.-smoothstep(31.18f,31.72f,seconds));
    float glint=abs(dkLuma(source.sample(imageLinear,q+float2(.002f,0)).rgb)-lum);
    film+=booth*float3(.48f,.75f,1.)*smoothstep(.025f,.24f,glint)*(.13f+.65f*focus)
         *exp2(-pow(abs(p.x+.09f-.24f*sin(beat*.36f))*5.,2.));
    float blur=(.34f+1.35f*edge+.8f*motion+1.8f*plunge)*size.y/720.*(1.f+.61f*softness);
    if(handoff>0.){
        Field f{tiles};
        float swell=f.cloud(p*float2(3.1f,8.7f)+float2(.22f*seconds,.72f*seconds));
        float eddy=f.cloud(p*float2(9.,18.)+swell-float2(.09f,.27f)*seconds);
        float2 refraction=float2((swell-.51f)*.19f,(eddy-.5f)*.29f);
        float2 nightUV=uv+refraction*(1.-take)+aperture*(-.19f*plunge);
        float3 night=float3(harbor.sample(imageLinear,nightUV).rgb);
        float3 reflection=float3(harbor.sample(imageLinear,
            float2(q.x,1.-q.y)+refraction*.52f).rgb);
        float rim=smoothstep(.028f,.21f,glint+.059f*motion);
        float sheen=smoothstep(.03f,.23f,raw.b-raw.r+.13f*swell);
        float water=1.-smoothstep(.22f,.61f,lum);
        // The next deck first shows in glints, cool shadows and water.
        // Its skyline comes into focus as the low end changes hands.
        film+=pickup*(.37f*rim+.19f*sheen*water)*min(reflection,float3(2.7f))*(.6f+u.high);
        float transfer=handoff+.052f*(swell-.5f)+.032f*(eddy-.5f)+.032f*sheen-.034f*lum;
        float depth=smoothstep(.45f,.585f,transfer);
        float3 scatter=float3(.045f,.48f,.63f)*(.065f+.39f*gauze+.11f*eddy);
        film=mix(film+scatter*plunge,night,depth);
        film+=night*(.17f*pickup*(1.-depth)*(rim+.46f*sheen)+.39f*plunge);
        blur*=1.-take;
    }
    if(draw.x>0.f) {
        film=wristPrint(film,brush,q,(1.f-take)*(1.f-.68f*pen*smoothstep(.70f,.85f,uv.y)));
    }
    if(pen>.5f){
        // Warm wax pencil, darkening the film immediately beneath each
        // stroke. Grain is fixed in paper space to avoid frame jitter.
        float2 sheet=uv;
        float2 paper=floor(uv*float2(1280.,720.));
        float tooth=hash(paper);
        float2 delta=float2(1./1280.,1./720.);
        sheet+=delta*float2(tooth-.5f,hash(paper+21.)-.5f)*.42f;
        // A trace of ink stays on the water after the lettering moves on.
        if(booth>0. && uv.y>.62f){
            Field waterNoise{tiles};
            float wave=waterNoise.noise(float2(uv.x*23.+seconds*.67f,uv.y*192.-seconds*2.)).x;
            float2 flip=float2(uv.x+.036f*(wave-.5f),1.25f-uv.y+.021f*(wave-.5f));
            float ghost=ink.sample(imageLinear,flip).r;
            film+=float3(1.,.64f,.32f)*ghost*booth*(.1f+.25f*wave)*(1.-smoothstep(.63f,.91f,uv.y));
        }
        float m=ink.sample(imageLinear,sheet).r;
        float edgeInk=ink.sample(imageLinear,sheet-delta*float2(1.,1.65f)).r;
        float toothMark=smoothstep(.03f,.84f,m)*(.82f+.18f*tooth);
        film*=1.-.65f*edgeInk;
        float3 tint=mix(float3(1.,.84f,.63f),float3(.73f,.95f,1.),smoothstep(.34f,.53f,handoff));
        film=mix(film,tint*(.74f+1.24f*m),toothMark);
        blur*=1.-.94f*toothMark;
    }
    dst.write(half4(half3(clamp(film,0.,16.)),half(blur)),xy);
}
