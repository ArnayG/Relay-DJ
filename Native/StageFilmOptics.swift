extension StageFilm {
    // All scenes produce linear, high dynamic range light. Two successively
    // downsampled highlights spread before the final exposure and grain pass.
    static let optics = """
    #include <metal_stdlib>
    using namespace metal;

    struct Drive {
        float t, beat, hit, fader, low, mid, high, pulse;
        float4 lens, key, fill, air;
    };
    constexpr sampler repeatLinear(coord::normalized,address::repeat,filter::linear);
    constexpr sampler imageLinear(coord::normalized,address::clamp_to_edge,filter::linear);
    constant float tau=6.28318530718f;
    float sq(float a){return a*a;}
    float2 turn(float2 p,float angle){
        float c=cos(angle),s=sin(angle);
        return float2(c*p.x-s*p.y,s*p.x+c*p.y);
    }
    float2 domain(uint2 xy,texture2d<half,access::write> dst,constant Drive &u) {
        float2 size(dst.get_width(),dst.get_height());
        float2 film=(float2(xy)+0.5f-size*0.5f)*float2(1,-1)/size.y;
        return turn(film,u.lens.z)*(1.0f+u.lens.w)+u.lens.xy;
    }
    float3 ray(float2 uv,float3 target,float focal,float roll){
        uv=turn(uv,roll);
        float3 f=normalize(target),r=normalize(cross(float3(0,1,0),f));
        return normalize(f*focal+r*uv.x+cross(f,r)*uv.y);
    }
    float hash(float2 xy) {
        float3 p=fract(xy.xyx*float3(.1031f,.1030f,.0973f));
        p+=dot(p,p.yzx+33.33f);
        return fract((p.x+p.y)*p.z);
    }
    // One premultiplied ink plate, sampled in the same crop as the
    // negative. Develop the pigment before the lyric and bloom passes.
    float3 wristPrint(float3 film,texture2d<float> plate,float2 q,float opacity) {
        float4 paint=plate.sample(imageLinear,q);
        float2 cell=floor(q*float2(1040.f,660.f));
        float absorb=opacity*(.82f+.18f*hash(cell));
        float3 rgb=paint.rgb*(1.38f+.39f*paint.a);
        return film*(1.f-.74f*paint.a*absorb)+rgb*absorb;
    }
    float handFocus(float2 uv,float4 mark,float aspect) {
        float2 a=(uv-mark.yz)*float2(aspect,.86f)/max(.10f,mark.w);
        float head=length(a);
        float body=length((a-float2(0,.58f))*float2(1.f,.72f));
        float clear=1.f-smoothstep(.21f,.63f,head);
        float coat=.52f*(1.f-smoothstep(.16f,1.06f,body));
        return mark.x*max(clear,coat);
    }
    struct Field {
        texture2d<float> tiles;
        float4 noise(float2 p) const {
            float2 a=fract(p);
            return tiles.sample(repeatLinear,(floor(p)+a*a*(3.0f-2.0f*a)+0.5f)/512.0f);
        }
        float raw(float2 p) const {
            return tiles.sample(repeatLinear,(p+0.5f)/512.0f).x;
        }
        float cloud(float2 p) const {
            float n=noise(p).r*0.54f;
            p=turn(p*2.03f,0.91f);
            n+=noise(p).g*0.26f;
            p=turn(p*2.01f,0.91f);
            n+=noise(p).b*0.13f;
            p=turn(p*2.03f,0.91f);
            return n+noise(p).a*0.07f;
        }
    };

    kernel void bloom(texture2d<half> src [[texture(0)]],
                      texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
        float2 uv=(float2(p)+0.5f)/float2(dst.get_width(),dst.get_height());
        float2 pixel=1.0f/float2(src.get_width(),src.get_height());
        half3 sum(0);
        for(int y=-3;y<=3;y+=2) for(int x=-3;x<=3;x+=2){
            float w=((abs(x)==1)?0.375f:0.125f)*((abs(y)==1)?0.375f:0.125f);
            sum+=src.sample(imageLinear,uv+float2(x,y)*pixel).rgb*half(w);
        }
        dst.write(half4(sum,1),p);
    }
    half3 diffuseLight(texture2d<half> tex,float2 uv){
        const float2 px=1.4f/float2(tex.get_width(),tex.get_height());
        half3 sum=tex.sample(imageLinear,uv).rgb*0.25h;
        for(int i=0;i<6;i++){
            const float a=float(i)*1.0471975512f;
            sum+=tex.sample(imageLinear,uv+px*float2(cos(a),sin(a))).rgb*0.125h;
        }
        return sum;
    }
    // Cue ornaments in scene-linear light. The shutter follows the local
    // source beat and freezes with the transport. One branch per camera.
    float3 directedLight(float3 col,float2 p,constant Drive &u){
        float phase=u.air.y*7.63f, t=u.t+phase;
        int mode=int(u.air.x);
        float strength=u.key.w;
        float3 tint=u.key.rgb;
        float3 lit=u.fill.rgb;
        float l=dot(col,float3(.24,.65,.11));
        float3 chroma=mix(tint,lit,smoothstep(.018f,.45f,l));
        col*=1.0f+strength*1.7f*(chroma-float3(.51f));
        col=mix(col,chroma*l,strength*.43f);
        col+=lit*min(l,.44f)*u.air.z*.49f;
        if(mode==5){
            float mono=dot(col,float3(.30,.56,.14));
            col=mix(col,mono*float3(.96,.99,1.06),.86f);
        } else if(mode==6){
            // Projected stills advance one gate every fourth beat.
            float gate=tau*fract(u.beat/4.0f);
            float scan=sin(gate*.5f);
            float strip=1.0f-smoothstep(.002f,.013f,abs(abs(p.y)-.441f));
            float holes=1-smoothstep(.19f,.24f,abs(fract(16*p.x+phase+scan*.4f)-.5f));
            col*=1-.53f*smoothstep(.403f,.424f,abs(p.y));
            col+=lit*(strip*holes*.18f+.085f*sq(1-scan)*exp2(-16*abs(p.x-.67f)));
        } else if(mode==8){
            float x=.47f*sin(t*.37f+u.beat*.11f);
            for(int i=-1;i<=1;i+=2){
                float s=float(i);
                float line=p.x-.43f*s-(.46f-p.y)*(x-.42f*s);
                float density=exp2(-sq(line)*20.0f)+.39f*exp2(-sq(line)*268.0f);
                col+=mix(tint,lit,.5f+.5f*s)*density*(.022f+.034f*u.mid+.041f*u.hit);
            }
        } else if(mode==1 || mode==2 || mode==3 || mode==4) {
            bool rain=mode==1, petal=mode==3, ember=mode==2;
            for(int i=0;i<2;i++){
                float z=float(i);
                float2 q=p+(phase+z*3.2f);
                float drift=sin(t*.27f+z*.43f);
                if(rain){
                    q.x+=q.y*.29f;
                    q=q*float2(57,9)*(1+z*.42f);
                    q.y+=t*(7.3f+z*2.1f);
                }else{
                    q+=float2(drift*.06f+t*.011f,t*(ember?-.19f:petal?.087f:.027f)*(1+z*.54f));
                    q*=petal?7+z*4:14+z*8;
                }
                float2 cell=floor(q);
                float a=hash(cell),b=hash(cell+11.7f);
                float2 off=fract(q)-.5f-(float2(a,b)-.5f)*.57f;
                float bright=0;
                if(rain){
                    bright=exp2(-sq(off.x*18)-sq(off.y*5))*.135f;
                }else if(petal){
                    off=turn(off,t*(a*3.3f+1.9f)+b*tau);
                    float2 shape=off*float2(11,16+21*abs(cos(t*2+b*tau)));
                    bright=.76f*(1-smoothstep(.35f,.94f,dot(shape,shape)));
                }else{
                    float2 q2=off*float2(48-22*z,ember?19:46);
                    bright=exp2(-dot(q2,q2))*(.23f+.72f*sq(sin(t*1.22f+a*tau)));
                }
                float3 glow=ember?float3(1.76,.38,.063):mix(tint,lit,b);
                col+=glow*bright*smoothstep(.34f,.72f,a)*(.56f+.48f*u.high);
            }
        }
        return col;
    }
    kernel void printFilm(constant Drive &u [[buffer(0)]],device uchar4 *dst [[buffer(1)]],
              texture2d<half> light [[texture(0)]],texture2d<half> halo [[texture(1)]],
              texture2d<half> glare [[texture(2)]],uint2 p [[thread_position_in_grid]]) {
        float2 size(light.get_width(),light.get_height()),uv=(float2(p)+.5f)/size;
        float2 q=uv-.5f;
        // The reflection cuts across the lens, keeping vertical scale.
        if(u.key.w>0 && u.air.x==7){
            float seam=.19f*sin(u.beat*.18f+u.air.y*tau);
            uv.x=.5f+seam-abs(q.x-seam);
            uv.x=abs(uv.x);
        }
        float2 fringe=q*dot(q,q)*.0035f;
        float3 x=float3(light.sample(imageLinear,uv).rgb);
        x.r=light.sample(imageLinear,uv+fringe).r;
        x.b=light.sample(imageLinear,uv-fringe).b;
        // The rotor travels through a shallow focus rack. The last linear
        // channel gives its circle of confusion in sensor pixels.
        float coc=light.read(p).a;
        if(coc>.1f){
            float3 gathered=x;
            for(int i=0;i<12;i++){
                float a=float(i)*2.39996323f;
                float2 disc=float2(cos(a),sin(a))*sqrt((float(i)+.5f)/12.0f);
                gathered+=float3(light.sample(imageLinear,uv+disc*coc/size).rgb);
            }
            x=gathered/13.0f;
        }
        float3 nearField=float3(diffuseLight(halo,uv));
        float3 farField=float3(diffuseLight(glare,uv));
        x=x*.92f+nearField*.065f+farField*float3(.09f,.078f,.07f);
        x=max(x,0.0f)*(1.0f-.92f*dot(q,q));
        // Deck change warms the source lights without tinting black.
        x*=1.0f+(u.fader-.5f)*float3(.16f,.028f,-.17f);
        if(u.key.w>0)x=directedLight(x,q*float2(size.x/size.y,1),u);
        // Filmic toe, shoulder and a slight highlight washout.
        x=(x*(2.51f*x+.03f))/(x*(2.43f*x+.59f)+.14f);
        float luma=dot(x,float3(.21f,.71f,.08f));
        x=mix(x,float3(luma),.055f+.19f*smoothstep(.62f,1.0f,luma));
        float grain=(hash(float2(p)+fract(floor(u.t*23.0f)*.31723f)*61.0f)-.5f);
        float3 display=pow(saturate(x),float3(.45454545f));
        display+=.010f+grain*(.018f+.038f*sqrt(max(0.0f,luma)));
        dst[p.y*light.get_width()+p.x]=uchar4(uchar3(saturate(display.bgr)*255.0f+.5f),255);
    }

    """
}
