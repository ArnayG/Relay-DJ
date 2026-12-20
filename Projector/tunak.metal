// EMBER. The original small-format print has four registers of dye.
// Project its native camera through a soft aperture. Keep the center of a
// performance single-exposed while the coloured robes print into the air.
float3 emberDensity(float3 code) {
    float3 y=min(powr(saturate(code),float3(2.2f)),.977f);
    float3 a=2.51f-2.43f*y,b=.03f-.59f*y;
    return (sqrt(b*b+.56f*a*y)-b)/max(.001f,2.f*a);
}

float emberPortrait(float2 q,float4 mark) {
    float2 d=(q-mark.xy)*float2(1.33333f,1.f)/max(.091f,mark.z);
    float face=length((d+float2(0.f,.10f))*float2(1.13f,.91f));
    float torso=length((d-float2(0.f,1.08f))*float2(.77f,.70f));
    return max(1.f-smoothstep(.42f,1.47f,face),.71f*(1.f-smoothstep(.53f,1.47f,torso)))*mark.w;
}

float2 emberGate(float2 f) {
    return clamp(f,float2(.016f,.018f),float2(.984f,.976f));
}

// The LP contains an extra verse, a call and response, then a drum solo.
// The four dyes in the print become a stage for those missing measures.
float3 tumbiLights(float2 p,float t,float fog,float gauze,constant Drive &u) {
    float hook=smoothstep(188.88f,190.09f,t);
    float drums=smoothstep(201.93f,203.27f,t);
    float move=u.lens.y>.5f ? 0.f:t-172.22f;
    float3 amber=float3(1.42f,.51f,.09f),teal=float3(.025f,.73f,.66f);
    float3 rose=float3(1.18f,.038f,.29f),blue=float3(.14f,.25f,1.12f);
    float3 curtain=float3(.014f,.004f,.022f);
    float x=p.x+(.57f-p.y)*(.12f*sin(1.54f*p.x+move*.41f)+.21f*(fog-.48f));
    float fibre=x*53.f;
    float id=floor(fibre),v=hash(float2(id,32.4f));
    float wire=abs(fract(fibre)-.5f);
    float pile=exp2(-sq(wire)*148.f)+.29f*exp2(-sq(wire)*9.f);
    float strand=sin(x*7.1f+move*.38f)+.54f*sin(x*13.7f-move*.52f);
    float slip=p.y+.21f*strand+.29f*cos(move*.51f+1.7f*x)+.38f*(gauze-.5f);
    float weight=exp2(-11.f*slip*slip)+.24f*exp2(-4.f*sq(slip-.43f));
    curtain+=mix(rose,amber,smoothstep(-.5f,.52f,strand))*
             ((.074f+.78f*v*pile)*weight*(.69f+.32f*u.mid)+.021f*fog);
    curtain+=blue*powr(saturate(.35f-.31f*strand),4.f)*(.31f+u.high*.18f)*gauze;
    if(hook<.0001f)return curtain;

    float3 hall=float3(.006f,.005f,.014f);
    // A wet floor reflects the apertures. Distort only below the horizon.
    float floorY=p.y-.224f,reflected=smoothstep(.0f,.041f,floorY);
    float y=abs(floorY),reflectX=p.x+reflected*(gauze-.5f)*.14f;
    float smoke=.27f+.86f*fog+.55f*gauze;
    for(int j=0;j<4;j++){
        float i=float(j);
        float3 beam=j==0 ? rose:j==1 ? amber:j==2 ? teal:blue;
        float origin=(i-1.5f)*.342f;
        float axis=reflectX-origin;
        float wave=sin(move*.98f-i*1.57f);
        float opening=.043f+.094f*(.5f+.5f*wave);
        float w=abs(axis+.07f*y*wave)-opening;
        float gate=1.f-smoothstep(-.014f,.011f,w);
        float row=.57f+.43f*sq(sin(y*124.f));
        float print=(.16f+.33f*row)*gate+1.18f*exp2(-24000.f*sq(w));
        float sides=.10f*exp2(-46.f*sq(w));
        float door=(print+sides)*(1.f-smoothstep(.38f,.72f,y))*(.63f+.19f*u.mid+.27f*wave);
        // Thin fans sweep from apertures into haze over a full four bars.
        float distance=max(.0f,y-.025f);
        float tilt=.8f*sin(.45f*move+i*1.27f)+.39f*sin(.762f*move+i*.79f);
        float q=(axis-distance*tilt)/(.072f+.88f*distance);
        float tracks=abs(fract(4.34f*q+.5f)-.5f);
        float ray=(1.f-smoothstep(.014f,.082f,tracks))*exp2(-4.5f*sq(q));
        float fan=(.55f+u.high*.48f)*smoke*ray+.059f*smoke*exp2(-3.3f*sq(q));
        fan*=exp2(-1.47f*y);
        fan+=exp2(-480.f*sq(axis)-2800.f*sq(y-.022f))*(1.26f+.57f*u.low);
        hall+=beam*mix(door*smoke,fan,drums);
    }
    hall*=mix(1.f,.41f*exp2(-5.f*y)*(.65f+.55f*gauze),reflected);
    return mix(curtain,hall,hook);
}

