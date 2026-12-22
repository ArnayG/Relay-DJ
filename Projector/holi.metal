// Gulal — three exposures on one film clock. Resolve gestures into pools of
// pigment, then let the projected type hold focus while the picture recedes.
float2 negativeUV(float2 q) {
    return clamp(q,float2(.009f,.138f),float2(.991f,.862f));
}
float3 dyeLinear(float3 rgb) {
    float3 y=min(powr(saturate(rgb),float3(2.2f)),.985f);
    float3 a=2.51f-2.43f*y,b=.03f-.59f*y;
    return (sqrt(b*b+.56f*a*y)-b)/max(.001f,2.f*a);
}
// The two soft regions follow the foreground in source coordinates, before
// the projector's crop. Carry a little focus down into the shoulders.
float focalPlane(float2 uv,float4 mark) {
    float h=max(.085f,mark.z);
    float2 d=(uv-mark.xy)*float2(1.77778f,1.f)/h;
    float head=length((d+float2(0.f,.08f))*float2(1.12f,.86f));
    float shoulders=length((d-float2(0.f,1.02f))*float2(.73f,.69f));
    float portrait=1.f-smoothstep(.42f,1.68f,head);
    float gesture=.70f*(1.f-smoothstep(.34f,1.67f,shoulders));
    return max(portrait,gesture)*mark.w;
}
kernel void gulal(constant Drive &u [[buffer(0)]],constant float2 &has [[buffer(1)]],
                  constant float4 *focusMarks [[buffer(2)]],
                  constant float &softness [[buffer(3)]],
                  constant float4 &draw [[buffer(4)]],
                  texture2d<float> brush [[texture(7)]],
                  texture2d<float> paper [[texture(0)]],texture2d<half,access::write> dst [[texture(1)]],
                  texture2d<float> clip [[texture(2)]],texture2d<float> sea [[texture(3)]],
                  texture2d<float> ink [[texture(4)]],
                  texture2d<float> recent [[texture(5)]],texture2d<float> distant [[texture(6)]],
                  uint2 id [[thread_position_in_grid]]) {
    float2 size=float2(dst.get_width(),dst.get_height()),uv=(float2(id)+.5f)/size;
    float2 p=(uv-.5f)*float2(size.x/size.y,1);
    float t=u.air.z,m=u.air.x;
    Field field{paper};
    // A very slow drift in the emulsion. Only the veils move. The framing
    // and the sharpest exposure stay anchored to the recorded camera.
    float2 frame=p*float2(.494f,.878f)+float2(.5f,.529f);
    float2 f=negativeUV(frame);
    float2 wind=p*2.45f+float2(-.058f,.086f)*t;
    float2 flow=field.noise(wind*.86f).rg-.5f;
    float fog=field.cloud(wind+flow*.93f);
    float edge=smoothstep(.19f,.93f,length(p*float2(1.f,1.34f)));
    float night=smoothstep(214.f,218.f,t);
    float footer=smoothstep(.52f,.97f,uv.y);
    float still=u.lens.y;
    float2 drag=float2(.005f,-.014f)+flow*float2(.031f,.042f);
    float3 raw=clip.sample(imageLinear,f).rgb;
    float3 last=recent.sample(imageLinear,f).rgb;
    float3 then=distant.sample(imageLinear,f).rgb;
    float motion=smoothstep(.045f,.55f,length(raw-last)+.38f*length(raw-then))*(1.f-still);
    // Deeper focus once the rhythm lands, opening back out over two bars.
    float clear=0.f;
    const float landings[]={77.28f,93.28f,153.28f,169.28f,225.28f,249.28f,265.28f};
    for(int i=0;i<7;i++){
        float d=t-landings[i];
        clear+=smoothstep(-.56f,.28f,d)*(1.f-smoothstep(.35f,3.65f,d));
    }
    float subject=max(focalPlane(f,focusMarks[0]),focalPlane(f,focusMarks[1]));
    subject=max(subject,.98f*handFocus(f,draw,1.77778f));
    // Two wide dance shots where the leads are well inside the crowd.
    // Preserve a small island at the end of the alley between the hands.
    float walk=smoothstep(153.f,154.f,t)*(1.f-smoothstep(160.65f,161.2f,t))+
               smoothstep(177.05f,177.78f,t)*(1.f-smoothstep(180.94f,181.32f,t));
    float2 alley=(f-float2(.52f,.4f))*float2(4.25f,3.34f);
    float pair=1.f-smoothstep(.22f,1.08f,length(alley));
    subject=max(subject,(.84f-.16f*softness)*pair*walk);
    float diffusion=saturate(.33f+.53f*edge+.42f*(fog-.5f)+.16f*motion-.22f*clear+.25f*softness);
    diffusion*=1.f-.90f*subject;
    float2 grainUV=float2(.5625f,1.f);
    float3 veil=0,glow=0,trail=0;
    // Short exposures catch the gesture. Larger distant samples pick up
    // only luminous colour, so the crowd never resolves into duplicate faces.
    for(int j=0;j<12;j++){
        float a=2.399963f*j;
        float2 v=float2(cos(a),sin(a))*grainUV*sqrt((float(j)+.5f)/12.f);
        float2 k=f+v*(.004f+.021f*diffusion);
        float3 nearDye=clip.sample(imageLinear,negativeUV(k)).rgb;
        float3 shortDye=recent.sample(imageLinear,negativeUV(k+drag*.58f)).rgb;
        float3 farDye=distant.sample(imageLinear,negativeUV(f+drag*1.7f+v*(.042f+.083f*diffusion))).rgb;
        veil+=mix(nearDye,shortDye,.29f*motion*(1.f-subject))/12.f;
        glow+=farDye*farDye/12.f;
        trail+=max(float3(0),shortDye-nearDye*.84f)/12.f;
    }
    float warm=smoothstep(-.12f,.28f,veil.g-veil.b);
    float3 rose=float3(1.17f,.047f,.31f),saffron=float3(1.45f,.67f,.16f);
    float3 cyan=float3(.034f,.48f,.66f);
    float3 dye=mix(mix(rose,saffron,warm),mix(cyan,rose,.66f*warm),night);
    float3 emulsion=mix(veil,sqrt(glow),.14f+.44f*diffusion);
    // Reveal brief islands of detail through the drifting pigment. Keep the
    // lyric margin soft even when a dancer moves into the foreground.
    float reveal=smoothstep(.39f,.67f,1.f-fog)*(1.f-edge)*(1.f-footer);
    float background=.15f+.25f*(1.f-diffusion)+(.17f+.06f*clear)*reveal;
    float focus=mix(clamp(background-.32f*softness,.08f,.93f),.93f,subject);
    float3 code=mix(emulsion,raw,focus);
    float l=dot(code,float3(.24f,.68f,.08f));
    float3 shade=mix(float3(.014f,.015f,.052f),float3(.006f,.025f,.048f),night);
    float3 grade=mix(float3(l),code,.79f)*float3(.94f,.85f,.97f);
    float3 film=dyeLinear(grade)*(.59f-.28f*edge)+shade*(.44f+.61f*fog);
    // Scattered rose and amber light pools along the throwing direction.
    float hot=smoothstep(.38f,.91f,l);
    film+=powr(glow,float3(1.72f))*(.29f+.26f*fog)*mix(float3(1.4f,.82f,.68f),float3(.55f,1.f,1.32f),night);
    // The halo stays in the outer exposure. Keep faces in a single
    // exposure so that a fast turn cannot leave a second set of features.
    float3 portrait=dyeLinear(mix(grade,code,.52f))*.87f+shade*.43f+glow*.055f;
    film=mix(film,portrait,subject*.86f);
    film+=motion*trail*mix(cyan,dye,.69f)*.31f*(1.f-subject);
    film+=dye*sq(max(0.f,fog-.22f))*(.12f+.29f*edge)*(.46f+hot);
    film=mix(film,shade*.57f+glow*.056f+fog*dye*.021f,footer*.96f);
    film*=1.f-.5f*edge;
    // Two extra album phrases. Follow the last throw off the camera,
    // travel through the colour and let the next shot resolve out of it.
    float liftOff=smoothstep(160.36f,161.12f,t)*(1.f-smoothstep(177.18f,177.97f,t));
    float drum=smoothstep(180.91f,181.77f,t)*(1.f-smoothstep(188.86f,189.62f,t));
    if(liftOff>.0001f){
        float travel=(t-160.78f)/17.f;
        float3 plume=shade*.55f;
        float beam=.5f+.5f*sin(6.28319f*(travel-.25f));
        float2 q=turn(p,.33f+.23f*sin(5.f*travel));
        for(int j=0;j<4;++j){
            float h=float(j)*.333333f;
            float speed=.64f+h*.31f;
            float2 b=q*(2.31f+h*1.77f);
            b+=float2(1.88f-4.4f*travel,1.36f*travel)*speed+7.f*h;
            float2 twist=field.noise(b*.6f).rg-.5f;
            float2 warp=b+twist*1.93f+float2(.41f,-.20f)*fog;
            float dust=field.cloud(warp);
            float lane=q.y+.42f*(dust-.5f)+.66f*twist.y+.24f*(travel-.55f);
            float core=exp2(-sq(lane*(2.4f+3.9f*h)));
            float density=smoothstep(.32f,.82f,dust)*core;
            float3 tint=mix(rose,saffron,smoothstep(.18f,.78f,dust+.24f*h));
            tint=mix(tint,cyan,smoothstep(.28f,.91f,h)*(.62f+.33f*beam));
            float rim=exp2(-sq((dust-.53f)*16.f))*core;
            float fleck=field.noise(warp*8.2f+twist*5.f).r;
            float grain=smoothstep(.63f,.97f,fleck);
            plume+=mix(tint,glow,.13f)*(density*.35f+rim*(.066f+.28f*grain))*(.65f+.35f*beam);
        }
        float flutter=field.noise(uv*size*.19f+float2(-t*5.f,t*7.f)).g;
        plume+=glow*(.04f+.06f*beam)+powr(flutter,12.f)*saffron*.053f;
        float3 cloud=plume*(1.f-.53f*edge-.49f*footer);
        film=mix(film,cloud,liftOff);
    }
    // At the overhead pool cut, the shadow, splash and return to the
    // waterline occur in this order. Send ripples out of the real impact.
    if(drum>.0001f){
        float age=t-184.54f;
        float2 pool=p-float2(.008f,-.08f);
        float radius=length(pool)+.025f*flow.x;
        float wave=radius-age*.23f;
        float wake=smoothstep(-.16f,.14f,age)*(1.f-smoothstep(1.65f,3.52f,age));
        float crease=sin(wave*65.f+fog*2.9f)*exp2(-sq(wave*5.9f))*wake;
        float2 lens=f+pool/(.04f+radius)*crease*.014f;
        float3 water=clip.sample(imageLinear,negativeUV(lens)).rgb;
        float view=1.f-smoothstep(.28f,.78f,radius);
        float3 memory=dyeLinear(mix(veil,water,.79f))*.65f;
        film=mix(film,memory,drum*view*.89f);
        film+=drum*(float3(.55f,.89f,1.04f)*max(0.f,crease)*.29f+cyan*view*.038f);
    }
    // A diagonal throw crosses the sea. Two contrary currents break
    // apart into fine magenta dust before the hook steps through the cloud.
    if(has.y>.5f){
        float travel=smoothstep(.25f,.56f,m);
        float2 q=p*float2(3.7f,6.5f)+float2(-travel*2.3f,travel*1.4f);
        float2 curl=field.noise(q*.67f).xy-.5f;
        float mist=field.cloud(q+1.83f*curl);
        float grit=field.cloud(q*5.1f+curl*5.f);
        float front=p.x+.47f*p.y+.26f*sin(4.f*p.y)-mix(-2.3f,2.3f,travel);
        float d=front+1.55f*(mist-.5f)+.76f*(grit-.5f);
        float3 outgoing=0;
        for(int j=0;j<6;j++){
            float a=2.399963f*j;
            float2 k=grainUV*float2(cos(a),sin(a))*(.002f+.022f*travel);
            outgoing+=dyeLinear(sea.sample(imageLinear,uv+k).rgb)/6.f;
        }
        float3 cloud=mix(cyan,rose,smoothstep(-.26f,.29f,.33f-d+mist-.5f));
        cloud=mix(cloud,saffron,.65f*smoothstep(.59f,.91f,grit));
        float density=exp2(-d*d*3.75f)*sin(travel*3.14159f);
        film=mix(film,outgoing,smoothstep(-.11f,.19f,d));
        film=mix(film,cloud*(.18f+1.22f*mist*grit),density*.93f);
        film+=cloud*density*step(.93f,hash(floor(uv*size)))*.11f;
    }
    // Loose flecks pick up airborne colour on the actual throws, then
    // dissolve. Only isolated fills and scene changes drive these accents.
    float age=100.f;
    const float marks[]={5.9f,12.3f,47.4f,71.6f,73.28f,77.28f,89.28f,105.28f,149.28f,165.28f,181.28f,221.28f,245.28f,261.28f,277.28f};
    for(int j=0;j<15;++j){
        float mark=marks[j];
        if(t>=mark) age=min(age,t-mark);
    }
    if(age<2.4f){
        float power=smoothstep(0.f,.19f,age)*(1.f-smoothstep(.27f,2.4f,age));
        float cloud=power*smoothstep(.23f,.84f,fog)*edge;
        film+=.08f*cloud*dye;
        for(int j=0;j<3;j++){
            float2 space=p*(19.f+j*11.f);
            space.x+=sin(space.y*.31f+j+age)*.31f;
            space.y+=age*(4.f+j*1.4f)-age*age*1.68f;
            float2 cell=floor(space);
            float seed=hash(cell+j);
            float2 delta=fract(space)-.1f-.8f*float2(seed,hash(cell+12.f));
            float fleck=exp2(-dot(delta,delta)*(125.f+270.f*seed));
            film+=.29f*power*(edge+.12f)*fleck*step(.7f,seed)*mix(dye,float3(1.7f,1.19f,.45f),seed);
        }
    }
    if(draw.x>0.f) {
        film=wristPrint(film,brush,f,(1.f-.83f*has.x*footer)*smoothstep(.45f,.74f,m));
    }
    if(has.x>.5f){
        // Let the ornament dissolve at uneven depths into the colour
        // field. Reserve the focal plane for the two lines of lyrics.
        float text=smoothstep(.635f,.726f,uv.y);
        float2 sheet=uv+flow*.012f*(1.f-text);
        float alpha=ink.sample(imageLinear,sheet).r;
        float key=ink.sample(imageLinear,sheet-float2(.0016f,.0032f)).r;
        float tooth=hash(floor(sheet*float2(1280,720)));
        float3 leaf=mix(float3(1.45f,.75f,.34f),float3(2.05f,1.69f,1.27f),smoothstep(.7f,.99f,alpha));
        float light=smoothstep(.22f,.82f,fog);
        float opacity=mix(.095f+.42f*light,.97f,text);
        film*=1.f-.57f*key*text;
        film+=dye*key*.095f*(1.f-text);
        film=mix(film,leaf*(.86f+.22f*tooth),smoothstep(.04f,.85f,alpha)*opacity);
    }
    film*=smoothstep(0.f,.6f,t)*(1.f-smoothstep(286.f,288.84f,t));
    dst.write(half4(half3(clamp(film,0.f,12.f)),half((.38f+1.18f*diffusion-.22f*reveal)*(1.f-.83f*subject)*(1.f-smoothstep(.61f,.72f,uv.y)))),id);
}
