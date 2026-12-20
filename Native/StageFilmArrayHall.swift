extension StageFilm {
    static let arrayHall = """
    float3 arenaShow(LaserRig rig,constant Drive &u,Field f){
        const float3 blue=float3(.013f,.61f,1.1f);
        const float3 ice=float3(.38f,1.01f,1.14f);
        const float3 red=float3(1.26f,.012f,.041f);
        float bar=tau*u.beat/8.0f;
        float sweep=sin(bar*.5f),arc=cos(bar*.5f);
        float chorus=.5f-.5f*cos(bar*.25f);
        float phase=smoothstep(.09f,.80f,chorus);
        float base=.62f+.53f*u.low+.33f*u.hit;
        float whisper=.36f+.53f*u.high+.23f*u.mid;
        float3 light=0;
        // The upper motor banks counter-rotate. The spread responds to the
        // hi-hats while the eight-beat sweep remains on the tempo clock.
        for(int side=-1;side<=1;side+=2) {
            float s=float(side);
            float3 head=float3(13.62f*s,10.83f,29.5f);
            float fan=.92f-.59f*phase+.12f*u.high;
            float intensity=whisper*(.45f+.55f*fan);
            light+=ice*rig.glow(head,.91f)*intensity;
            for(int i=0;i<13;i++) {
                float a=(float(i)-6.0f)/6.0f;
                float chase=.5f+.5f*cos(a*4.31f+bar*(s*.14f+.86f));
                float x=-s*(7.2f+7.37f*arc+a*fan*8.1f);
                float y=6.7f+2.1f*sweep+fan*a*6.8f;
                float beam=rig.beam(head,float3(x,y,2.55f+fan*a*1.34f),1.0f);
                light+=mix(blue,ice,sq(chase)*.56f)*beam*(1.1f+3.16f*sq(chase))*intensity;
            }
            // Four side towers pan red sheets through the upper lattice.
            for(int fixture=0;fixture<2;fixture++){
                float k=float(fixture);
                float3 source=float3(s*(11.34f-6.03f*k),1.63f,28.7f);
                float movement=.52f+.48f*sin(bar+.93f*k);
                float output=.25f+.61f*phase+.28f*movement;
                light+=red*output*rig.glow(source,.97f);
                for(int j=-2;j<=2;j++){
                    float a=float(j)*.5f;
                    float3 target=float3(s*(5.2f-10.4f*movement+a*(3.2f+5.2f*phase)),
                                         4.7f+5.25f*movement+a*(2.2f-1.15f*phase),6.2f+2.4f*k);
                    light+=red*rig.beam(source,target,.76f)*base*output*2.25f;
                }
            }
        }
        // A separate comb on the fly system performs a bar-length wipe
        // over the front rows, then converges in the center at phrase changes.
        for(int i=-7;i<=7;i++){
            float j=float(i),a=j/7.0f;
            float chase=pow(.5f+.5f*cos(a*4.9f-bar),2.0f);
            float3 source=float3(j*1.47f,9.08f,32.06f);
            float3 target=float3(a*(4.8f-12.8f*phase)+4.08f*sweep,
                                 4.4f+1.03f*cos(bar+a*2.66f)+2.5f*(.5f+.5f*arc),4.2f);
            float power=(.26f+.74f*phase)*(.56f+chase)*base;
            light+=ice*power*(rig.beam(source,target,.88f)*2.66f+.8f*rig.glow(source,.61f));
        }
        float2 r=rig.view.xy*7.1f+float2(u.t*.19f,-u.t*.14f);
        float fog=f.cloud(r+f.noise(r*.86f).xy*.76f);
        float dust=f.raw(r*51.3f);
        float veil=f.cloud(r*3.18f+float2(u.t*.31f,u.t*.18f)+fog*2.6f);
        return light*(.069f+fog*.55f+.53f*veil+.11f*dust);
    }
    kernel void arrayHall(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 eye=float3(3.67f*sin(t*.242f),2.43f+1.91f*(.5f+.5f*cos(t*.336f)),.93f*cos(t*.29f));
        float3 dir=ray(uv,float3(-eye.x*.035f,.157f+.047f*sin(t*.21f),1),.94f+.044f*sin(t*.29f),.025f*sin(t*.41f));
        const float3 steel=float3(.086f,.144f,.19f), cool=float3(.069f,.615f,.92f);
        const float3 ruby=float3(1.0f,.022f,.045f);
        float depth=(36.2f-eye.z)/dir.z;
        float3 wall=eye+dir*depth;
        float2 q=wall.xy;
        float chase=.5f+.5f*cos(q.x*.47f-u.beat*tau/8);
        float haze=f.cloud(dir.xy*6.6f+float2(-.24f*t,t*.16f));
        float beat=.37f+.29f*u.low+.21f*u.hit;
        float3 col=steel*.011f;
        // Dark slatted risers, the glints of catwalk rail and the rear LED wall.
        if(abs(q.x)<13.8f && q.y<9.1f && q.y>1.1f){
            float2 grid=abs(fract(q*float2(.59f,.62f))-.5f);
            float pores=.74f+.26f*f.raw(q*9);
            float slats=smoothstep(.036f,.068f,grid.x)*smoothstep(.045f,.089f,grid.y);
            float folds=pow(.5f+.5f*sin(q.x*1.47f+sin(q.y+t*.86f)+t),4.0f);
            col+=cool*pores*slats*(.004f+folds*.073f*chase)*beat;
            float column=floor(q.x*2.56f);
            float spectrum=.46f+.36f*sin(column*.34f-t*1.72f)+.18f*cos(column*.11f+t*.43f);
            float brights=pow(saturate(.5f+.5f*cos(column*.18f+u.beat*tau/8)),5.0f);
            float top=2.4f+spectrum*(2.13f+1.61f*u.low+1.42f*u.mid);
            float line=abs(fract(q.x*2.56f)-.5f);
            if(q.y<top && line<.12f) col+=cool*pores*(.034f+.24f*brights)*exp2(-sq((top-q.y)*1.55f));
            col+=ruby*smoothstep(.46f,.49f,grid.x)*exp2(-sq((q.y-2.7f)*.59f))*chase*.45f;
        }
        if(abs(q.x)<16.0f && q.y<1.06f){
            float seam=abs(fract(q.x*.53f)-.5f);
            col=steel*(.017f+.08f*step(seam,.021f));
            if(q.y>.93f)col+=ruby*.78f*beat;
            if(abs(q.y-.68f)<.032f && seam<.37f) col+=cool*.56f*beat;
        }
        // Backs of the fixture trays. Alternating pin lamps traverse the
        // gantry while a row of motor housings breaks up the straight rail.
        if(q.y>10.04f && q.y<11.83f && abs(q.x)<14.3f) {
            float cell=abs(fract(q.x*.911f)-.5f);
            float bulb=length(float2(cell,q.y-10.86f));
            float brace=min(abs(q.y-10.16f),abs(q.y-11.56f));
            float support=abs(cell*2.75f+q.y-11.56f);
            col=steel*(.02f+.38f*step(min(brace,support),.065f));
            if(bulb<.17f) col+=cool*(.041f+2.27f*pow(chase,13.0f));
        }
        if(abs(q.x)>14.2f && abs(q.x)<16.8f && q.y>2.2f && q.y<10.6f){
            float seam=abs(fract(q.y*1.36f)-.5f);
            col=steel*(.039f+.16f*step(seam,.052f));
        }
        float side=(copysign(18.4f,dir.x)-eye.x)/(dir.x+.00001f);
        if(side>0 && side<depth) {
            depth=side;
            float3 x=eye+dir*depth;
            float frame=abs(fract(x.z*.21f)-.5f);
            float2 edge=abs(fract(x.yz*float2(.42f,.71f))-.5f);
            col=steel*.027f*f.noise(x.zy*1.81f).r;
            if(frame<.046f || abs(x.y-6.31f)<.19f)col+=steel*.072f;
            if(abs(x.y-6.98f)<.056f && edge.y>.045f) col+=cool*.49f;
            if(abs(x.y-2.04f)<.06f && frame<.18f) col+=ruby*.93f;
            if(abs(x.y-8.8f)<1.58f){
                float crosswire=abs(frame*6.4f-x.y+7.14f);
                col+=steel*.21f*step(crosswire,.097f);
                col+=steel*.49f*step(abs(x.y-9.72f),.067f);
            }
            if(x.y<5.9f && x.y>2.7f) {
                float mesh=f.raw(x.zy*47);
                float rim=min(edge.y,edge.x);
                col=steel*(.14f*mesh+.28f*(1.0f-smoothstep(.0f,.065f,rim)));
                if(edge.y<.176f && abs(x.y-3.09f)<.06f)col+=ruby*.32f;
            }
        }
        if(eye.y+dir.y*depth>13.5f){
            depth=(13.5f-eye.y)/dir.y;
            float3 x=eye+dir*depth;
            float2 rack=abs(fract(x.xz*float2(.31f,.24f))-.5f);
            col=steel*(.009f+.06f*smoothstep(.042f,.12f,min(rack.x,rack.y)));
            if(rack.y<.016f && rack.x<.27f) col+=cool*.25f*chase;
            float ladder=abs(fract(x.x*.83f)-.5f);
            if(rack.y<.13f && (abs(rack.y-.08f)<.011f || ladder<.023f))col+=steel*.22f;
            if(rack.y<.027f && rack.x<.04f)col+=cool*.97f;
        }
        bool floorHit=eye.y+dir.y*depth<0;
        if(floorHit) {
            depth=-eye.y/dir.y;
            float2 xz=eye.xz+dir.xz*depth;
            float4 grain=f.noise(xz*float2(13,52));
            float2 wobble=(f.noise(xz*float2(3,8)).xy-.5f)*.054f+(grain.zw-.5f)*.083f;
            float3 normal=normalize(float3(wobble.x,1,wobble.y));
            float3 bounce=reflect(dir,normal);
            LaserRig mirror={float3(xz.x,0,xz.y),bounce,45-depth,1.56f/float(dst.get_height())};
            float joint=min(abs(fract(xz.x*.61f)-.5f),abs(fract(xz.y*.61f)-.5f));
            col=arenaShow(mirror,u,f)*(.12f+.22f*grain.x)*smoothstep(0.0f,.036f,joint);
            col+=(ruby*.013f+cool*.014f)*grain.y;
        }
        LaserRig rig={eye,dir,depth,1.18f/float(dst.get_height())};
        col+=arenaShow(rig,u,f);
        // Fixtures illuminate the same slow body of haze under the gantry.
        float aerial=exp2(-sq(dir.x*3.2f)-sq((dir.y-.22f)*5));
        float apron=exp2(-sq((dir.y+.013f)*12));
        float smoke=f.cloud(dir.xy*18.1f+t*.061f+haze*2.63f);
        col+=(cool*aerial*.073f+ruby*apron*.084f)*(.04f+.76f*haze+.65f*smoke)*beat
             *smoothstep(0.0f,26.0f,depth);
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