kernel void tunakPrint(constant Drive &u [[buffer(0)]],
                       constant float2 &has [[buffer(1)]],
                       constant float4 *marks [[buffer(2)]],
                       constant float &softness [[buffer(3)]],
                       texture2d<float> paper [[texture(0)]],
                       texture2d<half,access::write> dst [[texture(1)]],
                       texture2d<float> clip [[texture(2)]],
                       texture2d<float> sea [[texture(3)]],
                       texture2d<float> ink [[texture(4)]],
                       texture2d<float> recent [[texture(5)]],
                       texture2d<float> distant [[texture(6)]],
                       uint2 id [[thread_position_in_grid]]) {
    float2 size=float2(dst.get_width(),dst.get_height());
    float2 uv=(float2(id)+.5f)/size;
    float aspect=size.x/size.y;
    float2 p=(uv-.5f)*float2(aspect,1);
    float t=u.air.z,position=u.air.x,still=u.lens.y;
    float4 motion=marks[2],meter=marks[3],shot=marks[4];
    float2 grainUV=float2(.75f,1.f);
    Field field{paper};
    // The single omitted the dhol interlude. In that stretch light
    // separates into the four inks, rejoining at the next measured verse.
    float split=smoothstep(172.22f,172.99f,t)*(1.f-smoothstep(216.4f,217.34f,t));
    float prologue=1.f-smoothstep(2.57f,3.62f,t);
    float clock=still>.5f ? 0.f:t;
    float2 breeze=turn(p*2.38f,-.24f)+float2(.064f,-.104f)*clock;
    float2 fold=field.noise(breeze*.86f).rg-.5f;
    float fog=field.cloud(breeze+fold*1.13f);
    float gauze=field.cloud(turn(breeze*1.8f,1.28f)-fold*1.6f+float2(.18f*clock,0.f));
    float edge=smoothstep(.26f,.99f,length(p*float2(1.f,1.46f)));
    float wing=smoothstep(.49f,.82f,abs(p.x)+.064f*(fog-.5f));
    float veil=saturate(wing+.32f*split+.74f*prologue);
    float footer=has.x*step(.05f,u.air.w)*(1.f-smoothstep(.044f,.23f,abs(uv.y-u.air.w)));
    float3 film=float3(0.f),light=float3(0.f);
    const float3 indigo=float3(.085f,.29f,.58f),jade=float3(.032f,.56f,.41f);
    const float3 vermilion=float3(1.35f,.115f,.035f),gold=float3(1.42f,.56f,.14f);
    // No need to sample either picture history or the blur kernel while
    // the source film has no matching shot.
    if(max(split,prologue)<1.f) {
        // Never stretch a 4:3 face to fill a wide screen. The outer sliver of
        // the frame turns into a luminous, unfocused wing of the same colour.
        float2 frame=p*grainUV*.881f+float2(.5f,.465f);
        // The print holds the final pose as the album rings on. Move in once
        // from the last flare towards the raised arms, keeping the horizon level.
        if(t>294.15f && still<.5f) {
            float travel=smoothstep(294.15f,303.65f,t);
            frame=mix(frame,float2(.504f,.055f),.202f*travel);
            frame.x+=.016f*sin(3.141593f*travel);
        }
        float2 f=emberGate(frame+fold*float2(.14f,.23f)*veil);
        float focus=max(emberPortrait(f,marks[0]),emberPortrait(f,marks[1]))*(1.f-veil);
        float3 main=clip.sample(imageLinear,f).rgb;
        float3 prior=recent.sample(imageLinear,f).rgb;
        float3 longAgo=distant.sample(imageLinear,f).rgb;
        // Do not drag the previous exposure across a hard cut. For the wide
        // dance shots the coloured cloth stays readable without a face mark.
        float settle=smoothstep(.032f,.21f,motion.w)*(1.f-still);
        float speed=smoothstep(.05f,.63f,length(main-prior)+.42f*length(main-longAgo))*settle;
        float chroma=max(max(main.r,main.g),main.b)-min(min(main.r,main.g),main.b);
        float cloth=smoothstep(.17f,.62f,chroma)*(1.f-veil);
        float quadrant=smoothstep(35.2f,42.f,t)*(1.f-smoothstep(282.f,288.f,t));
        float local=1.f-smoothstep(.28f,.66f,length((f-motion.xy)*float2(1.07f,.67f)));
        float figure=quadrant*max(.77f*cloth,.49f*local)*(.68f+.32f*speed);
        focus=max(focus,figure*(1.f-veil));
        float activity=saturate(.55f*motion.z+.65f*speed);
        float air=saturate(.33f+edge*.45f+(fog-.5f)*.56f+veil*.73f+.19f*activity+softness*.24f);
        air*=1.f-.91f*focus;
        float2 drag=(float2(.014f,-.019f)+fold*.058f+.043f*(motion.xy-.5f))*grainUV;
        float3 soft=0,excess=0;
        float2 needle=float2(.16f,.25f);
        for(int j=0;j<7;j++){
            needle=turn(needle,2.399963f);
            float2 a=grainUV*needle*sqrt(1.43f*float(j)+.4f);
            float2 k=emberGate(f+a*(.0035f+.016f*air+.061f*veil));
            float3 now=clip.sample(imageLinear,k).rgb;
            float3 last=recent.sample(imageLinear,emberGate(k+drag*.55f)).rgb;
            float3 broad=distant.sample(imageLinear,emberGate(f+drag*1.53f+a*(.049f+.108f*air+.09f*veil))).rgb;
            soft+=mix(now,last,.19f*speed*(1.f-focus))*(1.f/7.f);
            light+=broad*broad*(1.f/7.f);
            excess+=max(float3(0),last-now*.89f)*(1.f/7.f);
        }
        float purple=smoothstep(.08f,.53f,soft.b-soft.g);
        float coral=smoothstep(-.14f,.37f,soft.r-soft.g);
        float teal=smoothstep(.08f,.54f,soft.g-soft.r);
        float3 stain=mix(mix(indigo,jade,teal),mix(vermilion,gold,smoothstep(.01f,.41f,soft.g-soft.b)),coral);
        stain=mix(stain,float3(.64f,.075f,.38f),purple);
        float3 halo=mix(stain,meter.rgb,.37f);
        float3 deep=mix(float3(.006f,.013f,.022f),float3(.026f,.006f,.013f),coral);
        float3 negative=mix(soft,sqrt(max(light,0.f)),.14f+.44f*air);
        float clarity=clamp(.72f-.44f*air-.3f*softness,.09f,.95f)*(1.f-veil);
        float3 detail=clamp(main+(main-soft)*.13f*focus,0.f,1.f);
        float3 color=mix(negative,detail,mix(clarity,.98f,focus));
        float value=dot(color,float3(.25f,.63f,.12f));
        float3 corrected=mix(float3(value),color,.74f+.19f*focus);
        corrected*=mix(float3(.97f,.87f,.93f),float3(1.f,.99f,.99f),focus);
        film=emberDensity(corrected)*(.78f+.18f*focus-.21f*edge)+deep*.75f;
        film+=light*light*(.22f+.34f*fog)*(1.f-focus*.9f);
        film+=halo*sq(max(0.f,fog-.24f))*(.069f+.32f*wing+.09f*split);
        film+=excess*speed*(.29f+.17f*gauze)*(1.f-focus)*(.42f+halo);
        // Dry brush seams run along the changing outline of each sleeve.
        // The lift follows actual high-frequency motion, never a beat oscillator.
        float2 nib=grainUV*float2(.003f,-.0036f);
        float3 gradient=clip.sample(imageLinear,emberGate(f+nib)).rgb-clip.sample(imageLinear,emberGate(f-nib)).rgb;
        float brush=smoothstep(.12f,.71f,length(gradient))*smoothstep(.22f,.73f,activity);
        float path=gauze*.57f+.34f*p.y+.18f*(f.x-motion.x);
        float trace=1.f-smoothstep(.006f,.069f,abs(path-.15f-.43f*fract(motion.w*.55f)));
        film+=(.34f+gold)*brush*trace*(.22f+.55f*u.high)*(1.f-focus)*(1.f-wing);
        // Strands of colour follow the spinning surface in the original chorus.
        // Its rotation is tied to the shot clock, never an alternating flash.
        float dye=smoothstep(83.4f,85.1f,shot.x)*(1.f-smoothstep(103.f,104.6f,shot.x));
        if(dye>0.f && still<.5f) {
            float2 disk=(f-float2(.5f,.60f))*float2(1.28f,2.68f);
            float radius=length(disk);
            float arc=atan2(disk.y,disk.x)+radius*.63f-t*.71f;
            float rings=abs(fract(11.8f*radius+.08f*gauze+.15f*sin(arc*5.f))-.5f);
            float gleam=(1.f-smoothstep(.025f,.102f,rings))*smoothstep(.35f,.91f,sin(3.f*arc));
            float reflection=smoothstep(.41f,.68f,f.y)*smoothstep(-.03f,.19f,main.b-main.r);
            float amount=dye*cloth*reflection*(1.f-focus)*smoothstep(.42f,1.1f,radius)*(1.f-wing);
            film+=mix(stain,float3(1.f,.64f,.32f),.47f)*gleam*amount*(.36f+.55f*u.high);
        }
        // Carry a thin meteor trail across the three optical dips in the print.
        if(shot.x<24.6f && still<.5f) {
            float d=shot.x-(shot.x<13.f ? 8.14f:shot.x<20.f ? 17.92f:22.99f);
            float envelope=exp2(-sq(d)*2.37f);
            float2 a=turn(p-float2(-.14f,-.18f),shot.x<20.f ? -.34f:.49f);
            float2 r=float2(a.x-d*.69f,a.y+.07f*sin(a.x*3.f));
            float glimmer=exp2(-114.f*sq(r.x)-1230.f*sq(r.y));
            float trail=exp2(-sq(r.y)*877.f-7.f*sq(r.x+.25f))*(1.f-smoothstep(-.04f,.01f,r.x));
            film+=envelope*((.05f+.29f*fog)*mix(indigo,vermilion,gauze)+
                           gold*(glimmer*.75f+trail*(.08f+.25f*gauze)));
        }
    }
    if(split>0.f || prologue>0.f) {
        float3 silk=tumbiLights(p,t,fog,gauze,u);
        film=mix(film,silk,max(prologue,split));
    }
    film*=1.f-.27f*edge-.38f*wing;
    // The sea takes on the colour of the first robe. A slanting line of
    // incandescent salt travels out from the sun rather than a clock wipe.
    if(has.y>.5f) {
        float travel=smoothstep(.25f,.645f,position);
        float2 q=uv+fold*.017f*travel;
        float3 deepSea=emberDensity(sea.sample(imageLinear,q).rgb)*.58f;
        float2 centre=float2(.22f,.045f);
        float2 r=p-centre;
        float front=length(r*float2(.92f,1.31f))+.13f*r.y+.39f*(fog-.5f)+.27f*(gauze-.5f);
        float d=front-mix(-.38f,1.84f,travel);
        float fire=exp2(-d*d*34.f)*sin(travel*3.141593f);
        float3 ember=mix(vermilion,gold,smoothstep(.29f,.84f,gauze));
        float3 smoke=mix(deepSea,indigo*light*.66f,.42f*travel);
        film=mix(film,smoke,smoothstep(-.19f,.18f,d));
        film+=ember*fire*(.13f+.94f*max(0.f,gauze-.25f));
    }
    if(has.x>.5f){
        float2 sheet=p*float2(.5625f,1.f)*max(1.f,1.77f/aspect)+.5f;
        float a=ink.sample(imageLinear,sheet).r;
        float shade=ink.sample(imageLinear,sheet-float2(.0018f,.0038f)).r;
        float tooth=hash(floor(sheet*float2(1280,720)));
        film*=1.f-.34f*footer-.5f*shade;
        float3 leaf=mix(float3(1.44f,.66f,.24f),float3(2.01f,1.69f,1.07f),.67f+.33f*tooth);
        film=mix(film,leaf,a*(.91f+.09f*tooth));
    }
    dst.write(half4(half3(max(film,0.f)),1.h),id);
}
