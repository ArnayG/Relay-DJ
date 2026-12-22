// Native, silent film projector. Two focus pulls, the camera motion and the
// light meter come from this exact shot. Only the emulsion moves under music.
float3 printDensity(float3 rgb) {
    float3 y=min(powr(saturate(rgb),float3(2.2f)),.975f);
    float3 a=2.51f-2.43f*y,b=.03f-.59f*y;
    return (sqrt(b*b+.56f*a*y)-b)/max(.001f,2.f*a);
}

float negativeFocus(float2 uv,float4 mark,float aspect) {
    float2 d=(uv-mark.xy)*float2(aspect,1)/max(.068f,mark.z);
    float face=length((d+float2(0,.07f))*float2(1.16f,.94f));
    float shoulder=length((d-float2(0,1.05f))*float2(.74f,.76f));
    return mark.w*max(1.f-smoothstep(.38f,1.46f,face),.65f*(1.f-smoothstep(.42f,1.43f,shoulder)));
}

kernel void negativePrint(constant Drive &u [[buffer(0)]],
                          constant float2 &has [[buffer(1)]],
                          constant float4 *marks [[buffer(2)]],
                          constant float &softness [[buffer(3)]],
                          constant float4 &draw [[buffer(4)]],
                          texture2d<float> brush [[texture(7)]],
                          texture2d<float> paper [[texture(0)]],
                          texture2d<half,access::write> dst [[texture(1)]],
                          texture2d<float> clip [[texture(2)]],
                          texture2d<float> ink [[texture(4)]],
                          texture2d<float> recent [[texture(5)]],
                          texture2d<float> distant [[texture(6)]],
                          uint2 id [[thread_position_in_grid]]) {
    float2 size=float2(dst.get_width(),dst.get_height()),uv=(float2(id)+.5f)/size;
    float aspect=size.x/size.y, src=float(clip.get_width())/float(clip.get_height());
    float4 motion=marks[2],meter=marks[3];
    float t=u.lens.y>.5f ? 3.f:u.air.z, seed=u.lens.z, veil=u.lens.w, activity=motion.z*(1.f-u.lens.y);
    int stock=int(u.fill.x+.5f);
    float2 p=(uv-.5f)*float2(aspect,1);
    float v=clamp(1.f-2.f*meter.w,.65f,1.f);
    float height=min(1.04f*v,max(.845f*v,src/aspect));
    bool printed=u.fill.w<-.5f;
    if(printed) height=max(v,src/aspect);
    // Avoid chopping off a foreground head on 4:3 material. Hold the
    // framing for the shot, extending the outside light into the wings.
    float2 frame=p*float2(height/src,height)+float2(.5f,.5f-.22f*max(0.f,v-height));
    if (u.fill.w>.5f) {
        height=min(height,u.fill.w);
        frame=p*float2(height/src,height)+float2(.5f,u.fill.w-.5f*height);
    }
    float wings=smoothstep(.43f,.54f,abs(frame.x-.5f));
    if(printed) wings=max(wings,smoothstep(.49f*v,.5f*v+.012f,abs(frame.y-.5f)));
    float2 border=float2(.004f,meter.w+.006f);
    float2 f=clamp(frame,border,1.f-border);
    float2 unit=float2(1.f/src,1.f);
    float detail=max(negativeFocus(f,marks[0],src),negativeFocus(f,marks[1],src));
    detail=max(detail,.96f*handFocus(f,draw,src));
    detail*=1.f-max(wings,veil);
    Field field{paper};
    float phase=t*(.10f+.065f*seed);
    float2 wind=turn(p,seed*3.11f)*2.94f+float2(-phase,.58f*phase);
    float2 fibre=field.noise(wind).rg-.5f;
    float haze=field.cloud(wind*.85f+fibre*1.3f);
    float edge=smoothstep(.21f,1.04f,length(p*float2(.96f,1.32f)));
    float text=has.x*(1.f-smoothstep(.09f,.34f,abs(uv.y-u.air.w)));
    float bloomMask=saturate(.31f+.55f*edge+.34f*(haze-.5f)+activity*.24f+text*.23f-u.air.x*.10f);
    float diffusion=mix(saturate(bloomMask+.26f*softness)*(1.f-.88f*detail),1.f,max(wings,veil));
    float2 drag=(fibre*.038f+(f-motion.xy)*.026f)*unit;
    float2 uvMotion=unit*(haze-.5f)*fibre*((printed?0.f:.009f)+.37f*veil+.23f*wings)*(1.f-detail);
    f=clamp(f+uvMotion,border,1.f-border);
    float3 raw=clip.sample(imageLinear,f).rgb;
    float3 before=recent.sample(imageLinear,f).rgb;
    float moving=smoothstep(.045f,.56f,length(raw-before))*(1.f-u.lens.y);
    float3 scatter=0,glow=0;
    float2 ray=float2(.12f,-.21f);
    for(int j=0;j<9;j++){
        ray=float2(-.737369f*ray.x-.67549f*ray.y,.67549f*ray.x-.737369f*ray.y);
        float2 k=ray*unit*sqrt(float(j)+.73f)*1.26f;
        float2 j1=clamp(f+k*(.0035f+.017f*diffusion+.09f*veil),border,1.f-border);
        float2 j2=clamp(f+drag*1.34f+k*(.044f+.085f*diffusion+.14f*veil),border,1.f-border);
        scatter+=clip.sample(imageLinear,j1).rgb/9.f;
        float3 reflected=distant.sample(imageLinear,j2).rgb;
        glow+=reflected*reflected/9.f;
    }
    float3 lit=meter.rgb;
    float lightness=dot(lit,float3(.23f,.69f,.08f));
    float3 warm=float3(1.f,.46f,.18f),cold=float3(.15f,.49f,.96f);
    float3 complementary=mix(warm,cold,.5f+.5f*sin(6.28f*seed+u.lens.x));
    float3 dye=mix(complementary,lit/max(.24f,max(lit.x,max(lit.y,lit.z))),.64f);
    float3 lift=mix(float3(.006f,.010f,.021f),dye*.019f,.37f);
    float3 soft=mix(scatter,sqrt(max(glow,0.f)),.13f+.37f*diffusion);
    // A dancer crossing the focal plane should come into view even when
    // both face samples are looking away. Never sharpen the extended matte.
    float subject=(1.f-smoothstep(.15f,.51f,length((f-motion.xy)/unit)))*moving;
    float focusBase=clamp(.62f-.37f*diffusion-.29f*softness,.13f,.97f);
    float clarity=mix(focusBase,.975f,max(detail,subject*.51f))*(1.f-max(veil,wings));
    float3 body=mix(soft,raw,clarity);
    float l=dot(body,float3(.23f,.69f,.08f));
    float3 code=mix(float3(l),body,.83f+.13f*detail);
    code*=1.f+.17f*(.39f-lightness);
    float3 film=printDensity(code)*(.69f+.20f*detail-.28f*edge)+lift;
    film+=glow*glow*(.25f+.27f*haze)*(1.f-.8f*detail)*(1.f+.39f*softness);
    film+=max(float3(0),before-raw)*dye*moving*(.12f+.23f*activity)*(1.f-detail)*(1.f+.55f*softness);
    // Stay off the face and lettering. All branches use measured movement
    // or light in this shot. Exposure stays still on ordinary kick hits.
    float freeArea=saturate(1.f-detail-.6f*text-.55f*subject)*(1.f-u.lens.y)*(1.f-veil);
    float glint=smoothstep(.43f,.88f,max(max(raw.x,raw.y),raw.z));
    float distanceInBars=u.air.y*.25f;
    float turnAt=fract(distanceInBars*.125f+u.fill.z);
    float swell=smoothstep(0.f,.12f,turnAt)*(1.f-smoothstep(.33f,.62f,turnAt));
    float3 silver=float3(.65f,.83f,.99f);
    if(stock==1){
        // Water glass. Project reflected light paths up from bright water,
        // using a pair of drifting refraction fields and the shot's horizon.
        float2 ripple=float2(p.x*3.2f,p.y*11.f)+fibre*.75f+float2(t*.094f,-t*.21f);
        float2 crest=field.noise(ripple).rg-.5f;
        float lace=exp2(-sq((crest.x+.36f*crest.y)*19.f));
        float3 reflection=recent.sample(imageLinear,clamp(f+unit*crest*.066f,border,1.f-border)).rgb;
        float3 sea=float3(.29f,.83f,.92f);
        film*=mix(float3(1),float3(.92f,1.04f,1.09f),saturate(1.f-1.5f*l)*freeArea);
        film+=sea*reflection*reflection*lace*(.16f+.46f*swell)*freeArea;
        film+=warm*glint*glow*(.14f+.18f*u.air.x)*freeArea;
    } else if(stock==2){
        // Gold leaf. A woven reflection appears inside the sunlit areas.
        float oldLight=dot(before,float3(.24f,.68f,.08f));
        float stitch=.5f+.5f*cos(143.f*(frame.x+.23f*frame.y)+fibre.x*7.f);
        float warp=.5f+.5f*cos(8.6f*length(p-fibre*.14f)-t*.72f+marks[4].y);
        float filament=glint*(.11f+.53f*stitch)*moving*(.16f+.84f*warp*warp);
        float3 gold=float3(1.42f,.74f,.245f);
        film*=mix(float3(1),float3(1.13f,1.025f,.91f),freeArea*.8f);
        film+=gold*freeArea*(filament*(.20f+.26f*u.high)+.11f*glint*warp*oldLight);
        film+=float3(.25f,.012f,.05f)*sq(haze)*edge*freeArea;
    } else if(stock==3){
        // Bleach bypass. A faint warm afterimage lingers in the highlights.
        float3 density=float3(dot(film,float3(.28f,.62f,.1f)));
        float red=smoothstep(.06f,.34f,raw.r-max(raw.g,raw.b));
        float hold=saturate(.64f-.57f*red-.39f*detail);
        film=mix(film,density*mix(silver,float3(1.13f),smoothstep(.03f,.58f,l)),hold);
        float ghost=smoothstep(.28f,.96f,dot(before,float3(.21f,.68f,.11f)))*moving;
        film+=freeArea*ghost*(silver*(.11f+.24f*swell)+warm*(.18f*haze));
    } else if(stock==4){
        // Light split from the real stage bulbs. Only moving speculars
        // leave a streak. The streak is narrow enough to read choreography.
        float2 axis=turn(float2(1,0),.29f*sin(t*.159f)+.3f*seed)*unit;
        float3 rayLight=0;
        for(int j=-2;j<=2;++j) {
            float k=float(j);
            float3 b=clip.sample(imageLinear,clamp(f+axis*(k*.027f),border,1.f-border)).rgb;
            rayLight+=powr(saturate(b),float3(5.f))*(1.f-.26f*abs(k))*.32f;
        }
        float3 flare=mix(float3(.18f,.63f,1.45f),float3(1.34f,.26f,.63f),saturate(.5f+p.x+fibre.y));
        film+=freeArea*flare*rayLight*(.49f+.31f*activity+.38f*swell);
    } else if(stock==5){
        // Warm print halation with a cooler shoulder in the shadows.
        float stop=smoothstep(.17f,.51f,glow.r+glow.g*.39f);
        float3 fog=mix(float3(.15f,.38f,.55f),float3(1.28f,.31f,.085f),stop);
        film+=fog*freeArea*(.028f+.25f*stop*(1.f-glint)*(.58f+.42f*haze));
        film+=max(float3(0),before-raw)*freeArea*silver*.12f*swell;
    }
    film+=dye*sq(max(0.f,haze-.21f))*(.026f+edge*.12f+veil*.41f)*(1.f-detail);
    film*=1.f-.39f*edge-.49f*wings;
    // Artist-printed lettering moves with the source. Develop the fine
    // strokes directly from this frame to avoid a trailing double image.
    if(printed) {
        float sharp=smoothstep(.065f,.30f,length(raw-scatter));
        float amount=(.47f+.49f*sharp)*(1.f-max(wings,veil));
        film=mix(film,printDensity(raw)*.87f+lift,amount);
    }
    if(stock==6) {
        // California Gurls. The printed square occupies the middle 9/16.
        // Pull strips of actual dye from its two borders, bending them out
        // over the empty wings. Keep the publisher's long lines of script.
        float gap=abs(frame.x-.5f)-.28125f;
        float wing=smoothstep(-.001f,.007f,gap)*(1.f-veil);
        if(wing>0.f) {
            float span=saturate(gap*4.58f);
            float signX=frame.x<.5f ? -1.f:1.f;
            float side=.5f+signX*(.259f-.046f*span);
            float bend=frame.y-.5f+.13f*sin(.33f*t+signX*.73f)+.007f*fibre.x;
            float fan=.5f+bend/(1.f+span*.86f)+.037f*sin(span*4.f+.42f*t+7.f*bend);
            float band=fan*17.f+.18f*sin(fan*6.f+span*3.f+.2f*t);
            float fold=fract(band);
            float2 tap=float2(side-signX*fold*.029f,clamp(.5f+(floor(band)/17.f-.5f)*.82f,.061f,.94f));
            float3 sampleInk=clip.sample(imageLinear,tap).rgb;
            float3 pigment=sampleInk*sampleInk;
            float3 paperInk=mix(float3(.73f,.084f,.16f),float3(.039f,.39f,.41f),
                                .5f+.5f*cos(floor(band)*2.4f+.32f*t));
            float ridge=exp2(-sq(14.f*(fold-.16f)));
            float3 strips=(pigment*1.76f+paperInk*.19f)*(.49f+.51f*fold)*(.93f-.47f*span);
            strips+=float3(.91f,.55f,.21f)*ridge*(.056f+.13f*swell);
            float protect=smoothstep(.04f,.33f,max(raw.r,raw.g));
            film=mix(film,strips*(.77f+.41f*haze),wing*(1.f-protect));
        }
    } else if(stock==7) {
        // Let Her Go. Every trail originates in a dot in the negative.
        // The printed lyric line sits inside a protected horizontal slit.
        float aperture=smoothstep(.078f,.25f,abs(f.y-.49f))*(1.f-veil);
        float2 vanishing=float2(.5f+.08f*sin(t*.091f),.47f+.045f*cos(.115f*t));
        float2 delta=f-vanishing;
        float reach=aperture*(.045f+.16f*swell+.032f*haze)*(1.f-u.lens.y);
        float3 comet=0;
        for(int j=1;j<=10;j++){
            float v=float(j)*.1f;
            float2 point=f-reach*v*(delta+.042f*fibre);
            float3 star=clip.sample(imageLinear,clamp(point,border,1.f-border)).rgb;
            comet+=max(float3(0.f),star*star-.023f)*(.39f-.31f*v);
        }
        float strand=exp2(-sq(5.f*(haze-.52f+.18f*sin(2.8f*p.x+t*.18f))));
        float3 sky=mix(float3(.019f,.041f,.107f),float3(.092f,.021f,.049f),haze);
        film+=aperture*(sky*strand*(.39f+.75f*swell)+comet*float3(1.11f,.84f,1.07f));
    } else if(stock==8) {
        // Efecto. A caustic crawls through the sand. A second narrow trace
        // travels along the actual palms, boards and silhouettes. Do not
        // displace the horizon or scale the frame with the kick.
        float ground=smoothstep(.37f,.88f,f.y)*smoothstep(.01f,.21f,raw.r-raw.b);
        float2 bed=float2(p.x*3.2f,p.y*8.f-.21f*t)+.51f*fibre;
        float2 tide=field.noise(bed+field.noise(.67f*bed-.06f*t).rg).rg-.5f;
        float crest=exp2(-sq((tide.x+.37f*tide.y)*26.f));
        float pen=fract(distanceInBars/5.f+.21f);
        float trace=exp2(-sq((f.x+.12f*fibre.y-1.38f*pen+.18f)*5.8f));
        float3 surf=mix(float3(.13f,.67f,.76f),float3(1.18f,.81f,.46f),haze);
        film=mix(film,film*float3(.95f,1.033f,1.08f),freeArea);
        film+=freeArea*surf*(crest*ground*(.16f+.22f*swell)+trace*glint*(.26f+.24f*swell));
        film+=freeArea*warm*glow*glint*.16f;
    }
    // The album sometimes has a verse the film cuts straight across.
    // Keep its colour moving through two pieces of fluted glass. The
    // album clock still runs even where there are no new negative frames.
    if(veil>.0001f) {
        float2 glass=turn(p,(seed-.5f)*1.92f+.19f*sin(t*.33f));
        float3 light=0.f;
        for(int j=0;j<2;++j) {
            float layer=float(j);
            float2 q=glass*float2(1.64f+layer,1.17f);
            q+=float2(.18f*t,-.11f*t)*(1.f-1.72f*layer);
            float2 flow=field.noise(q+.6f*fibre).rg-.5f;
            float ridge=glass.y+.36f*flow.x+.19f*sin(glass.x*4.2f+phase+layer*2.3f);
            float focus=exp2(-sq(18.f*ridge))+.43f*exp2(-sq(5.f*ridge));
            float2 pull=f+unit*(.32f*flow+float2(.14f*layer,-.41f*ridge));
            float3 sampleLight=clip.sample(imageLinear,clamp(pull,border,1.f-border)).rgb;
            light+=mix(dye,sampleLight,.62f)*focus*(.16f+.13f*haze+.09f*swell);
            glass=turn(glass,.46f);
        }
        float3 fog=(glow*.32f+film*.24f+light+dye*.041f)*(.93f-edge*.41f);
        film=mix(film,fog,smoothstep(.02f,1.f,veil));
    }
    // A band of light crosses from one deck to the other. Fader and
    // transition method determine its direction and length, never a zoom.
    if(u.key.x>0.f && u.key.x<1.f) {
        float side=u.key.y>.5f ? -1.f:1.f;
        float2 travel=turn(p,(u.key.w-.5f)*1.64f);
        float line=travel.x+.12f*travel.y+(haze-.5f)*.36f-side*(u.key.x-.5f)*2.7f;
        float arc=sin(3.141593f*u.key.x);
        film+=dye*exp2(-line*line*(12.f+fmod(u.key.z,7.f)*14.f))*arc*.22f*(1.f-detail*.74f);
    }
    if(draw.x>0.f && !printed) {
        film=wristPrint(film,brush,f,(1.f-veil)*(1.f-wings)*(1.f-.84f*text));
    }
    if(has.x>.5f){
        float2 plate=p*float2(.5625f,1.f)*max(1.f,1.77f/aspect)+.5f;
        float a=ink.sample(imageLinear,plate).r;
        float shadow=ink.sample(imageLinear,plate-float2(.0018f,.0036f)).r;
        film*=1.f-.51f*text-.48f*shadow;
        film=mix(film,float3(1.79f,1.60f,1.30f)+dye*.41f,a*(.88f+.12f*hash(floor(plate*size))));
    }
    dst.write(half4(half3(max(film,0.f)),1.h),id);
}

