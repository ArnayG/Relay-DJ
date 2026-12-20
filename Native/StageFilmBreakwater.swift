extension StageFilm {
    static let breakwater = """
    // Orbiting laser crown, violet side fans and a bank of narrow uplights.
    // The virtual camera under the waterline sees exactly the same fixtures.
    float3 harborLights(LaserRig rig,constant Drive &u,Field f) {
        const float3 jade=float3(.018f,1.19f,.419f);
        const float3 violet=float3(.438f,.071f,1.41f);
        const float3 moon=float3(.65f,.89f,1);
        const float3 gold=float3(1.11f,.51f,.16f);
        float bar=u.beat*tau/8;
        float motif=.5f+.5f*sin(bar*.25f-.9f);
        float spread=.5f+.5f*cos(bar*.5f+.64f);
        float wind=.51f+.43f*u.high+.24f*u.mid;
        float energy=.58f+.51f*u.low+.26f*u.hit;
        float3 source=float3(0,3.24f,42.5f);
        float3 light=jade*rig.glow(source,1.47f)*1.38f;
        float radius=8.5f+15.6f*spread+2.8f*u.low;
        for(int i=0;i<17;i++) {
            float a=tau*float(i)/17;
            float r=a+bar*.23f;
            float focus=.5f+.5f*sin(a*3.0f-bar);
            float3 end=source+float3(radius*cos(r)+5.6f*sin(bar*.29f),
                                      28.6f+5.2f*motif+4.5f*cos(r*2.0f),
                                      -12.4f+10.37f*sin(r));
            float trace=rig.beam(source,end,1.21f);
            float3 tint=mix(jade,moon,.52f*sq(focus));
            light+=tint*trace*(1.36f+3.1f*sq(focus))*energy;
        }
        for(int side=-1;side<=1;side+=2){
            float s=float(side);
            float3 launch=float3(s*21.3f,2.35f,45.2f);
            float pan=sin(bar*.56f)*.5f+.5f;
            float power=.73f+motif*.72f;
            light+=violet*rig.glow(launch,1.33f)*power*1.76f;
            for(int k=-5;k<=5;k++){
                float fan=float(k)*.2f;
                float yaw=fan*(.83f-.32f*motif)+.56f*pan+.23f;
                float3 target=launch+float3(-s*49.0f*sin(yaw),11.2f+14.4f*cos(yaw)+8.75f*fan,
                                            -20.6f+.84f*fan);
                float follow=pow(.5f+.5f*sin(bar-fan*4.5f),3.0f);
                light+=mix(violet,jade,.34f*motif*follow)*rig.beam(launch,target,1.52f)*
                       (1.25f+2.61f*follow)*power*wind;
            }
            // One independent fan on each pier drifts low across the haze.
            for(int j=-2;j<=2;j++) {
                float h=.5f*float(j);
                float3 pier=float3(s*13.0f,1.50f,39.0f);
                float3 hit=float3(s*(-22.0f+h*7.0f),4.6f+5.8f*pan+h*2.38f,22.0f);
                light+=jade*rig.beam(pier,hit,.98f)*wind*1.03f;
            }
        }
        for(int j=-6;j<=6;j++){
            float x=float(j),a=x*.62f;
            float chase=pow(.5f+.5f*cos(a-bar),4.0f);
            float3 pontoon=float3(x*4.19f,1.08f,41.8f);
            float3 aim=pontoon+float3(3.32f*cos(bar*.31f+a),12.2f+3.21f*sin(bar*.48f+a),.38f);
            float cone=rig.beam(pontoon,aim,4.7f)*.14f;
            light+=mix(gold,moon,spread)*(.19f+.64f*chase)*(rig.glow(pontoon,.68f)+cone);
        }
        float2 sky=rig.view.xy*4.28f;
        float billow=f.cloud(sky+float2(u.t*.16f,u.t*.04f));
        float rolling=f.cloud(sky*3.57f+billow+u.t*.15f);
        return light*(.075f+.97f*billow*rolling+.24f*billow);
    }
    kernel void breakwater(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 eye=float3(4.12f*sin(t*.154f),3.2f+1.01f*cos(t*.254f),.92f*cos(t*.28f));
        float3 dir=ray(uv,float3(-eye.x/42,.183f+.024f*sin(t*.37f),1),.817f,.019f*sin(t*.43f));
        float depth=190.0f;
        bool water=dir.y*153.0f < -eye.y;
        float gloss=1.0f;
        float2 waterPos=0;
        if(water) {
            waterPos=eye.xz-dir.xz*eye.y/dir.y;
            float2 flow=float2(-.31f*t,1.27f*t);
            float2 wind=f.noise(waterPos*float2(.65f,3.1f)+flow).xy-.5f;
            float2 detail=f.noise(waterPos*float2(2.1f,8.4f)+flow*2.3f).rg-.5f;
            float2 wrinkle=f.noise(waterPos*float2(6.3f,19.3f)+flow*3.7f).ba-.5f;
            float2 normal=(wind+.61f*detail+.27f*wrinkle)*float2(.038f,.15f);
            dir=reflect(dir,normalize(float3(normal.x,1,normal.y)));
            eye.y=-eye.y;
            gloss=.13f+.36f*sq(.5f+wind.x)+.24f*detail.y;
        }
        float2 sky=dir.xy/max(.2f,dir.z);
        float2 field=sky*float2(2.82f,6.34f);
        float plume=f.cloud(field+float2(t*.082f,-t*.035f));
        float cloud=f.cloud(field*3.52f+1.69f*plume+t*.125f);
        float bank=exp2(-sq((sky.y-.13f)*4.43f));
        float twilight=exp2(-sq(sky.y*7.61f));
        float3 col=mix(float3(.003f,.003f,.013f),float3(.097f,.026f,.19f),bank);
        col+=float3(.39f,.072f,.034f)*twilight*(.07f+sq(sky.x));
        col*=.19f+.87f*plume*cloud;
        float2 stars=sky*197.0f;
        float seed=hash(floor(stars));
        if(seed>.985f)col+=float3(.34f,.42f,.57f)*exp2(-sq(length(fract(stars)-.5f)*6))*(.29f+.76f*plume);
        // Parallax among the unlit and occupied floors of three shorelines.
        for(int row=0;row<3;row++){
            float rz=156.0f-29.0f*float(row);
            float2 v=eye.xy+sky*(rz-eye.z);
            float block=floor(v.x*.27f+13.0f*float(row));
            float h=1.68f+(17.6f-6.44f*float(row))*sq(hash(float2(block,row+1)));
            float setback=fract(v.x*.27f);
            if(v.y<h && setback>.079f) {
                float2 window=v*float2(1.49f,1.76f);
                float2 edge=abs(fract(window)-.5f);
                float lit=hash(floor(window)+37.26f*float(row));
                float glow=step(.73f,lit)*(1-smoothstep(.10f,.31f,edge.x))*(1-smoothstep(.07f,.31f,edge.y));
                float3 hue=mix(float3(.23f,.4f,.51f),float3(.79f,.33f,.11f),hash(float2(block+3,row)));
                col=(.021f-.009f*float(row))*float3(1.1f,.73f,1.47f)+hue*glow;
                if(v.y<h && v.y>h-.31f && setback>.46f && setback<.62f) col+=float3(.57f,.021f,.007f);
            }
        }
        float2 pier=eye.xy+sky*(42-eye.z);
        float foreshore=exp2(-sq((pier.y-1.1f)*.51f));
        if(abs(pier.x)<31.0f && pier.y<.91f) {
            col=float3(.001f,.002f,.004f);
            if(pier.y>.748f && fract(pier.x*.39f)<.75f) col+=float3(.57f,.24f,.071f);
            if(pier.y>.31f && pier.y<.46f) col+=float3(.064f,.034f,.36f);
        }
        if(abs(pier.x)<8.6f && pier.y<2.82f) {
            col=float3(.003f,.007f,.008f);
            if(fract(pier.x*1.19f)<.24f && pier.y>1.07f)col+=float3(.018f,.37f,.19f)*(.3f+u.mid);
        }
        LaserRig rig={eye,dir,depth,1.06f/float(dst.get_height())};
        col+=harborLights(rig,u,f);
        col+=float3(.013f,.061f,.099f)*foreshore*plume;
        col+=float3(.018f,.24f,.092f)*exp2(-sq(pier.x*.163f)-sq((pier.y-5.4f)*.31f))*sq(cloud)*(.22f+u.mid);
        if(water) col=col*gloss+float3(.001f,.002f,.004f)*f.raw(waterPos*22);
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
