extension StageFilm {
    // A first-hit ocean surface and curved shoreline in metres. Palm fronds,
    // the anchored sloop and the offshore hills use the same moving lens.
    static let cove = """
    constant float3 coveLight=float3(1.67f,.76f,.29f);
    constant float3 coveSun=float3(-.511f,.118f,.851f);

    struct CoveCamera {
        Field f;
        float3 eye,view;
        float t,energy,shimmer,pixelAngle;

        float3 sky(float3 v,bool reflected) const {
            float h=max(.0f,v.y);
            float sun=saturate(dot(v,coveSun));
            float3 upper=float3(.017f,.125f,.278f);
            float3 blush=float3(.72f,.24f,.109f);
            float3 clear=mix(blush,upper,smoothstep(.005f,.42f,h));
            float warmth=pow(sun,11.0f);
            clear+=coveLight*(.158f+.644f*warmth)*exp2(-sq(h*5.66f));
            float angular=length(v-coveSun);
            if(!reflected){
                // Low banks of marine cloud and a much higher layer of cirrus
                // advect independently. A second sample shadows the lit edges.
                float2 q=v.xz/max(.091f,h+.062f);
                float2 sky=q*float2(.871f,1.74f)+float2(t*.027f,16.84f);
                float vapour=f.cloud(sky);
                float contour=f.cloud(sky*2.71f+vapour*1.53f+float2(t*.012f,0));
                float fill=.67f*vapour+.33f*contour;
                float cloud=smoothstep(.469f,.717f,fill)*smoothstep(.017f,.096f,h);
                float shade=f.cloud(sky+float2(.13f,-.36f));
                float3 under=mix(float3(.104f,.079f,.138f),float3(.501f,.204f,.145f),1-smoothstep(.036f,.41f,h));
                under*=.47f+shade*.81f;
                float rim=exp2(-sq((fill-.527f)*21.0f));
                float3 edged=under+coveLight*(.13f+.75f*warmth)*rim;
                clear=mix(clear,edged,cloud);
                float2 high=q*float2(1.53f,9.16f)-t*.016f;
                float streak=smoothstep(.47f,.81f,f.cloud(high));
                clear+=float3(.49f,.302f,.187f)*streak*(.31f+.38f*warmth)*(1-cloud);
            }
            clear+=coveLight*(.247f+.132f*energy)*exp2(-sq(angular*3.27f));
            if(!reflected) {
                clear+=coveLight*(1.96f*exp2(-sq(angular*19.1f))+19.0f*(1-smoothstep(.026f,.028f,angular)));
            }
            // Three atmospheric distances keep the profile readable as the
            // camera looks across the water and down the crescent of beach.
            float bearing=v.x/max(.11f,v.z);
            if(bearing<-.517f || h>.39f)return max(0.0f,clear*.84f);
            float raised=smoothstep(-.517f,.37f,bearing);
            float foothill=f.cloud(float2(7.18f*bearing,141.6f));
            float peak=f.cloud(float2(14.11f*bearing,78.2f));
            float base=f.noise(float2(51.86f*bearing,3.7f)).r;
            float island=smoothstep(.0f,.29f,.25f-abs(bearing+.131f));
            float ridge=raised*(.037f+.103f*peak+.174f*foothill+.012f*base)+island*.051f;
            float crags=.007f*(f.raw(float2(117.0f*bearing,178.13f))-.5f);
            ridge+=raised*crags;
            float height=raised*(.023f+.079f*foothill+.045f*peak-crags);
            float nearline=smoothstep(-.03f,.62f,bearing)*(.04f+.05f*base+.03f*foothill);
            float3 mist=float3(.52f,.234f,.143f)+coveLight*warmth*.34f;
            if(h<ridge)clear=mix(float3(.139f,.097f,.128f),mist,.37f+.31f*peak);
            if(h<height)clear=mix(float3(.039f,.078f,.099f),mist,.17f+.23f*foothill);
            if(h<nearline)clear=float3(.063f,.098f,.092f)*(.58f+.63f*base)+mist*.11f;
            return max(0.0f,clear*.84f);
        }

        float curve(float z) const {
            return .86f*sin(z*.121f+2.23f)+.38f*sin(z*.336f+.57f)-.008f*max(.0f,z);
        }
        float sandHeight(float x,float z) const {
            return x*.087f+.012f*sin(z*.816f+x*2.42f)+.009f*cos(x*3.13f-z*1.73f);
        }
        float wave(float x,float z) const {
            // Long wind-driven swell, short cross chop and a compressed
            // leading edge. Oscillation flattens into sheet wash on the sand.
            float surge=.089f*sin(.659f*t-.182f*z)+.046f*cos(t*1.074f+.307f*z)+.048f;
            float wash=0;
            if(x>-3.17f){
                wash=.015f*sin(1.76f*z+t*.66f-x*.3f)+.011f*sin(z*3.23f-t*1.04f+x*1.24f);
                wash+=.0074f*sin(z*6.17f+x*.97f+t*1.52f+.37f*cos(z*4.53f-t*.61f));
                wash+=.0039f*cos(z*12.84f+x*2.19f+.87f*sin(t*1.18f+z*7.37f))+.0012f*sin(z*32.1f+x*3.67f-t*2.18f);
                if(x>.39f)return surge+wash;
            }
            float phase=x*1.071f-z*.167f-t*1.49f+.47f*sin(.74f*z+.16f*t);
            float crest=.5f+.5f*sin(phase-.64f*cos(phase));
            float back=sin(.561f*x+.184f*z-.79f*t+.63f*sin(.34f*z));
            float ruffle=sin(2.61f*x+.996f*z-2.31f*t)+.47f*cos(4.72f*x-1.51f*z-2.31f*t);
            float shoal=1-smoothstep(-3.17f,.39f,x);
            return surge+(1-shoal)*wash+shoal*(.203f*sq(crest)+.116f*back+.031f*ruffle-.12f);
        }
        float relief(float2 p) const {
            float x=p.x-curve(p.y);
            if(x>2.94f)return sandHeight(x,p.y);
            if(x< -5.2f)return wave(x,p.y);
            return max(sandHeight(x,p.y),wave(x,p.y));
        }


        float3 water(float2 p,float x,float depth,float distance,float grain) const {
            float z=p.y;
            float e=.034f+min(.15f,distance*.0019f);
            float dx=(wave(x+e,z)-wave(x-e,z))/(2*e);
            float dz=(wave(x,z+e)-wave(x,z-e))/(2*e);
            float bank=(curve(z+e)-curve(z-e))/(2*e);
            float sheet=smoothstep(.004f,.18f,depth);
            float2 flow=float2(t*1.1f,t*.22f);
            float4 ridges=f.noise(p*float2(5.6f,3.8f)-flow*3.61f);
            float4 scales=f.noise(p*float2(13,19)-flow*4.81f+ridges.xy*.81f);
            float4 comb=f.noise(p*float2(29.6f,42.7f)-flow*5.62f+scales.yz*1.19f);
            float2 ripples=(ridges.xy-.5f)*.117f+(scales.rg-.5f)*.101f+(comb.bg-.5f)*.061f;
            float2 slope=float2(dx,dz-bank*dx)+ripples*(.36f+sheet*.89f);
            float3 n=normalize(float3(-slope.x,1,-slope.y));
            float cosine=saturate(dot(-view,n));
            float3 reflected=reflect(view,n);
            reflected.y=max(.004f,reflected.y);
            float fresnel=.032f+.968f*pow(1-cosine,5.0f);
            float3 mirror=sky(normalize(reflected),true);
            float3 emerald=float3(.019f,.243f,.284f);
            float3 blue=float3(.008f,.075f,.126f);
            float3 deep=mix(emerald,blue,smoothstep(.25f,2.14f,depth));
            float3 shallows=float3(.331f,.188f,.116f)*(.67f+.46f*grain);
            float3 sea=mix(shallows,deep,1-exp(-max(.0f,depth)*7.71f));
            float sparkle=pow(saturate(dot(normalize(reflected),coveSun)),287.0f);
            float waterGlow=exp2(-sq((view.x/max(.16f,view.z)+.609f)*5.41f));
            float facing=saturate(dot(n,coveSun));
            sea*=.61f+.48f*facing+.19f*ridges.z;
            float3 color=mix(sea,mirror,fresnel*.84f);
            float distanceFade=smoothstep(31.0f,94.0f,distance);
            float glints=.051f+pow(scales.r,6.0f)*2.47f;
            color+=coveLight*shimmer*(sparkle*(.51f+glints*6.13f)+waterGlow*glints*.69f);
            // Foamy wakes stretch along the shore, with holes of clear water
            // left in the collapsing crest and a second line in the backwash.
            float phase=x*1.071f-z*.167f-t*1.49f+.47f*sin(.74f*z+.16f*t);
            float crest=.5f+.5f*sin(phase-.64f*cos(phase));
            float4 froth=f.noise(p*float2(4.73f,2.33f)-flow*4.18f+ridges.xy*.63f);
            float wash=f.cloud(p*float2(6,4.11f)-flow*5.61f+froth.rg*.58f);
            float surface=froth.b*.47f+wash*.53f;
            float broken=smoothstep(.84f,1.08f,crest*.71f+surface*.57f);
            float lace=f.noise(p*float2(21.13f,28.71f)-flow*6.12f+float2(froth.zw)*2.16f).a;
            float brine=f.noise(p*float2(76,81)-flow*7.61f+float2(froth.xy)*1.81f).x;
            lace=.61f*lace+.39f*brine;
            float line=1.0f-smoothstep(.001f,.032f,depth+.052f*(surface-.5f)+.029f*(lace-.5f));
            float back=smoothstep(.62f,.78f,surface)*exp2(-depth*7.2f);
            float foam=max(line,max(broken*smoothstep(-9.8f,-2.19f,x),back));
            foam*=smoothstep(.229f,.62f,lace*.69f+surface*.51f);
            float3 ivory=float3(1.61f,1.14f,.89f)*(.19f+.62f*surface+.26f*facing+.31f*brine);
            color=mix(color,ivory,foam*(.61f+.35f*wash)*(.71f+.29f*shimmer));
            float3 horizon=float3(.109f,.157f,.203f)*(.47f+ridges.y*.47f);
            horizon+=coveLight*waterGlow*(.21f+pow(scales.x,7.0f)*4.65f);
            return mix(color,horizon,distanceFade*.82f);
        }

        float shadow(float2 p,float2 base,float lean) const {
            float2 axis=-coveSun.xz/(coveSun.y-.087f*coveSun.x)+float2(lean,0);
            float2 q=p-base;
            float h=max(0.0f,dot(q,axis)/dot(axis,axis));
            float r=length(q-axis*h);
            float width=.111f+.072f*sqrt(h);
            float core=1-smoothstep(.031f,width*1.81f,r);
            float root=exp2(-dot(q,q)*6.64f);
            return min(1.0f,core+root)*(1-smoothstep(2.0f,4.51f,h));
        }
        float3 beach(float2 p,float x,float grain,float d) const {
            float fine=.5f+(f.raw(p*116.7f)-.5f)*(1-smoothstep(2.0f,11.0f,d));
            float4 stones=f.noise(p*31.62f);
            float4 rills=f.noise(p*float2(13,3.43f));
            float wash=f.cloud(p*float2(3.6f,.48f)+rills.b*.43f);
            float edge=2.17f+.57f*sin(p.y*.314f)+.45f*wash+.38f*grain;
            float wet=1-smoothstep(edge-.54f,edge+.71f,x);
            float groove=.5f+.5f*sin(x*52.36f+sin(p.y*6.38f)*1.51f+wash*12.36f);
            float wrinkles=sq(sq(groove))*sq(sq(1-rills.y));
            float ambient=.28f+.33f*grain+.19f*stones.x+.31f*fine;
            float3 gold=float3(.659f,.363f,.157f);
            float3 damp=float3(.211f,.123f,.074f);
            float3 sand=mix(gold,damp,wet);
            sand*=ambient*(.71f+.48f*wash+.11f*rills.g)*(1.0f-.56f*wrinkles);
            float3 normal=normalize(float3(-.069f+.019f*(grain-.5f),1,.016f*(rills.x-.5f)));
            float3 mirror=reflect(view,normal);
            float fresnel=.047f+.72f*pow(1-saturate(-dot(view,normal)),4.0f);
            float clear=wet*(1.0f-smoothstep(.39f,2.16f,x));
            sand=mix(sand,sky(mirror,true),fresnel*(.63f*wet+.31f*clear));
            float specular=pow(saturate(dot(mirror,coveSun)),173.0f);
            sand+=specular*coveLight*.47f*wet;
            // Irregular wrack line, scattered grains of coral and cast sand.
            float surf=exp2(-sq((x-edge+.44f)*4.61f));
            float pebbles=smoothstep(.72f,.86f,stones.z*.74f+fine*.26f);
            sand*=1.0f-.47f*pebbles*(.46f+surf);
            sand+=pow(stones.b,14.0f)*float3(.28f,.204f,.121f);
            float3 shade=float3(.158f,.219f,.341f);
            float foliage=f.cloud(p*float2(.61f,1.05f)+float2(t*.018f,0));
            float shadows=smoothstep(3.5f,8.9f,x)*smoothstep(.34f,.61f,foliage);
            float undergrowth=smoothstep(6.61f,10.28f,x+1.17f*grain);
            sand=mix(sand,float3(.019f,.042f,.013f)*(.51f+.93f*wash),undergrowth);
            if(x>5.3f){
                float stem=shadow(p,float2(6.2f,18.9f),-.42f);
                stem=max(stem,shadow(p,float2(7.4f,11.32f),-.51f));
                stem=max(stem,shadow(p,float2(9.2f,23.0f),-.17f));
                shadows=max(shadows,stem);
            }
            sand*=mix(float3(1),shade,shadows);
            // Bubbles cling above the reach of the thin sheet of water.
            float recede=sandHeight(x,p.y)-wave(x,p.y);
            float foam=exp2(-max(.0f,recede)*29.0f);
            float relief=f.noise(p*float2(11,8)-float2(t*.48f,t*.21f)).b;
            float lace=smoothstep(.57f,.83f,.41f*relief+.37f*stones.g+.22f*fine);
            sand=mix(sand,float3(1.13f,.722f,.442f),foam*lace);
            return sand;
        }

        float3 shore(thread float &distance) const {
            float y=-view.y;
            float gradient=y+.087f*view.x;
            if(max(y,gradient)<.001f)return sky(view,false);
            float a=1000,b=1000;
            if(y>.001f){
                a=(eye.y-.52f)/y;
                b=(eye.y+.39f)/y;
            }
            if(gradient>.001f){
                a=min(a,(eye.y-.087f*eye.x-.207f)/gradient);
                b=min(b,(eye.y-.087f*eye.x+.207f)/gradient);
            }
            float near=max(a,.01f),far=b;
            float step=max(.019f,(b-a)/13.0f);
            if(eye.x+view.x*a>4.31f && view.x>0 && gradient>.036f){
                // Beyond the highest reach of spray, the near planar beach
                // has a cheaper inverse than the potentially folding surf.
                distance=(eye.y-eye.x*.087f)/gradient;
                for(int i=0;i<4;i++){
                    float3 point=eye+view*distance;
                    float h=sandHeight(point.x-curve(point.z),point.z);
                    distance+=(point.y-h)/gradient;
                }
            } else if(a<118) {
                // Bracket the first crest, then refine it to sub-pixel depth.
                for(int i=1;i<=13;i++){
                    float m=a+step*float(i);
                    float3 point=eye+view*m;
                    if(point.y<relief(point.xz)){far=m;break;}
                    near=m;
                }
                for(int i=0;i<5;i++){
                    float m=.5f*(near+far);
                    float3 point=eye+view*m;
                    if(point.y<relief(point.xz))far=m;
                    else near=m;
                }
                distance=.5f*(near+far);
            } else distance=.5f*(a+b);
            float2 p=eye.xz+view.xz*distance;
            float x=p.x-curve(p.y);
            float depth=wave(x,p.y)-sandHeight(x,p.y);
            if(abs(depth)<.01f)depth+=.0072f*(f.noise(p*13.7f).x-.5f)+.0038f*(f.raw(p*35.1f)-.5f);
            float grain=f.cloud(p*1.41f);
            float3 color=depth>0 ? water(p,x,depth,distance,grain):beach(p,x,grain,distance);
            float air=1-exp(-min(86.0f,distance)*.0067f);
            float3 mist=float3(.45f,.208f,.102f);
            return mix(color,mist,air*.36f);
        }


        // A sloop riding at anchor offshore gives the lens a second, very
        // distant scale. Its reflection uses a shorter, wave-scattered mast.
        void anchorage(thread float3 &color) const {
            float yaw=-.818f+.041f*sin(t*.024f);
            float2 facing=float2(sin(yaw),cos(yaw));
            float side=dot(view.xz,float2(facing.y,-facing.x));
            if(abs(side)>.061f || abs(view.y)>.113f)return;
            float range=163.41f/dot(view.xz,facing);
            float2 p=float2(side,view.y)*range+float2(0,eye.y);
            p.y-=.092f*sin(t*1.416f);
            bool reflection=p.y<0;
            float strength=.79f;
            if(reflection){
                float4 swell=f.noise(float2(p.y*1.73f,p.x*.46f+t*.31f));
                p.x+=(swell.x-.5f)*(3.91f-.26f*p.y);
                strength=.48f*swell.z*exp(p.y*.35f);
                p.y=-p.y*1.43f;
            }
            p=turn(p,-.073f-.037f*sin(t*.964f));
            float aa=range*pixelAngle;
            float rail=.87f+.023f*sq(p.x-.38f);
            float hull=max(p.y-rail,abs(p.x)-4.53f-1.19f*p.y);
            float cabin=max(abs(p.x+1.36f)-1.79f,abs(p.y-1.17f)-.47f);
            float mast=max(abs(p.x)-.093f,abs(p.y-6.27f)-6.36f);
            float spar=max(abs(p.y-2.02f)-.083f,abs(p.x+2.16f)-2.41f);
            float rig=min(min(hull,cabin),min(spar,mast));
            float rigging=max(abs(p.x-5.81f+.473f*p.y)-.036f,abs(p.y-6.5f)-5.48f);
            float cut=min(rig,rigging);
            float cloth=saturate((p.y-1.91f)/10.16f);
            float edge=4.31f*(1-cloth)+.29f*sin(cloth*tau*.5f);
            float sail=max(max(-p.x-edge,p.x+.21f),abs(p.y-7.02f)-4.99f);
            float jib=max(max(.37f-p.x,p.x-5.43f+.469f*p.y),abs(p.y-6.21f)-4.66f);
            float3 canvas=mix(float3(.167f,.095f,.084f),float3(.498f,.271f,.127f),
                              saturate(.71f-abs(p.x)*.14f+.037f*sin(p.y*4.37f)));
            float3 amber=float3(.164f,.081f,.052f);
            float3 linen=mix(canvas,amber,.42f*step(0.0f,p.x));
            color=mix(color,linen,strength*(1-smoothstep(-aa*.4f,aa*.48f,min(sail,jib))));
            color=mix(color,float3(.064f,.049f,.063f),strength*(1-smoothstep(-aa*.52f,aa*.57f,cut)));
        }

        // The scrub occupies successive planes up the bank. Local noise is
        // evaluated in metres to keep the rough foliage locked during the dolly.
        void thicket(float x,float high,float seed,thread float3 &color,thread float &depth) const {
            if(view.x<.044f)return;
            float distance=(x-eye.x)/view.x;
            if(distance>=depth || distance>133)return;
            float2 point=eye.zy+view.zy*distance;
            float z=point.x,y=point.y;
            float base=sandHeight(x-curve(z),z)-.061f;
            float h=y-base;
            if(h<-.021f || h>high*1.27f)return;
            float2 p=float2(z*.91f,seed);
            float crest=.37f+.53f*f.cloud(p*.41f)+.19f*(f.noise(p*1.14f).b-.5f);
            float2 uv=float2(z+sin(t*.81f+z*.79f)*.037f,y);
            float4 leaf=f.noise(uv*float2(17.32f,28.31f)+seed);
            float cover=f.cloud(uv*2.71f+seed);
            float top=high*crest+.78f*(cover-.46f)+.31f*(leaf.z-.5f)+.11f*leaf.x;
            if(h>top)return;
            float4 fine=f.noise(uv*float2(71.3f,91.8f)+seed);
            float lit=smoothstep(.26f,.84f,.51f*cover+.34f*leaf.y+.15f*fine.x);
            float edge=exp2(-max(.0f,top-h)*5.61f);
            float3 low=float3(.009f,.024f,.013f);
            float3 bright=float3(.196f,.181f,.048f);
            float3 bush=mix(low,bright,sq(lit)*(.37f+.51f*crest))*(.61f+.67f*fine.w);
            bush*=mix(.17f,1.0f,smoothstep(-.12f,.61f,h));
            bush+=coveLight*(.14f*leaf.w+.21f*sq(leaf.w))*edge;
            float air=smoothstep(9.0f,98.0f,distance);
            color=mix(bush,float3(.246f,.154f,.123f),air*.89f);
            depth=distance;
        }

        // Project each falling rachis at its own bearing through the water-side
        // camera plane. Leaflets follow the moving stem, with longer leaflets
        // at its shoulder, and light filtering through tears in the blades.
        void palm(float x,float z,float height,float lean,float seed,thread float3 &color,thread float &depth) const {
            if(view.z<.04f)return;
            float plane=(z-eye.z)/view.z;
            if(plane-height*.66f>depth)return;
            float2 point=eye.xy+view.xy*plane;
            float base=sandHeight(x-curve(z),z)-.026f;
            float wind=.017f*sin(t*.83f+seed)+.013f*cos(t*.49f+seed*.8f);
            float2 local=(point-float2(x,base))/height;
            float bend=lean/height+wind*.16f;
            float2 q=local-float2(bend,1);
            if(local.y<-.06f || abs(q.x)>1.24f || q.y>.62f)return;
            float haze=smoothstep(9.0f,89.0f,plane)*.71f;
            float3 air=float3(.479f,.234f,.142f);
            float px=plane*pixelAngle/height;
            float3 surface=float3(.023f,.034f,.018f);
            float closest=depth,opacity=0;
            if(local.y<=1.017f && local.y>0 && plane<depth){
                float h=local.y;
                float center=bend*h*(1.37f-.37f*h)+.033f*sin(6.1f*h+seed)*h*(1-h);
                float ridges=fract(h*71.63f+local.x*1.17f+seed);
                float width=.0271f-.0121f*h+.012f*exp2(-sq(h*12.6f));
                width+=.0013f*sin(ridges*tau)+.0084f*smoothstep(.761f,1.0f,h);
                float dx=(local.x-center)/width;
                if(abs(dx)<1+px/width){
                    float left=saturate(.27f-.76f*dx);
                    float4 bark=f.noise(local*float2(178,111));
                    float cuts=smoothstep(.02f,.13f,ridges);
                    float3 shadow=float3(.056f,.032f,.026f);
                    float3 lit=float3(.376f,.178f,.062f);
                    surface=mix(shadow,lit,sq(left))*(.52f+.45f*cuts)*(.53f+.63f*bark.z);
                    surface*=.71f+.37f*bark.y-.41f*smoothstep(.71f,.99f,h);
                    surface+=.37f*coveLight*pow(saturate(-dx),8.0f);
                    closest=plane;
                    opacity=1-smoothstep(width-px*.48f,width+px*.58f,abs(local.x-center));
                }
            }
            if(q.y>-.531f && abs(q.x)<.93f){
                float2 slope=view.xy/view.z;
                int count=z>27.0f ? 13 : 21;
                for(int j=0;j<count;j++){
                    float index=float(j);
                    float variation=hash(float2(seed,index));
                    float turn=index*2.39996f+seed*.83f+.34f*variation;
                    float stretch=.422f+.301f*hash(float2(seed+3.71f,index));
                    float altitude=(index+.71f)/float(count);
                    float gust=wind+(.015f+.014f*energy)*sin(.76f*t+index*.521f+seed);
                    float dx=cos(turn)*stretch;
                    float dz=sin(turn)*stretch;
                    float rise=.116f+.726f*altitude+.184f*variation;
                    float fall=.451f+.201f*variation+.092f*altitude+gust;
                    float2 chord=float2(dx,rise)-slope*dz;
                    if(abs(chord.x)<.039f) continue;
                    float s=q.x/chord.x;
                    if(s<-.12f || s>1.18f)continue;
                    float arc=s*(chord.y-fall*s);
                    float dy=q.y-arc;
                    float slopeY=(chord.y-2*fall*s)/chord.x;
                    float dist=dy*rsqrt(1.0f+sq(slopeY));
                    float spread=.104f*sqrt(saturate(4*s*(1-s)));
                    float weight=.83f+.27f*variation;
                    if(abs(dist)>.148f+px)continue;
                    float age=(s-abs(dist)*(.97f+variation*.61f)+dist*(.13f+.64f*variation));
                    float clump=hash(float2(seed+index,floor(age*14.7f)));
                    float blade=age*(28.0f+18.0f*variation)+.73f*clump+sin(age*19.1f+index)*.37f;
                    float cut=hash(float2(seed+index,floor(blade)));
                    float edge=.34f+.47f*cut+.36f*clump+.09f*cos(22*age);
                    float side=dist<0?.91f+.27f*variation:.37f+.24f*variation;
                    float width=spread*weight*side*edge+.0051f*(1-s);
                    if(abs(dist)>width+px || s<0 || s>1)continue;
                    float d=plane+dz*s*height/view.z;
                    if(d>=closest)continue;
                    float rib=1-smoothstep(.001f,.0041f+px,abs(dist));
                    float notch=smoothstep(.09f,.274f,fract(blade))*(1-smoothstep(.751f,.98f,fract(blade)));
                    float coverage=1-smoothstep(width-px*.57f,width+px*.5f,abs(dist));
                    float aa=smoothstep(.0021f,.016f,px);
                    coverage*=max(rib,mix(.54f*cut+.21f*clump+.16f*aa,1.0f,notch));
                    float sunward=saturate(.26f-.41f*dx+.62f*dz+altitude*.31f+variation*.27f);
                    float3 dark=float3(.0084f,.0231f,.014f);
                    float3 light=float3(.263f,.226f,.039f);
                    float3 leaf=mix(dark,light,pow(sunward,3.7f));
                    leaf*=.31f+.59f*cut+.18f*notch;
                    leaf*=.37f+.63f*smoothstep(.0f,.57f,s);
                    leaf+=float3(.078f,.041f,.007f)*rib;
                    leaf+=float3(.064f,.031f,.011f)*smoothstep(.77f,.96f,s);
                    surface=mix(surface,leaf,coverage);
                    opacity+=coverage*(1-opacity);
                    closest=d;
                }
            }
            if(closest<depth && opacity>.16f){
                depth=closest;
                color=mix(color,mix(surface,air,haze),opacity);
            }
        }
        void grove(thread float3 &color,thread float &depth) const {
            if(view.x<-.17f || view.y<-.27f)return;
            for(int i=0;i<7;i++){
                float fi=float(i);
                float z=73.0f-fi*7.4f;
                float x=8.9f+.021f*z+sin(5.172f*fi)*2.16f;
                float height=5.8f+2.59f*cos(i*3.68f);
                palm(x,z,height,-1.51f-1.26f*sin(4.16f*fi),4.26f+fi*2.13f,color,depth);
            }
            palm(9.2f,23.0f,8.18f,-1.16f,7.86f,color,depth);
            palm(6.2f,18.9f,6.41f,-2.13f,9.36f,color,depth);
            palm(10.2f,15.9f,6.38f,-.81f,11.89f,color,depth);
            palm(7.4f,11.32f,4.41f,-1.89f,1.72f,color,depth);
            thicket(15.17f,4.72f,1.97f,color,depth);
            thicket(10.62f,2.24f,18.16f,color,depth);
            thicket(8.49f,.87f,2.97f,color,depth);
        }

    };
    kernel void cove(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
     texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]){
        float2 uv=domain(p,dst,u);
        float t=u.t;
        float3 eye=float3(1.74f+.26f*sin(.147f*t),1.41f+.095f*cos(t*.139f),.19f+1.76f*sin(t*.097f));
        float3 target=normalize(float3(-.149f+.064f*sin(t*.126f),-.061f+.017f*sin(t*.173f),1));
        float focal=.812f+.012f*sin(.26f*t),roll=.006f*sin(t*.14f);
        float3 dir=ray(uv,target,focal,roll);
        float energy=.42f+.48f*u.low+.11f*u.hit;
        float shimmer=.53f+.28f*u.high+.24f*u.mid+.116f*u.hit;
        CoveCamera c={Field{tiles},eye,dir,t,energy,shimmer,1/(.8f*float(dst.get_height()))};
        float d=1000;float3 color=c.shore(d);
        c.grove(color,d);
        c.anchorage(color);

        // A short, amber veiling flare with a pair of faint coloured ghosts.
        float3 right=normalize(cross(float3(0,1,0),target));
        float2 axis=float2(dot(coveSun,right),dot(coveSun,cross(target,right)));
        axis=turn(axis*focal/dot(coveSun,target),-roll);
        float2 flare=uv-axis;
        float streak=exp2(-sq(flare.y*116.0f)-sq(flare.x*3.18f));
        float ring=length(uv+axis*.91f);
        float glass=exp2(-sq((ring-.101f)*93.0f))+.28f*exp2(-sq(ring*11.1f));
        float reflection=1-smoothstep(.021f,.029f,length(uv+axis*.636f));
        color+=coveLight*(.061f+.051f*u.high)*streak;
        color+=float3(.003f,.012f,.018f)*glass+float3(.007f,.019f,.013f)*reflection;
        color*=float3(.94f+.17f*u.mid,.94f+.15f*u.low,.941f+.11f*u.high);
        dst.write(half4(half3(clamp(color,0.0f,64.0f)),0),p);
    }

    """
}