// Optical contact print. Modulate the incoming exposure with both images,
// rather than drawing geometric borders on top of the projector. Plate A
// and B are already processed for their own shots and album positions.
kernel void relaySplice(constant float4 *data [[buffer(0)]],
                        texture2d<half> first [[texture(0)]],
                        texture2d<half> second [[texture(1)]],
                        texture2d<half,access::write> print [[texture(2)]],
                        texture2d<float> paper [[texture(3)]],
                        uint2 id [[thread_position_in_grid]]) {
    float2 size=float2(print.get_width(),print.get_height());
    float2 uv=(float2(id)+.5f)/size;
    float2 p=(uv-.5f)*float2(size.x/size.y,1.f);
    float4 shot=data[0];
    float t=saturate(shot.x),seed=shot.z,beats=shot.w;
    float3 oldBands=data[1].xyz,newBands=data[2].xyz;
    int k=int(shot.y+.5f);
    float z=t*beats, swing=sin(t*3.14159265f);
    float2 q=turn(p,(seed-.5f)*1.04f);
    float3 a=float3(first.read(id).rgb),b=float3(second.read(id).rgb);
    float3 meter=float3(.24f,.68f,.08f);
    float la=dot(a,meter),lb=dot(b,meter);
    float lightA=la/(la+.19f),lightB=lb/(lb+.19f);
    Field field{paper};
    float2 curl=field.noise(q*2.23f+seed*15.7f+float2(t*.84f,.04f)).rg-.5f;
    float fog=field.cloud(q*1.74f+curl*.96f+float2(-t*.98f,seed*12.4f))-.5f;
    float development=t,deposit=.36f*(lightB-lightA)+.22f*fog;
    float spread=.36f;
    float3 dye=mix(float3(.11f,.39f,.54f),float3(.85f,.27f,.10f),seed);
    float weight=.065f;
    if(k==3 || k==10 || k==14 || k==17 || k==34) {
        // Swap the bottom of the print with the kick. Tops leak through
        // first, holding midtones until the vocal changes hands.
        float floorBand=smoothstep(.48f,.81f,uv.y+fog*.28f);
        float ceiling=1.f-smoothstep(.11f,.39f,uv.y+.18f*fog);
        float bass=smoothstep(.40f,.58f,t+(.04f*(newBands.x-oldBands.x)));
        float hats=smoothstep(.05f,.53f,t+(.04f*(newBands.z-oldBands.z)));
        float mid=smoothstep(.28f,.91f,t);
        development=mix(mix(mid,bass,floorBand),hats,ceiling);
        if(k==14) development=mix(bass,hats,1.f-floorBand-ceiling);
        deposit+=.12f*curl.y;
        spread=.39f;
        dye=mix(dye,float3(1.12f,.40f,.09f),floorBand);
    } else if(k==16 || k==19 || k==5 || k==25 || k==27) {
        // Two film strips pass through a gate. Each return exposes one
        // more strip, then the film settles on its final clock.
        float cols=k==19 ? 4.f:mix(3.f,6.f,seed);
        float sheet=q.x*cols+.19f*curl.y+.12f*fog;
        float row=floor(sheet);
        float roll=.5f+.5f*cos(tau*(.25f*row-.125f*z));
        float width=.012f+.025f*swing;
        float gate=1.f-smoothstep(.02f,.02f+width,abs(fract(sheet)-.5f));
        deposit+=.21f*(roll-.5f)+.12f*q.x;
        spread=.26f;
        weight=.049f+.12f*gate;
        dye=mix(dye,float3(.92f,.69f,.39f),.45f);
    } else if(k==36) {
        // Project a thin silk ribbon for the pad that is actually sounding.
        // Its height follows the scale. Its length follows the held gate.
        float4 pad=data[4];
        float bend=(pad.x-.5f)*.61f+curl.y*.052f;
        float band=q.y+bend+.044f*sin(7.f*q.x+2.f*pad.z);
        float gate=exp2(-sq(band*34.f))*pad.y;
        float sweep=1.f-smoothstep(pad.z-.15f,pad.z+.31f,q.x*.53f+.5f);
        development=.34f*smoothstep(.18f,.42f,t)+.19f*pad.w+.47f*smoothstep(.63f,1.f,t);
        deposit+=gate*sweep*.33f+fog*.10f;
        spread=.35f;
        weight=.038f;
        dye=mix(float3(.16f,.49f,.83f),float3(.93f,.51f,.18f),pad.x);
        a+=dye*gate*sweep*.51f;
        b+=dye*gate*sweep*.34f;
    } else if(k==29 || k==4 || k==32 || k==35) {
        // One row of lost exposure for each pad or kit answer. Chord
        // attacks color the emulsion, never the entire screen.
        float slot=floor((q.x+.9f)*5.4f+curl.x*.047f);
        float note=fract(slot*.61803f+seed+floor(z*.5f)*.236f);
        float response=smoothstep(.04f,.55f,max(newBands.y,newBands.z));
        float trace=exp2(-sq((q.y+.44f-note*.85f+curl.y*.05f)*33.f));
        deposit+=(note-.5f)*.14f*response-.13f*q.y;
        weight=.05f+trace*.46f*response;
        dye=mix(float3(.26f,.28f,.97f),float3(.92f,.68f,.17f),note);
    } else if(k==1 || k==7 || k==11 || k==18 || k==26 || k==30) {
        // The brightest parts of A remain like a chemical afterimage.
        development=1.f-powr(1.f-t,1.45f);
        deposit+=.23f*(lightB-lightA)+.18f*fog;
        spread=.46f;weight=.11f*lightA;
        dye=mix(dye,float3(.06f,.32f,.72f),.68f);
    } else if(k==6 || k==13 || k==20 || k==22 || k==15 || k==8) {
        float center=length(q+curl*.12f+float2(.2f-seed*.4f,0));
        deposit+=.39f*(.46f-center);
        if(k==13 || k==6) development=t+.23f*swing*sin(tau*t);
        spread=.22f;
        weight=.13f;
    } else {
        // A slower wet print for melodic blends and vocal trades.
        deposit+=.19f*(seed<.5f ? q.x:-q.x);
        spread=.48f;
        if(k==31 || k==28 || k==33 || k==9) {
            development=smoothstep(.21f,.78f,t);
            deposit+=.12f*(newBands.y-oldBands.y);
        }
    }
    // Live EQ and separated parts can disagree with the fader. Let the
    // floor follow the bass, the emulsion in the centre follow the vocal,
    // and a canopy of highlights follow the arriving hats. The shape still
    // comes from the measured light in the two images.
    float4 parts=data[5];
    if(parts.w>.5f) {
        float horizon=uv.y+.14f*fog+.033f*curl.y+.035f*(lightA-lightB);
        float floorZone=smoothstep(.52f,.84f,horizon);
        float skylight=1.f-smoothstep(.08f,.45f,horizon);
        float layer=mix(mix(parts.y,parts.x,floorZone),parts.z,skylight);
        float open=smoothstep(.01f,.18f,t)*(1.f-smoothstep(.84f,.999f,t));
        // A transient kit fill changes the highlights without a hard cut
        // through the subject, and the old caption can finish over B.
        float carry=k==32 || k==33 || k==34 || k==35 ? .68f:.55f;
        development=mix(development,layer,carry*open);
        deposit+=.10f*(parts.z-parts.x)*curl.x;
    }
    float x=development+swing*deposit;
    float mixAmount=smoothstep(.5f-spread,.5f+spread,x);
    float silver=exp2(-sq((x-.50f)*8.f))*swing;
    float3 rgb=mix(a,b,mixAmount);
    // Preserve lettering through a vocal exchange without double captions.
    float textWeight=max(data[3].x*(1.f-t),data[3].y*t);
    float3 ink=data[3].x>.5f ? a:b;
    float white=smoothstep(.82f,1.46f,min(min(ink.x,ink.y),ink.z));
    rgb=mix(rgb,max(rgb,ink),white*smoothstep(.05f,.4f,textWeight));
    rgb+=dye*silver*weight*(.15f+max(lightA,lightB));
    print.write(half4(half3(rgb),0.h),id);
}
