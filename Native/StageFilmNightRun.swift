extension StageFilm {
    static let nightRun = """
    // Traverse the street grid from the curb outward. Window occupancy,
    // ceiling lamps and signage are attached to buildings in world space.
    float3 cityBlock(float3 ro,float3 rd,constant Drive &u,Field f,thread float &distance) {
        float sid=rd.x<0?-1:1;
        float3 eye=float3(ro.x*sid,ro.y,ro.z);
        float3 v=float3(max(abs(rd.x),.0001f),rd.y,max(rd.z,.0001f));
        float t=max(0.0f,(8.0f-eye.x)/v.x);
        float2 unit=float2(12.4f,15.1f);
        float2 base=float2(8,0);
        float2 cell=floor((eye.xz+v.xz*(t+.0003f)-base)/unit);
        float2 pitch=unit/v.xz;
        float2 next=(base+(cell+1.0f)*unit-eye.xz)/v.xz;
        float rise=exp2(-sq(rd.y*6.3f));
        float cloud=f.cloud(rd.xy*4.37f+u.t*.061f);
        float3 sky=mix(float3(.012f,.018f,.031f),float3(.17f,.051f,.067f),rise)*(.41f+cloud);
        for(int i=0;i<21 && t<distance;i++){
            float2 origin=base+cell*unit;
            float4 record=f.noise(cell+float2(121*sid,43));
            float2 size=unit*float2(.79f+.2f*record.x,.76f+.225f*record.y);
            float2 lo=origin+(unit-size)*.5f;
            float2 hi=lo+size;
            float2 near=(lo-eye.xz)/v.xz;
            float2 far=(hi-eye.xz)/v.xz;
            float height=7.4f+66.7f*sq(record.z);
            float d=max(near.x,near.y);
            float3 p=eye+v*d;
            if(d>0 && d<distance && d<min(far.x,far.y) && p.y<height) {
                distance=d;
                bool corner=near.y>near.x;
                float q=corner?p.x-lo.x:p.z-lo.y;
                float span=corner?size.x:size.y;
                float edge=min(q,span-q);
                float2 window=float2(q*(.39f+.37f*record.g),p.y*(.27f+.11f*record.x));
                float2 pane=abs(fract(window)-.5f);
                float2 noiseCoord=floor(window)+record.xy*83;
                float tenant=hash(noiseCoord);
                float occupied=step(.53f,tenant);
                float blinds=abs(fract(p.y*4.2f)-.5f);
                float erosion=f.raw(float2(q,p.y)*27);
                float cover=(1-smoothstep(.33f,.43f,pane.x))*(1-smoothstep(.24f,.35f,pane.y));
                float3 room=mix(float3(.31f,.68f,.87f),float3(1,.62f,.23f),.63f*sq(record.w)+.37f*tenant);
                float2 xy=float2(q,p.y);
                float stain=.49f+.53f*f.cloud(xy*float2(.21f,.61f));
                float2 brick=xy*float2(2.1f,4.51f);
                brick.x+=.5f*floor(brick.y);
                float rib=step(.06f,min(fract(brick.x),fract(brick.y)));
                float facade=.63f+.24f*rib+.15f*erosion;
                float3 body=float3(.006f,.011f,.016f)*(corner?1.38f:.48f)*(.71f+.58f*erosion);
                body*=stain*facade*(.47f+record.w);
                float divider=abs(fract(window.x*2.0f)-.5f);
                float lamp=exp2(-sq((fract(window.y)-.724f)*24));
                float shadow=smoothstep(.19f,.69f,fract(window.y)+.33f*tenant);
                float slat=mix(shadow,blinds*1.23f+.34f,record.z);
                float louvre=smoothstep(.016f,.042f,divider);
                float desk=f.raw(floor(window*float2(4,5)));
                body+=room*cover*occupied*(.034f+.29f*hash(noiseCoord+13))*louvre*(slat+.35f*lamp)*(.51f+.69f*desk);
                body+=room*cover*(.019f*f.raw(xy*2.6f)+.007f*stain);
                body+=float3(.039f,.062f,.091f)*smoothstep(.42f,.5f,pane.y)*record.x;
                if(edge<.19f) body*=.18f;
                float brand=hash(float2(cell.y*1.86f,sid));
                float3 neon=record.x<.59f?float3(1.6f,.019f,.12f):float3(.026f,.61f,.97f);
                if(brand>.77f)neon=mix(float3(1,.45f,.089f),float3(1,.94f,.61f),record.z);
                float pulse=.39f+.35f*u.mid+.26f*u.hit;
                if(p.y<4.33f) {
                    float mullion=abs(fract(q*1.15f)-.5f);
                    body*=.23f;
                    float glass=abs(fract(q*.24f)-.50f);
                    if(p.y<2.88f && p.y>.56f && mullion>.032f && edge>.15f){
                        float2 inside=xy+v.zy*.31f;
                        float4 signs=f.noise(inside*float2(4.3f,3.83f));
                        float shelf=abs(fract(inside.y*2)-.5f);
                        float lamp=exp2(-sq((p.y-2.77f)*26));
                        float window=sq(record.g)*(.071f+.32f*signs.x+.29f*lamp);
                        if(glass>.094f)window*=.44f+1.61f*step(shelf,.046f);
                        if(brand<.19f)window*=.12f+.63f*step(fract(p.y*9.5f),.57f);
                        body+=room*window*signs.y+neon*(.041f+.031f*signs.z)*exp2(-sq((q-span*.5f)*.31f));
                        if(glass<.018f||abs(p.y-2.20f)<.032f)body*=.18f;
                    }
                    if(p.y>3.04f && p.y<3.81f && edge>.48f){
                        float rim=min(p.y-3.04f,3.81f-p.y);
                        float strip=step(fract(q*.23f),.78f)*step(abs(p.y-3.44f),.046f);
                        float louver=step(fract(q*7.61f),.36f)*step(rim,.19f);
                        body+=neon*pulse*(.074f+.74f*strip+.28f*louver+.27f*step(rim,.037f));
                    }
                    if(p.y<.25f && p.y>.18f && edge>.46f)body+=neon*.13f;
                } else if(q<1.45f && p.y<min(height-.26f,9.7f+record.y*14.0f) && record.r>.37f) {
                    float line=abs(fract(p.y*.74f)-.5f);
                    float framed=min(q,1.45f-q);
                    float pipe=step(abs(framed-.33f),.046f)*step(line,.46f);
                    float grate=step(fract(p.y*6),.34f)*step(.31f,framed);
                    body=neon*(.106f+.82f*step(framed,.061f)+.76f*pipe+.23f*grate)*pulse+pipe*.13f;
                } else if(edge<.131f && record.g>.66f && p.y>5.51f){
                    body+=room*.16f;
                } else if(height-p.y<.25f) {
                    body+=neon*(.31f+.62f*record.w);
                }
                return body;
            }
            if(next.x<next.y){cell.x+=1;t=next.x;next.x+=pitch.x;}
            else{cell.y+=1;t=next.y;next.y+=pitch.y;}
        }
        return sky;
    }
    kernel void nightRun(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        Field f={tiles};
        float t=u.t;
        float3 eye=float3(1.71f*sin(t*.191f),1.19f+.18f*cos(t*.271f),t*6.71f);
        float3 dir=ray(uv,float3(-eye.x*.033f,.10f+.018f*cos(t*.34f),1),.862f,.028f*cos(t*.286f));
        float3 ro=eye,rd=dir;
        float3 street=0;
        float prior=0,wet=0;
        if(dir.y<-.005f) {
            float d=-eye.y/dir.y;
            float3 floorPoint=eye+dir*d;
            if(abs(floorPoint.x)<7.89f) {
                ro=floorPoint;
                prior=d;
                float2 q=ro.xz;
                float4 bits=f.noise(q*float2(21,54));
                float4 flow=f.noise(q*float2(4.1f,13)+bits.xy*.68f);
                float water=smoothstep(.16f,.66f,f.cloud(q*float2(.68f,1.07f)+flow.xy*.22f));
                float2 slope=((bits.zw-.5f)*.068f+(flow.xy-.5f)*.08f)*(1.2f-water*.78f);
                slope*=1.0f-smoothstep(7.0f,72.0f,d);
                rd=reflect(dir,normalize(float3(slope.x,1,slope.y)));
                rd.y=max(.004f,rd.y);
                float grit=f.raw(q*73.0f);
                wet=(.12f+.53f*water)*(.68f+grit*.51f);
                float dashed=smoothstep(.62f,.67f,fract(q.y/6.41f));
                float stripe=abs(abs(q.x)-3.62f);
                float lines=(1.0f-smoothstep(.042f,.072f,stripe))*dashed;
                float center=step(abs(abs(q.x)-.10f),.043f);
                float curb=step(abs(abs(q.x)-6.64f),.081f);
                street=float3(.009f,.014f,.022f)*(grit+.16f);
                street+=(float3(.22f,.29f,.32f)*(lines+curb)+float3(.33f,.144f,.017f)*center)*(.21f+.72f*grit);
                street*=1.0f-smoothstep(24.0f,74.0f,d);
            }
        }
        float distance=250.0f;
        float3 col=cityBlock(ro,rd,u,f,distance);
        float3 glare=0;
        const float3 sodium=float3(1.35f,.55f,.19f),xenon=float3(.29f,.72f,1.11f);
        float row=floor(ro.z/14.0f)+1;
        for(int j=0;j<10;j++){
            float k=row+float(j);
            float d=(k*14.0f-ro.z)/rd.z;
            if(d>distance)break;
            float3 p=ro+d*rd;
            float x=abs(p.x);
            float pole=min(abs(x-7.04f),abs(p.y-6.61f)*.8f+max(0.0f,5.18f-x));
            float3 tint=p.x>0?sodium:xenon;
            float2 a=float2(x-5.32f,p.y-6.59f);
            float spot=exp2(-sq(length(a*float2(1.6f,4.3f))));
            float halo=exp2(-sq(length(a)*.73f))*.31f;
            float streak=exp2(-sq(a.y*9.1f)-sq(a.x*.3f))*.73f;
            float fog=exp2(-sq((x-5.3f)*.42f)-sq((p.y-4.6f)*.29f));
            float flick=.71f+.22f*u.low+.12f*sin(k*2.6f-u.beat*tau/8);
            glare+=tint*(spot*6.6f+halo+streak+fog*.026f)*exp(-.036f*d)*flick;
            if((pole<.072f && p.y<6.68f && x<7.13f) || (x>6.88f && x<7.26f && p.y<1.03f)){
                col=float3(.009f,.011f,.016f);
                distance=d;
                break;
            }
        }
        float vapor=f.cloud(dir.xy*5.8f+float2(t*.147f,t*.08f));
        float fog=(1.0f-exp(-.012f*(distance+prior)))*(.27f+.8f*vapor);
        float3 haze=mix(float3(.061f,.029f,.054f),float3(.013f,.054f,.092f),smoothstep(-.3f,.38f,dir.x));
        col=mix(col,haze,fog)+glare;
        if(prior>0)col=col*wet+street;
        float2 sight=rd.xy/max(.05f,rd.z);
        for(int i=0;i<11;i++){
            float a=float(i);
            float2 pos=float2((hash(float2(a,18))-.5f)*.126f,.009f*sin(1.7f*a));
            float delta=length(sight-pos);
            col+=(pos.x<0?sodium:float3(1.6f,.027f,.019f))*exp2(-sq(delta*207.0f))*.97f;
        }
        // Fine rain drifts across three independent depth planes.
        for(int i=1;i<=3;i++){
            float layer=float(i);
            float2 q=uv*float2(23.0f,6.4f)*layer+float2(t*.16f,t*(2.4f+layer*.7f));
            float2 trail=fract(q)-.5f;
            float seed=hash(floor(q)+layer);
            float streak=exp2(-sq((trail.x+trail.y*.29f)*63)-sq(trail.y*5.8f));
            col+=pow(seed,3.0f)*streak*(.016f+.031f*u.high)*xenon;
        }
        dst.write(half4(half3(clamp(col,0.0f,64.0f)),0),p);
    }

    """
}
