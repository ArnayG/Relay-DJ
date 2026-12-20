extension StageFilm {
    static let encore = """
    constant float3 encoreGold=float3(1.36f,.47f,.084f);
    constant float3 encoreMint=float3(.029f,.719f,.942f);
    constant float3 encoreWhite=float3(.713f,.885f,1.19f);
    constant float3 encoreViolet=float3(.394f,.059f,.95f);
    constant float3 encoreRuby=float3(1.32f,.067f,.031f);

    float distanceLine(float2 p,float2 a,float2 b){
        float2 ab=b-a;
        float s=saturate(dot(p-a,ab)/max(.0001f,dot(ab,ab)));
        return length(p-a-s*ab);
    }

    // A shell is evaluated only in the neighbouring angular cells. Subdivide
    // the luminous trail in time and evaluate wind, drag and gravity again
    // for each segment. This produces a curved falling willow at fixed cost.
    struct EncoreShells {
        Field field;
        float px,beat,drop;
        float2 point;
        float3 sparks(float2 origin,float age,float span,float entropy,
                      float3 hue,bool willow,int layer) const {
            float duration=(willow?3.4f:2.51f)-float(layer)*.34f;
            if(age<.0f || age>duration)return 0;
            float g=willow?4.1f:3.27f;
            float drag=willow?1.48f:1.74f;
            float count=willow?124.0f:148.0f;
            if(layer==1)count=88;
            if(layer==2)count=49;
            if(layer==3)count=19;
            float rotation=entropy*1.93f;
            float2 drift=float2(.76f,-g);
            float2 q=point-origin;
            float clock=age/duration;
            float trail=min(age,willow?.59f+age*.36f:.24f+age*.21f);
            float dist=length(q-drift*age*age);
            if(dist>span*1.33f+age*trail*g*1.3f)return 0;
            float width=px*.473f+.081f;
            float3 total=0;
            int steps=willow?5:3;
            for(int j=0;j<steps;j++){
                float h=float(j)/float(steps);
                float a=age-trail*h,b=max(0.0f,a-trail/float(steps));
                float2 head=drift*(a*a),tail=drift*(b*b);
                float2 sample=q-(head+tail)*.5f;
                float r1=(1-exp(-drag*a))*span,r2=(1-exp(-drag*b))*span;
                float radius=length(sample);
                float skip=(a-b)*a*g+1.38f;
                if(radius<r2*.30f-skip || radius>r1*1.31f+skip)continue;
                float angle=fract(atan2(sample.y,sample.x)/tau+rotation);
                float index=floor(angle*count);
                for(int offset=-1;offset<=1;offset++){
                    float k=index+float(offset);
                    float id=k-count*floor(k/count);
                    float4 rnd=field.noise(float2(id+float(layer)*153.0f,entropy*67));
                    float strength=smoothstep(.0f,.13f,.67f+.34f*rnd.b-clock);
                    if(strength<=0)continue;
                    float theta=((k+.11f+.78f*rnd.x)/count-rotation)*tau;
                    float2 axis=float2(cos(theta),sin(theta))*(.371f+.872f*sqrt(rnd.z));
                    float2 A=head+axis*r1,B=tail+axis*r2;
                    float2 segment=B-A;
                    float along=saturate(dot(q-A,segment)/max(.0001f,dot(segment,segment)));
                    float2 error=q-A-segment*along;
                    float ratio=dot(error,error)/(width*width);
                    if(ratio>51.0f)continue;
                    float phase=(float(j)+along)/float(steps);
                    float glitter=field.noise(float2(id*3.41f,(a-(a-b)*along)*17.2f+entropy*19)).b;
                    float dec=1-phase;
                    float envelope=dec*strength*(.41f+.78f*rnd.y)*(.32f+1.12f*glitter);
                    if(willow)envelope*=.17f+1.26f*glitter;
                    float core=exp2(-ratio*1.23f);
                    float scatter=.14f*exp2(-ratio*.127f);
                    float crystal=sq(saturate(1.0f-phase*8.7f))*(.51f+.88f*rnd.a);
                    float spark=(core*(1.0f+crystal*4.45f)+scatter)*envelope;
                    float3 tailColor=mix(hue,encoreGold,smoothstep(.21f,.94f,phase)*rnd.b);
                    float3 fire=mix(tailColor,float3(1.56f,1.16f,.81f),crystal*.67f);
                    total+=fire*spark;
                }
            }
            float ignition=smoothstep(0.0f,.044f,age);
            return total*ignition*(1.0f-.67f*clock)*(.66f+.65f*drop);
        }

        float3 shell(float2 origin,float age,float size,float seed,float3 hue,bool willow) const {
            float2 q=point-origin;
            if(abs(q.x)>size*1.46f+9 || q.y>size*1.37f || age< -1.13f || age>3.45f)return 0;
            if(age<0) {
                float rise=saturate(1+age/.98f);
                float launch=origin.x*.87f;
                float2 tip=float2(mix(launch,origin.x,rise),mix(16.0f,origin.y,1-sq(1-rise)));
                float a=max(.0f,rise-.21f);
                float2 tail=float2(mix(launch,origin.x,a),mix(16.0f,origin.y,1-sq(1-a)));
                float dist=distanceLine(point,tail,tip);
                float head=length(point-tip);
                return encoreGold*(exp2(-sq(dist/px*1.9f))*1.13f+exp2(-sq(head*.81f))*5.15f)
                       *smoothstep(0.0f,.21f,rise);
            }
            float spread=1-exp(-age*2.9f);
            float flame=exp2(-sq(length(q)/(1.83f+6.47f*spread))-age*8.3f);
            float3 result=(hue+float3(.49f))*flame*3.17f;
            float2 curl=q*.047f-float2(age*.056f,age*.117f);
            float smoke=field.cloud(curl+field.noise(curl*1.71f).xy*.83f+seed);
            float halo=exp2(-sq(length(q)/(size*spread+.1f)*1.27f))*sq(smoke);
            halo*=1.0f-smoothstep(.83f,1.25f,length(q)/size);
            float spill=smoothstep(.01f,.34f,age)*(1.0f-smoothstep(.92f,2.67f,age));
            result+=hue*halo*spill*.43f;
            result+=sparks(origin,age,size,seed,hue,willow,0);
            float3 echo=willow?float3(1.58f,.832f,.25f):mix(hue,encoreWhite,.72f);
            result+=sparks(origin,age-.17f,size*.812f,seed+1.23f,echo,willow,1)*.94f;
            result+=sparks(origin+float2(0,-.59f),age-.39f,size*.56f,seed+2.15f,
                           mix(encoreGold,echo,.46f),false,2)*.61f;
            // The delayed pistil breaks into small gold bouquets that inherit
            // the falling arc of the parent. A faint curtain hangs beneath.
            if(willow && age>.74f) {
                for(int i=0;i<5;i++){
                    float heading=(float(i)+seed*.173f)*tau/5.0f;
                    float born=.77f+.3f*fract(seed+float(i)*.631f);
                    float elapsed=age-born;
                    if(elapsed<0 || elapsed>1.46f)continue;
                    float advance=born+elapsed*.52f;
                    float2 source=origin+float2(cos(heading),sin(heading))*(.87f*size*(1-exp(-1.48f*advance)));
                    source+=float2(.73f,-4.11f)*(age*age-.75f*elapsed*elapsed);
                    result+=sparks(source,elapsed,size*.22f,seed+float(i)*13.34f,
                                   mix(encoreGold,encoreWhite,.239f),false,3)*.48f;
                }
            }
            return result;
        }

        float3 show() const {
            float3 result=0;
            if(point.y<2)return result;
            // A broad golden opener every four bars. Smaller split-colour
            // bouquets answer between the downbeats, with a different spread
            // and altitude on each repeat.
            const float marks[8]={0,1.81f,4,5.32f,8,10.19f,12,13.79f};
            const float origins[8]={13,-92,89,-46,107,-71,47,-108};
            for(int i=0;i<8;i++){
                float phase=beat-marks[i];
                float cycle=floor((phase+2.26f)/16.0f);
                float age=(phase-cycle*16)*.5f;
                if(age>3.41f)continue;
                float4 rnd=field.noise(float2(float(i)*21,cycle*6.543f));
                bool willow=i==0 || i==3 || i==6;
                float x=origins[i]+(rnd.x-.5f)*27;
                float y=(willow?77.0f:64.0f)+19*(rnd.y-.48f);
                float span=(willow?42.0f:29.0f)*(rnd.z*.26f+.88f);
                float3 dye=i==2 || i==7?encoreRuby:mix(encoreWhite,encoreMint,rnd.y);
                if(willow)dye=encoreGold;
                result+=shell(float2(x,y),age,span,float(i)+cycle*3.59f,dye,willow);
            }
            return result;
        }
    };


    // Two curved seating tiers follow the end of the field. Aisles, follow
    // spots and guard rails stay fixed while the camera drifts over the pit.
    float3 encoreStands(Field f,float3 eye,float3 ray,float t,float beat,float3 sky,
                        thread float &depth) {
        float3 color=sky;
        float2 d=ray.xz,e=eye.xz-float2(0,41);
        float along=dot(d,e),dd=max(.01f,dot(d,d));
        for(int ring=2;ring>=0;ring--){
            float base=float(ring)*5.25f;
            float radius=64.0f+float(ring)*5.74f;
            float s=(-along+sqrt(max(.0f,along*along+dd*(radius*radius-dot(e,e)))))/dd;
            float3 point=eye+s*ray;
            float theta=atan2(point.x,point.z-41)*radius;
            float h=point.y-base;
            if(h<-.8f || h>5.9f)continue;
            float2 norm=float2(theta,h);
            float row=floor(h*2.31f);
            float2 cell=norm*float2(1.96f,2.31f)+float2(hash(float2(row,ring)),0);
            float2 lamp=fract(cell)-.5f;
            float4 grain=f.noise(floor(cell));
            float lane=abs(fract(theta*.087f)-.5f);
            float glow=.18f+.82f*sq(.5f+.5f*cos(theta*.219f-beat*tau/16));
            float intensity=(.26f+.74f*grain.b)*(.26f+.76f*grain.a);
            float tier=fract(h*2.31f);
            float occlusion=smoothstep(.091f,.47f,tier);
            float shade=sin(theta*.175f+beat*.265f)*.5f+.5f;
            color=mix(encoreViolet,encoreMint,shade*.67f)*(.028f+.079f*glow)*intensity;
            color*=.42f+.58f*occlusion;
            color+=encoreGold*.011f*grain.g;
            float pin=exp2(-sq(length(lamp)*3.4f));
            if(grain.r>.916f)color+=encoreWhite*pin*sq(grain.x)*(.28f+.28f*glow);
            if(lane<.051f){
                color=float3(.008f,.017f,.026f);
                if(tier>.72f)color=encoreGold*.114f;
            }
            if(lane>.39f && h<2.24f) {
                color=float3(.002f,.004f,.007f);
                if(h>1.9f && lane>.44f)color=encoreMint*.34f;
            }
            if(h<.34f)color=float3(.004f,.007f,.011f);
            if(h>5.36f)color=float3(.013f,.012f,.015f);
            if(h>5.45f && h<5.68f)color=mix(encoreMint,encoreViolet,shade)*(.17f+glow*.54f);
            if(h<.17f && h>.04f)color=encoreGold*(.327f+shade*.32f);
            depth=s;
        }
        // Tall banks of floodlights follow the curve on either side.
        float distance=(71.5f-eye.z)/ray.z;
        float2 pole=eye.xy+ray.xy*distance;
        float local=abs(pole.x)-55.6f;
        if(distance<depth && abs(local)<4.6f && pole.y>13.4f && pole.y<25.6f){
            float y=pole.y;
            float post=abs(local);
            float braces=abs(fract(y*.83f)-.5f);
            if(y<22.86f && (abs(post-.46f)<.093f || (post<.43f && abs(braces-post)<.068f))){
                color=float3(.014f,.013f,.026f);
                depth=distance;
            }
            if(y>22.7f && y<24.56f && post<2.38f) {
                float2 fixture=fract(float2(local*1.31f,y*1.69f))-.5f;
                color=encoreWhite*.73f*exp2(-sq(length(fixture)*2.67f));
                depth=distance;
            }
            float edge=1-smoothstep(2.63f,4.54f,post);
            color+=encoreWhite*exp2(-sq((y-23.54f)*.77f)-sq(local*.51f))*.12f*edge*(1-smoothstep(24.63f,25.57f,y));
        }
        return color;
    }

    float3 encorePanels(float2 p,float t,float beat,float low,float mid,Field f){
        // Backlit haze from a row of vertical LED walls. The content is
        // layered at two different speeds with room between the columns.
        float2 q=p*float2(.099f,.112f);
        float a=atan2(q.y,q.x),r=length(q);
        float clock=beat*tau/16;
        float2 scroll=turn(q,clock*.38f)+float2(t*.26f,.34f*t);
        float vapor=f.cloud(scroll*2.94f);
        float curl=f.cloud(scroll*5.17f+vapor*2.31f)*.71f+vapor*.29f;
        float embers=smoothstep(.19f,.79f,curl);
        float band=(r-.71f)+.17f*sin(a*4+clock)+.19f*curl;
        float shock=exp2(-sq(band*5.54f));
        float reflection=sq(.5f+.5f*cos(3*a+3.74f*r-clock));
        float gap=smoothstep(.019f,.059f,abs(fract(p.x*.516f)-.5f));
        float3 core=encoreGold*shock*(.93f+1.18f*low)*(.38f+curl);
        float3 smoke=mix(encoreViolet*.54f,encoreMint,.29f+.71f*reflection);
        float3 screen=smoke*(.19f+.84f*mid)*sq(embers)*(.19f+reflection)*1.69f;
        screen+=encoreWhite*shock*reflection*.86f;
        float grain=f.raw(p*3.28f);
        float back=1.0f-smoothstep(.76f,2.13f,r);
        float arc=exp2(-sq((r-.61f)*28.0f));
        screen+=encoreGold*arc*(.71f+.21f*reflection);
        float aperture=smoothstep(.52f,.64f,r);
        return (screen+core)*gap*(.69f+.54f*grain)*(.043f+.957f*aperture)*(.53f+.47f*back);
    }

    float3 encoreDeck(Field f,float3 eye,float3 d,float t,float beat,float low,float mid,
                       float3 behind,thread float &depth) {
        float entry=(88.0f-eye.z)/d.z;
        float2 p=eye.xy+d.xy*entry;
        float3 color=behind;
        float x=abs(p.x),y=p.y;
        float chase=sq(.5f+.5f*cos(.387f*p.x-beat*tau/8));
        float signX=sign(p.x);
        float height=x<19.72f?20.27f:(x<25?17.06f:(x<32.1f?14.82f:12.47f));
        if(x<39.42f && y<height && y>0){
            depth=entry;
            float3 metal=float3(.005f,.008f,.011f);
            float dust=f.raw(p*2.74f);
            color=metal*(.37f+.89f*dust);
            if(y>3 && y<height-1.47f) {
                if(x<15.68f)color=encorePanels(p-float2(0,10.39f),t,beat,low,mid,f);
                if(x>19.94f && x<38.17f){
                    float stripe=fract((x-19.94f)*.335f);
                    float column=floor((x-19.94f)*.335f);
                    float extent=height-2.82f-1.63f*sq(.5f+.5f*cos(beat*tau/16+column*1.16f));
                    if(stripe>.14f && y<extent){
                        float2 coords=float2((x-26.8f)*1.07f,y-9.5f*signX*.54f-3.16f);
                        color=encorePanels(coords,t,beat+.42f*column,low,mid,f)*(.57f+chase*.47f);
                    }
                }
            }
            // Bearing trusses and safety rails, followed by the dark
            // articulated line arrays that hang across the video wall.
            float ybar=height-y;
            float brace=abs(fract(p.x*.56f)-.5f);
            if(ybar<1.43f){
                float bar=min(abs(ybar-.23f),abs(ybar-1.18f));
                if(bar<.093f || abs(ybar-.24f-brace*1.92f)<.089f)color=encoreWhite*.092f*(.42f+dust);
            }
            if(x>16 && x<19.11f && y>5.49f) {
                float internal=abs((x-17.6f)+.41f*sin(y*.19f));
                if(internal<.94f){
                    float box=abs(fract(y*1.61f)-.5f);
                    color=metal*(box<.44f?.52f:3.21f)*(1-smoothstep(.56f,.91f,internal));
                }
            }
            if(y<3.51f){
                float box=fract(x*.89f);
                color=metal*(.21f+.57f*box);
                if(abs(y-3.28f)<.083f)color=encoreGold*(.61f+1.41f*chase);
                if(abs(y-1.87f)<.071f)color=encoreMint*.76f;
            }
            if(x<5.8f && y<5.76f) {
                color=metal;
                if(y>4.18f && y<5.21f)color=encoreMint*(.39f+.82f*chase);
                if(y>5.64f)color=encoreGold*.74f;
            }
            float boxTop=abs(y-5.97f);
            if(x<.57f && boxTop<.47f)color=metal;
            if(length(float2(p.x,y-6.52f))<.251f)color=metal;
            float2 arm=float2(.42f,6.2f);
            float2 elbow=float2(.91f,6.23f+.18f*sin(beat*.81f));
            float2 wave=float2(1.04f+.16f*cos(beat),6.83f+.22f*sin(beat*.81f));
            if(min(distanceLine(p,arm,elbow),distanceLine(p,elbow,wave))<.104f)color=metal;
        }
        if(x>15.89f && x<18.46f && y>10.47f && y<19.02f) {
            float lean=x-.047f*(y-15.0f);
            float speaker=abs(lean-17.19f);
            if(speaker<.71f) {
                depth=entry;
                float seam=abs(fract(y*1.67f)-.5f);
                color=float3(.002f,.004f,.007f)+encoreWhite*(seam>.399f?.022f:.001f);
                if(speaker>.56f)color+=encoreGold*.036f;
            }
        }
        if(x>18.96f && x<44.0f) {
            float slant=abs(x-31.48f)*.257f+18.78f;
            float a=abs(fract(x*.54f)-.5f);
            float k=y-slant;
            if(k>-.87f && k<.31f) {
                if(abs(k+1.71f*a)<.134f || k>.08f || k<-.64f){
                    color=encoreWhite*.045f;
                    depth=entry;
                }
                if(k>0 && k<.12f)color=encoreMint*.52f;
            }
            if(x>21.73f && x<37.8f && y<slant-.81f && y>7.41f) {
                float brace=abs(fract(x*.187f)-.5f);
                if(brace<.024f){
                    color=float3(.024f,.023f,.039f);
                    if(brace<.009f)color=encoreMint*.19f;
                    depth=entry;
                }
            }
        }
        if(abs(x-19.17f)<.72f && y>0 && y<22.63f) {
            depth=entry;
            float upright=abs(x-19.17f);
            if(upright>.54f || abs(fract(y*.68f)-.5f)<.061f)color=encoreWhite*.087f;
            else color=float3(.008f,.011f,.017f);
        }
        if(abs(x-43.83f)<2.1f && y>0 && y<22.86f) {
            depth=entry;
            float wall=abs(x-43.83f);
            color=float3(.006f,.009f,.018f);
            if(wall>1.72f)color=encoreViolet*.13f;
            if(y>4.6f && y<21.37f && wall<.88f){
                color=encoreGold*.85f*sq(.5f+.5f*cos(y*.61f+beat*.76f));
                if(abs(fract(y*.91f)-.5f)>.39f)color*=.14f;
            }
        }
        return color;
    }

    float3 encoreLights(LaserRig rig,Field f,float t,float beat,float low,float mid,float high,float hit) {
        float3 sum=0;
        float move=beat*tau/16;
        float sweep=cos(move);
        float arch=.5f+.5f*sin(move/2);
        float amount=.42f+.56f*low+.27f*hit;
        for(int i=-7;i<=7;i++){
            float j=float(i),w=j/7;
            float3 head=float3(j*2.53f,20.68f,87.64f);
            float sway=sin(move+w*3.61f);
            float power=.31f+.75f*sq(.5f+.5f*cos(w*6.19f-move*2));
            float peel=.5f+.5f*cos(move*2-.81f);
            float3 target=float3(w*(28.8f-31.2f*arch+16.74f*peel)+17.1f*sweep,
                                 16.73f+6.54f*sway+8.36f*arch-8.42f*peel,34.6f);
            float3 dye=mix(encoreWhite,encoreMint,.49f+.45f*sway);
            dye=mix(dye,encoreGold,peel*.32f);
            float column=rig.beam(head,target,16.1f);
            sum+=dye*amount*power*(column*.82f+rig.glow(head,.64f)*2.6f);
        }
        for(int side=-1;side<=1;side+=2){
            float s=float(side);
            float3 apex=float3(43.83f*s,23.3f,87.34f);
            float hinge=sin(move+s*.69f);
            for(int j=-3;j<=3;j++){
                float a=float(j)/3;
                float3 aim=float3(-s*(5.94f+8.21f*arch+a*15.63f),
                                  17.6f+hinge*7.44f+a*(7.1f+3.9f*arch),35.17f);
                float pulse=.5f+.5f*cos(a*4.16f-move*2);
                float3 paint=mix(encoreViolet,encoreWhite,pulse*.34f);
                sum+=paint*(.51f+high*.52f)*rig.beam(apex,aim,5.62f)*(.62f+.47f*pulse);
            }
            sum+=encoreWhite*rig.glow(apex,.93f)*(.88f+mid);
            for(int bracket=0;bracket<4;bracket++){
                float station=23.64f+float(bracket)*5.33f;
                float3 sideHead=float3(station*s,abs(station-31.48f)*.257f+17.59f,87.76f);
                sum+=encoreMint*rig.glow(sideHead,.69f)*(.46f+.41f*mid);
            }
            for(int j=0;j<5;j++){
                float a=float(j);
                float3 lamp=float3(s*(6.65f+a*7.02f),3.86f,85.03f);
                float z=sin(move+.56f*a);
                float3 ground=float3(s*(a*5.36f+16.54f*hinge),4.13f+4.25f*(z+1.0f),23.16f);
                float level=.39f+.76f*sq(.5f+.5f*cos(move*2+a));
                sum+=encoreGold*amount*level*(rig.beam(lamp,ground,17.1f)*.69f+rig.glow(lamp,.71f)*2.51f);
            }
        }
        float2 haze=rig.view.xy*8.27f+float2(.18f*t,-.117f*t);
        float vapor=f.cloud(haze);
        float air=f.cloud(haze*2.93f+vapor+float2(0,.17f*t));
        return sum*(.17f+.83f*vapor*air+.28f*air);
    }


    // Intersect successive staggered rows, nearest first. Each person has a
    // stable height, build and phase. Arms pivot at shoulders and elbows, with
    // the small screen following the wrist of the hand holding it.
    float3 encoreAudience(Field f,float3 eye,float3 dir,float beat,float t,float low,
                          float mid,float hit,float3 behind,thread float &depth) {
        if(dir.y>-.019f)return behind;
        float from=eye.z+(eye.y-2.54f)*dir.z/max(.01f,-dir.y);
        if(from>82.0f)return behind;
        float spacing=.712f;
        float heads=eye.z+(eye.y-1.77f)*dir.z/max(.01f,-dir.y);
        float start=max(floor(from/spacing),floor(heads/spacing)-6.0f);
        float3 dark=float3(.0021f,.0024f,.0041f);
        float3 subject=behind;
        for(int j=0;j<13;j++) {
            float row=start+float(j);
            float z=row*spacing;
            if(z>82)break;
            float range=(z-eye.z)/dir.z;
            if(range>.01f && range<depth) {
                float2 xy=eye.xy+dir.xy*range;
                if(xy.y<.16f)break;
                if(abs(xy.x)>50.71f)continue;
                float offset=f.noise(float2(11,row)).y;
                float column=floor(xy.x/.602f+offset+.5f);
                float4 dna=f.noise(float2(column,row));
                float4 gear=f.noise(float2(row+68,column+137));
                float rhythm=beat*tau*(gear.y>.29f?.5f:.25f);
                float drift=sin(dna.y*tau+rhythm*.5f);
                float bob=sq(.5f+.5f*sin((dna.x-.5f)*2.7f+rhythm));
                float jump=gear.g>.79f ? (.073f+.17f*low)*bob:0;
                float height=1.36f+.41f*dna.z+jump+.039f*drift;
                float2 q=xy-float2((column-offset)*.602f+(dna.x-.5f)*.092f,height);
                float shift=.054f*drift+.023f*(dna.z-.5f);
                float shoulder=.178f+.084f*dna.y;
                float radius=.091f+gear.r*.033f;
                float2 head=q-float2(shift,0);
                float cranium=length(head*float2(1,.78f+.21f*gear.g))-radius;
                if(dna.a>.72f && head.y<0)cranium=min(cranium,max(abs(head.x)-radius,abs(head.y+.06f)-.097f));
                float body=length(float2(q.x*.76f,1.31f*max(.0f,q.y+.27f)))-shoulder*.77f;
                float neck=max(abs(q.x-shift*.63f)-.069f,abs(q.y+.114f)-.09f);
                float outside=min(cranium,min(body,neck));
                bool screen=false;
                float limb=.9f;
                if(gear.x>.624f && q.y>-.33f) {
                    for(int side=-1;side<=1;side+=2) {
                        float hand=float(side);
                        if(gear.x<.916f && side!=(dna.x>.5f?1:-1))continue;
                        float wave=sin(t*2.89f+hand*1.93f+dna.x*11);
                        float2 elbow=float2(hand*(shoulder-.042f+.029f*wave),.014f+.061f*bob);
                        float2 wrist=elbow+float2(wave*.093f-.051f*hand,.18f+.135f*gear.a+.078f*bob);
                        elbow.x-=hand*.058f*gear.g;
                        wrist.x-=hand*.065f*gear.g;
                        float arm=distanceLine(q,float2(hand*shoulder*.7f,-.235f),elbow)-.049f;
                        float forearm=distanceLine(q,elbow,wrist)-.036f;
                        float palm=length((q-wrist)*float2(1,.65f))-.049f;
                        if(gear.y>.56f){
                            float2 tip=wrist+float2(.035f*drift,.114f);
                            palm=min(palm,distanceLine(q,wrist,tip)-.014f);
                        }
                        limb=min(limb,min(arm,min(forearm,palm)));
                        outside=min(outside,limb);
                        if(gear.a>.78f && hand>0){
                            float2 phone=abs(turn(q-wrist,.16f*wave)-float2(.0f,.043f));
                            float border=max(phone.x-.049f,phone.y-.084f);
                            outside=min(outside,border);
                            screen=border<-.012f;
                        }
                    }
                }
                if(outside>.0f)continue;
                depth=range;
                float focus=sin(t*.84f+z*.083f)*11.7f;
                float activity=.36f+.64f*sq(.5f+.5f*cos(beat*tau/8+xy.x*.33f+z*.17f));
                float wash=exp2(-sq((xy.x-focus+z*.11f)*.14f));
                float2 normal=float2(q.x/max(.01f,shoulder),max(0.0f,q.y+.27f)*8.1f);
                if(cranium<min(body,limb))normal=float2(q.x-shift,q.y*.87f)/radius;
                if(limb<min(cranium,body))normal=float2(sign(q.x)*.38f,.28f);
                float back=sqrt(saturate(1-dot(normal,normal)));
                float incidence=saturate(dot(normal,float2(sin(beat*.43f+z*.071f)*.83f,.76f))-.56f*back);
                float shine=exp2(-sq(outside*87.0f));
                float3 rim=mix(encoreMint,encoreGold,gear.a);
                float3 cloth=mix(float3(.027f,.014f,.027f),float3(.021f,.067f,.071f),gear.a);
                float3 shirt=mix(dark,cloth,sq(dna.g)*gear.b);
                if(cranium<.0f)shirt*=.38f;
                float power=(.56f+.67f*mid+.19f*hit)*activity;
                subject=shirt*(.27f+.75f*power);
                float reach=.39f+.57f*smoothstep(8.0f,41.0f,range);
                subject+=rim*power*(.58f*incidence+.11f*shine)*(.16f+.41f*wash)*reach;
                if(limb<0)subject+=rim*wash*.017f;
                subject+=encoreMint*wash*power*max(.0f,cranium)*.037f;
                if(screen)subject=mix(encoreWhite,encoreMint,.31f*gear.b)*(.69f+1.15f*gear.r);
                subject+=encoreViolet*(.003f+.013f*power)*smoothstep(16.0f,84.0f,z);
                break;
            }
        }
        return subject;
    }


    kernel void encore(constant Drive &u [[buffer(0)]],texture2d<float> tiles [[texture(0)]],
                        texture2d<half,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
        Field f={tiles};
        float2 uv=domain(p,dst,u);
        float t=u.t,beat=u.beat;
        float3 eye=float3(8.13f*sin(t*.15f),6.39f+2.93f*cos(t*.169f),6.28f+7.14f*sin(t*.114f));
        float focal=.851f+.036f*sin(t*.14f);
        float3 dir=ray(uv,float3(-eye.x/91.0f,(14.7f-eye.y)/88.0f+.011f*sin(t*.16f),1.0f),focal,.014f*sin(t*.31f));
        float angle=1.0f/(focal*float(dst.get_height()));
        float depth=1000;
        float2 haze=dir.xy*6.89f+float2(.14f*t,.071f*t);
        float cloud=f.cloud(haze);
        float veil=f.cloud(haze*2.41f+cloud*1.73f);
        float3 dusk=mix(float3(.057f,.022f,.085f),float3(.001f,.004f,.021f),
                            smoothstep(-.09f,.37f,dir.y));
        float3 color=dusk*(.45f+1.15f*cloud);
        float2 canopy=eye.xy+dir.xy*((166.0f-eye.z)/dir.z);
        float drop=.25f+.47f*u.low+.19f*u.hit+.24f*u.high;
        EncoreShells sky={f,166.0f*angle,beat,drop,canopy};
        float3 festivity=sky.show();
        color+=festivity;
        color=encoreStands(f,eye,dir,t,beat,color,depth);
        color=encoreDeck(f,eye,dir,t,beat,u.low,u.mid,color,depth);
        if(dir.y<-.019f && eye.y+dir.y*(84.0f-eye.z)/dir.z<1.54f){
            color=float3(.003f,.005f,.009f);
        }
        color=encoreAudience(f,eye,dir,beat,t,u.low,u.mid,u.hit,color,depth);
        LaserRig rig={eye,dir,depth,angle*.54f};
        float3 lights=encoreLights(rig,f,t,beat,u.low,u.mid,u.high,u.hit);
        float mask=exp2(-sq((dir.y-.021f)*5.4f))*smoothstep(2.6f,81.0f,depth);
        float wake=sq(.5f+.5f*cos((beat-1.1f)*tau/4.0f));
        float3 mist=mix(encoreViolet,encoreGold,.24f+.16f*sin(t*.42f));
        color+=mist*(.058f+.038f*u.low)*mask*(.31f+veil)*cloud;
        color+=encoreGold*mask*sq(veil)*wake*.058f;
        color+=lights;
        dst.write(half4(half3(clamp(color,0.0f,40.0f)),0),p);
    }

    """
}
