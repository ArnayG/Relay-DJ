// DÁKITI, 205.09 s. Everything in this exposure is generated analytically.
// Shot times are source seconds, including during scratching and pitch rides.
// The only shared code is the lens, noise and linear-light print pipeline.
float dkInk(float x,float w) {return 1-smoothstep(-w,w,x);}
float dkBar(float2 p,float2 b) {return max(abs(p.x)-b.x,abs(p.y)-b.y);}
float dkEdge(float2 p,float2 a,float2 b){
    float2 v=b-a;return length(p-a-v*saturate(dot(p-a,v)/dot(v,v)));
}
float dkSpot(float2 p,float w){return exp2(-dot(p,p)/(w*w));}

struct IslandCut {
    Field f;
    float s,beat,kick,bass;
    float surf(float2 p)const{
        p.y+=s*.43;
        return .53*f.noise(p*float2(1,3.6)).r+.26*f.noise(p*float2(3.4,14)-s*.72).g+
               .14*f.noise(p*float2(8,30)+s*1.22).b+.07*f.noise(p*float2(21,65)).r;
    }
    // Low, oblique horizon. A long exposure smears the passing hull's wake.
    float3 coast(float2 p,float horizon,float twilight,float sun,float night)const{
        float h=p.y-horizon;
        float2 q=float2(p.x,abs(h));
        float foam=0,light=0;
        if(h<0){
            float z=.83/(.043-h);
            float2 ocean=float2(p.x*z,z);
            float n=surf(ocean);
            float chop=n-.50;
            q+=float2((f.raw(ocean*5)-.5)*.26,chop*.55)*min(1.,-h*17);
            light=(.2+1.2*n)*pow(max(0.,1-abs(q.x-sun)*2.5),8.);
            foam=smoothstep(.68,.86,n);
        }
        float3 zenith=mix(float3(.021,.14,.18),float3(.021,.025,.087),twilight);
        float3 rim=mix(float3(.62,.65,.5),float3(1.1,.29,.095),twilight);
        float cloud=f.cloud(q*float2(3.8,5.9)+float2(.051*s,.02*s));
        float3 sky=mix(zenith,rim,exp2(-max(0.,q.y)*6));
        sky=mix(sky,sky*.30+float3(.061,.094,.111),smoothstep(.34,.76,cloud)*.81);
        sky+=float3(.38,.22,.126)*smoothstep(.56,.75,cloud)*exp2(-3*abs(q.x-sun));
        float2 spot=q-float2(sun,.065);
        sky+=float3(1,.42,.17)*(.46*dkSpot(spot,.24)+2*dkSpot(spot,.046)+5*dkInk(length(spot)-.032,.002));
        sky=mix(sky,float3(.001,.005,.016)+float3(.092,.02,.016)*exp2(-18*abs(q.y))+
                float3(.02,.095,.17)*exp2(-9*abs(q.y-.13)),night);
        if(h>=0) {
            float lightLine=pow(f.raw(float2(floor(p.x*224),1.2)),9.)*exp2(-abs(h-.004)*275);
            return sky+night*lightLine*float3(2.8,1.09,.48);
        }
        float3 water=mix(float3(.002,.068,.076),float3(.002,.008,.022),twilight);
        return (sky*(.40*exp2(4*h)+.042)+water*(1+q.y*.6)+
                float3(.96,.52,.23)*light*(1.35-night)+foam*float3(.14,.18,.19))*(1-.48*night);
    }
    // A cutaway to a three-level yacht, with a wind-blown spray veil.
    float3 vessel(float2 uv,float c,bool late)const{
        float scale=late ? .95:mix(.39,1.27,smoothstep(5.,15.9,s));
        if(s>40.&&!late)scale=1.42+.23*c;
        float h=-.10-.17*sin(c*.32);
        float2 p=turn(uv,.024*sin(c*.9)+.115*exp(-c*.34));
        float3 col=coast(p,h,.19,.4,.13);
        if(s>40.&&!late)col*=float3(.81,.93,1.03);
        float2 r=(p-float2(late ? .39-.17*c:(s>40. ? -.41-.071*c:.95-.078*s),h-.012))/scale;
        float x=r.x,y=r.y+.013*sin(6*x+s*2.1);
        if(r.x>0)r.y-=.045*r.x;
        r.x-=.028*sin(1.72*c);
        float wav=surf(float2(x*4+2*s,y*2));
        float d=max(abs(x-.027)-.49-.85*y,max(-y,y-.141+.057*x-.2*x*x));
        float aft=dkBar(r-float2(.131,.19),float2(.31,.067));
        float gl=dkBar(r-float2(.117,.23),float2(.328,.024));
        aft=max(aft,-x-.34+y*.91);
        gl=max(gl,-x-.32+y*.91);
        d=max(d,x-.456-.10*y);
        d=min(d,aft);
        d=min(d,dkBar(float2(x-.094,y-.188-.027*x),float2(.33,.008)));
        d=min(d,dkBar(float2(x-.156,y-.258),float2(.271,.009)));
        d=min(d,dkBar(float2(x-.16,y-.27),float2(.155,.045)));
        d=min(d,dkBar(float2(x-.267,y-.33),float2(.059,.016)));
        d=min(d,dkBar(r-float2(.207,.276),float2(.196,.022)));
        d=min(d,dkBar(r-float2(.125,.348),float2(.005,.09)));
        d=min(d,dkBar(r-float2(.129,.383),float2(.052,.003)));
        float mast=abs(fract((r.x+.003)*22)-.5);
        d=min(d,max(dkBar(r-float2(.23,.311),float2(.066,.018)),mast*.1-.017));
        float rail=abs(y-.168+.057*x-.2*x*x);
        d=min(d,max(abs(x+.295)-.27,min(rail-.002,max(rail-.025,mast*.1-.002))));
        float3 steel=mix(float3(.006,.029,.046),float3(.24,.32,.34),smoothstep(.014,.20,y));
        steel*=.39+.32*cos(x*4-.12*s)+.27*exp2(-abs(y-.167+x*.04)*122);
        steel*=1.-.7*dkInk(dkBar(float2(x+.018,y-.087+.038*x),float2(.493,.004)),.001);
        steel=mix(steel,float3(.002,.009,.019),max(dkInk(gl,.0018),dkInk(max(dkBar(r-float2(.06,.11),float2(.295,.016)),mast*.1-.011),.0015)));
        steel+=float3(.84,.48,.25)*.74*exp2(-abs(d)*209)*smoothstep(.09,.31,y);
        col=mix(col,steel,dkInk(d,.0025/scale));
        float spray=exp2(-sq((y-.014)/.056))*smoothstep(-.61,-.4,x)*smoothstep(.25,.84,wav);
        col+=spray*float3(.39,.61,.61)+float3(3,.55,.17)*dkSpot(r-float2(.125,.44),.007);
        return col;
    }
    // Moving, anonymous shadows projected on veils of spray. The angles of
    // shoulders and elbows follow a delayed pulse at each point on the beach.
    float dancer(float2 p,float phase)const{
        float stepTime=.784*beat+1.86*phase;
        float sway=sin(stepTime),bounce=.022*cos(beat*3.14159+phase);
        float coat=step(.79,cos(1.3*phase));
        float2 hips=float2(.056*sway,.419+bounce);
        float2 neck=hips+float2(.064*sin(1.47*s+phase)-.045*sway,.288+.023*sin(stepTime));
        float2 head=neck+float2(.013*sin(stepTime),.089);
        float d=length((p-head)*float2(1,.83))-.054;
        d=min(d,dkEdge(p,neck,head)-.033);
        float y=saturate((p.y-hips.y)/.285);
        float width=.056+.021*sq(1.-y*2.)+.019*smoothstep(.38,.81,y)+coat*.034;
        d=min(d,dkEdge(p,hips,neck-float2(0,.036))-width);
        float2 braid=head+float2(.108*sin(.76*s+phase)+.075,.016*cos(phase)-.179);
        if(phase<0){
            d=min(d,dkEdge(p,head,braid)-.036);
            d=min(d,length((p-head-float2(.012,.003))*float2(1,.834))-.066);
        }
        for(int i=-1;i<=1;i+=2){
            float a=float(i);
            float2 knee=float2(.044*a+.043*sway+.019*sin(stepTime+a),.216+.011*sway);
            float2 foot=float2((.097+.038*cos(phase))*a,.045);
            float2 thigh=hips+float2(.044*a,0);
            d=min(d,dkEdge(p,thigh,knee)-(.031+.017*smoothstep(.215,.4,p.y)+.009*coat));
            d=min(d,dkEdge(p,knee,foot)-.022-.013*exp2(-sq((p.y-.146)*18))-.01*coat);
            d=min(d,dkEdge(p,foot,foot+float2(a*.043,-.021))-.022);
            float2 shoulder=neck+float2(.084*a,-.045);
            float phi=1.14*sin(.81*s+phase*3+a*.86)-.44+.14*sway;
            float2 elbow=shoulder+float2(.147*a*cos(phi),.15*sin(phi));
            float phi2=phi+.67+.64*sin(stepTime+phase+a);
            float2 hand=elbow+float2(.145*a*cos(phi2),.16*sin(phi2));
            d=min(d,dkEdge(p,shoulder,elbow)-.031-.017*coat);
            d=min(d,dkEdge(p,elbow,hand)-.023-.011*coat);
            d=min(d,length((p-hand)*float2(1,.73))-.026);
        }
        return d;
    }
    float3 bandstand(float2 p,float c,bool night)const{
        float az=.68*sin(s*.185)+.18;
        float range=night ? 3.7+.81*cos(c*.7):4.8+1.65*cos((s-30)*.34);
        float3 eye=float3(sin(az)*range,1.42+.51*sin(s*.47),-cos(az)*range);
        float3 aim=float3(.38*sin(s*.41),1.12,0)-eye;
        float3 r=ray(p,aim,1.19,.027*sin(s*.75));
        float3 col=coast(float2(p.x,r.y),-.036,1,.39,night ? .98:.09);
        float3 size=float3(1.53,1.24,1.36);
        eye.y-=size.y;
        bool reflection=r.y<0 && -(eye.y+size.y)/r.y<range-1.57;
        if(reflection){
            float2 sea=(eye+r*(-(eye.y+size.y)/r.y)).xz;
            float noise=surf(sea)-.5;
            eye.y=-eye.y-2*size.y;
            r.y=-r.y+noise*.093;r.x+=noise*.046;
        }
        float3 invR=1./(r+1e-7);
        float3 ends=-eye*invR,span=size*abs(invR);
        float3 lo=ends-span,hi=ends+span;
        float t0=max(lo.x,max(lo.y,lo.z)),t1=min(hi.x,min(hi.y,hi.z));
        if(t1<t0||t0<0)return col;
        float3 led=float3(1,.51,.30)*(1.10+.42*kick);
        for(int i=0;i<2;i++){
            float3 xyz=eye+r*(i==0 ? t1:t0);
            float3 g=size-abs(xyz);
            float second=max(min(g.x,g.y),min(max(g.x,g.y),g.z));
            float frame=min(second,abs(fract((g.x<g.z ? xyz.z/2.72:xyz.x/3.06)*3.)-.5)*.65);
            if(g.y<.002)frame=min(second,min(abs(fract(xyz.x-.5)-.5),abs(fract(xyz.z-.5)-.5)));
            float3 metal=float3(.006,.014,.023)+float3(.83,.7,.54)*.46*exp2(-abs(frame-.008)*460);
            col=col*.81+float3(.003,.009,.016)+.052*float3(.85,.81,.79)*exp2(-abs(r.x-.1)*15);
            if(xyz.y < -1.14){
                col=led*(.57+1.75*exp2(-28*min(g.x,g.z)))+.35;
            }
            col=mix(col,metal,dkInk(frame-.017,.006));
            col+=led*.029*exp2(-abs(frame-.015)*57);
            if(i==0){
                float3 q=eye-r*(eye.z/r.z);
                if(abs(q.x)<1.47 && abs(q.y)<1.24){
                    for(int k=-1;k<=1;k+=2){
                        float2 pt=q.xy+float2(float(k)*.51,1.19);
                        float person=dancer(pt/1.63,float(k)*1.8);
                        col=mix(col,float3(.006,.011,.023)+led*.06*exp2(-abs(person)*46),dkInk(person,.009));
                        float2 cone=pt-float2(.64*k,.47);
                        float speaker=dkBar(cone,float2(.193,.465));
                        float driver=min(length(cone-float2(0,-.14))-.15,length(cone-float2(0,.22))-.073);
                        col=mix(col,float3(.16,.125,.094)*(.25+.75*dkInk(-driver,.006)),dkInk(speaker,.004));
                    }
                    float mixer=dkBar(q.xy+float2(0,.47),float2(.965,.085));
                    mixer=min(mixer,dkBar(float2(abs(q.x)-.69,q.y+.84),float2(.017,.4)));
                    col=mix(col,float3(.026,.04,.047)+led*.37*exp2(-abs(q.y+.39)*80),dkInk(mixer,.008));
                }
            }
        }
        return reflection ? col*float3(.31,.29,.37):col;
    }
    float3 embers(float2 p,float c,bool dusk)const{
        float push=smoothstep(0.,7.,c);
        float2 q=turn(p,.041*sin(.88*c))*(1.-push*.32);
        q.y+=push*.076;
        float3 col=coast(q,-.058,1,.31,dusk ? .44:1.);
        q.x+=.17*sin(.65*c);
        float sand=smoothstep(.062,.18,-q.y+.018*sin(q.x*7));
        float n=f.cloud(q*float2(23,94));
        col=mix(col,float3(.036,.012,.007)*(.34+n)*exp2(-abs(q.x)*1.3),sand);
        float2 a=q+float2(0,.236);
        float h=a.y;
        float2 air=a*float2(8.2,4.5)-float2(0,s*2);
        float plume=f.cloud(air);
        a.x+=.25*h*sin(s*2.3+h*5)+.118*(plume-.5);
        float d=abs(a.x)+.283*max(0.,h)-.128-.016*kick;
        float flame=dkInk(d+(f.cloud(air*2.4)*.21-.095)*(.8+h),.05)*smoothstep(-.04,.03,h);
        col+=float3(1,.146,.021)*(flame*(2.04+1.75*plume)+.78*dkSpot(a-float2(0,.11),.23));
        col+=float3(.71,.26,.056)*flame*exp2(-abs(h)*4)*7;
        col+=float3(.82,.12,.023)*dkSpot(a*float2(.44,2),.247)*.4;
        for(int i=0;i<3;i++){
            float2 dots=a*float2(15,7)*(1+float(i)*.71)-float2(.56*s,2*s);
            float2 cell=floor(dots);
            dots=fract(dots)-.5;
            dots.x+=.26*sin(cell.y*2+cell.x+.8*s)+dots.y*.22;
            col+=float3(6,1.52,.21)*dkSpot(dots*float2(2,.68),.06)*smoothstep(.45,.85,hash(cell))*
                    dkSpot(a-float2(0,.30),.48)*smoothstep(.04,.14,h);
        }
        // Shadows pass between us and the fire, rather than icons over the sky.
        for(int i=-3;i<=3;i++){
            float j=float(i);
            if(i==0)continue;
            float near=fract(.42*j+.178);
            float2 w=q-float2(j*.242+.057*cos(s*.89+j*3),-.213-.26*near);
            w/=.514+.54*near;
            if(abs(w.x)>.47) continue;
            w.x+=.016*(f.cloud(w*float2(16,31.)-float2(0,s*1.3))-.5);
            float body=dancer(w,j*1.61);
            float rim=exp2(-abs(body)*91)*saturate(-w.x*sign(j)*7);
            col=mix(col,float3(.003,.003,.009)+float3(.49,.064,.012)*rim,dkInk(body,.012+.033*near));
        }
        return col;
    }
    float3 shades(float2 p,float c)const{
        float2 v=turn(p,.137*sin(s*.9))*(1.23+.2*sin(.72*s));
        v.x=abs(v.x)-.351;
        v.y+=.063-.14*v.x;
        float2 b=float2(.263,.175)+v.y*float2(.13,0);
        float2 corner=abs(v)-b;
        float r=length(max(corner,0.))+min(max(corner.x,corner.y),0.)-.048;
        float3 c1=embers(p*.65,c,false);
        float3 c2=embers((v-float2(.043,0))*.98,c,false);
        float3 col=mix(c1*.21,c2*float3(.77,.41,.29)+float3(.024,.014,.014),dkInk(r,.007));
        float rim=min(abs(r)-.033,dkBar(float2(v.x+.34,v.y-.111),float2(.075,.034)));
        float3 spec=float3(.12,.069,.040)+float3(1.35,.69,.27)*exp2(-4*abs(v.y+.065+v.x))+
                    float3(.09,.46,.7)*exp2(-14*abs(v.x+.2));
        col=mix(col,spec,dkInk(rim,.008));
        col+=float3(1,.29,.036)*exp2(-abs(v.x+.55*v.y-.24*sin(s*1.13))*35)*.62*dkInk(r,.014);
        return col;
    }
    float3 chamber(float2 p,float c,bool returning)const{
        // The first room rolls upright. The second opens at the far end and
        // unravels like light travelling through a water-filled mirror.
        float roll=returning ? .074*sin(c*.74):3.14159265*(1-smoothstep(1.,8.4,c));
        float2 uv=turn(p,roll);
        float warp=smoothstep(139.96,153.5,s);
        uv+=warp*(f.noise(uv*3.7+s*.75).rg-.5)*.099;
        float3 eye=float3(.31*sin(.67*c),.19*sin(c*.8),-1.6+1.18*cos(c*.58));
        float3 r=ray(uv,float3(-.077*sin(c*.67),-.03+.044*sin(c*.81),1),.78+.124*sin(.43*c),0);
        float3 inv=1./(r+1.e-7);
        float3 dist=(sign(r)*float3(1.88,1.88,6.2)-eye)*inv;
        float t=min(dist.x,min(dist.y,dist.z));
        float3 w=eye+r*t;
        bool wall=dist.x==t;
        float2 q=float2(wall ? w.y:w.x,w.z);
        float3 steel=float3(.063,.191,.292);
        float light=saturate(.42+.37*sin(1.33*c)+.14*kick);
        float3 col=steel*(.22+light*(.6+.45*sin(w.z*2.93)));
        float bars=abs(fract(q.y*.6+.5)-.5);
        float strip=wall ? bars:min(abs(abs(q.x)-1.43),bars+.11*step(.58,abs(q.x)));
        col*=.7+.37*f.cloud(q*float2(7,.29)+s*.13);
        col+=float3(.4,.86,1.13)*(.017/(strip+.022)+1.47*dkInk(strip-.014,.006))*(.31+.69*light);
        col*=1-.79*dkInk(abs(bars-.047)-.018,.004);
        if(t==dist.z){
            float a=dkBar(w.xy+float2(0,.34),float2(.96,1.48));
            col=steel*(.24+.76*sin(w.x*3.2+s*.59)*.42)+float3(.31,.61,.70)*(.12/(abs(a)+.06));
            col+=float3(.53,.92,1.2)*dkInk(a,.058)*(.18+1.54*warp);
        }
        // Vertical mercury ripples run down the silhouette and into its mirror.
        float3 pt=eye+r*((2.72-eye.z)/r.z);
        float2 shape=pt.xy;
        shape.x=1.88-abs(fmod(abs(shape.x)+1.88,7.52)-3.76);
        shape.y=abs(shape.y+1.88);
        float wobble=f.cloud((shape-float2(0,s*1.6))*float2(11,2.7));
        shape.x+=(wobble-.5)*(.106+warp*.71);
        float2 mirror=shape/3.29;
        mirror.x+=.029*(wobble-.5);
        float d=dancer(mirror,returning ? 3.36:0.);
        float silk=sin(19*shape.y+wobble*2.2+1.36*s);
        d+=.007*silk;
        float rim=exp2(-abs(d)*63.);
        float3 shell=float3(.004,.014,.027)+float3(.42,.74,.87)*(rim*.42+smoothstep(.27,.83,wobble)*(.39+.17*silk));
        shell+=float3(.91,.65,.39)*pow(saturate(wobble+.023),12.);
        col=mix(col,shell,dkInk(d,.015+warp*.035)*(abs(pt.x)<1.88&&pt.y> -1.88 ? 1.:.37));
        return col*(.52+light*.61);
    }
    float3 wakes(float2 p,float c)const{
        float2 q=turn(p,.069*sin(c*.66));
        float horizon=-.024+.121*sin(.52*c);
        float3 col=coast(q,horizon,.71,.34,c<7 ? .94:.21);
        for(int j=-1;j<=1;j+=2){
            float a=float(j);
            float2 hull=float2(a*.29+.22*sin(.72*c+a*.6),horizon-.085+.021*cos(s*4+a));
            float2 v=(q-hull)*(1.09+.41*cos(.54*c+a));
            float height=-v.y;
            float spray=surf(v*float2(4,1)+float2(.36*s,s*.37));
            float path=abs(v.x+.59*height*cos(c*.72+a*.6))-.033-.5*height;
            float trail=exp2(-sq((path+spray*.16-.081)/(.045+.19*max(0.,height))));
            col+=float3(.72,.77,.68)*trail*sq(spray)*smoothstep(-.093,.042,height);
            float boat=length(v*float2(.33,1))-.041;
            boat=max(boat,-v.y-.016);
            boat=min(boat,dkEdge(v,float2(-.051,0),float2(.056,.074))-.018);
            float lean=.042+.021*sin(c*1.67+a);
            float2 grip=float2(.075,.106),hip=float2(-.048,.087),back=hip+float2(lean,.081);
            boat=min(boat,dkEdge(v,float2(.051,.02),grip)-.006);
            boat=min(boat,dkEdge(v,float2(.026,.034),hip)-.025);
            boat=min(boat,dkEdge(v,hip,back)-.027);
            boat=min(boat,dkEdge(v,back,grip)-.009);
            boat=min(boat,length(v-back-float2(.018,.033))-.022);
            col=mix(col,float3(.002,.008,.013),dkInk(boat,.004));
            col+=float3(2.2,.12,.04)*dkSpot(v-float2(.044,.008),.011);
        }
        return col;
    }
    // Analytic ray/ellipsoid intersections for the individual diving bells.
    // Local z points aft. Banking the entire vehicle also banks the light bar.
    void pod(float3 ro,float3 rd,float3 center,float3 radii,int part,
             thread float &dist,thread float3 &normal,thread int &id)const{
        float3 d=rd/radii,o=(ro-center)/radii;
        float a=dot(d,d),b=dot(d,o),h=b*b-a*(dot(o,o)-1.);
        if(h<0)return;
        float t=(-b-sqrt(h))/a;
        if(t<.005||t>dist)return;
        dist=t;normal=normalize((o+t*d)/radii);id=part;
    }
    float3 sub(float3 col,float3 eye,float3 look,float yaw,float strength)const{
        float3 ro=eye,rd=look;
        ro.xz=turn(ro.xz,yaw);rd.xz=turn(rd.xz,yaw);
        float roll=.127*sin(1.3*s+eye.x);
        ro.xy=turn(ro.xy,roll);rd.xy=turn(rd.xy,roll);
        float t=99;float3 n=0;int id=0;
        pod(ro,rd,float3(0,.0,.32),float3(.89,.409,1.49),1,t,n,id);
        pod(ro,rd,float3(0,.51,.022),float3(.725,.799,.731),2,t,n,id);
        pod(ro,rd,float3(0,.25,.11),float3(.832,.11,.865),3,t,n,id);
        pod(ro,rd,float3(0,.53,.956),float3(.586,.535,.52),1,t,n,id);
        float3 lamps=0;
        for(int i=-1;i<=1;i+=2){
            float a=float(i);
            pod(ro,rd,float3(a*.82,-.145,.19),float3(.337,.352,1.38),1,t,n,id);
            pod(ro,rd,float3(a*.82,-.145,-.978),float3(.294,.30,.145),4,t,n,id);
            pod(ro,rd,float3(a*.928,.57,.19),float3(.033,.69,.085),3,t,n,id);
            pod(ro,rd,float3(a*.854,1.14,.19),float3(.119,.143,.069),3,t,n,id);
            pod(ro,rd,float3(a*.812,.555,-.105),float3(.116,.105,.128),3,t,n,id);
            float3 lamp=float3(a*.816,.55,-.22)-ro;
            float per=length(cross(rd,lamp));
            if(dot(rd,lamp)<t+.08){
                lamps+=float3(1,.078,.012)*(8.*exp2(-sq(per/.049))+1.42*exp2(-sq(per/.21))+.26*exp2(-sq(per/.52)));
                float line=dot(rd,lamp);
                float3 rayVec=rd*line-lamp;
                lamps+=float3(.52,.077,.028)*exp2(-abs(rayVec.x)*9-abs(rayVec.y)*3)*smoothstep(-.04,.15,-rayVec.y);
            }
        }
        float3 coat=0;
        if(id!=0){
            float3 pos=ro+rd*t;
            float3 spec=reflect(rd,n);
            float3 sun=normalize(float3(.24,.88,-.42));
            float nl=max(0.,dot(sun,n));
            float rim=powr(saturate(1+dot(n,rd)),3.);
            float caustic=f.noise(pos.xz*4+s*.4).r;
            float3 hull=float3(.83,.559,.019)*(.10+nl*(.69+caustic*.27));
            if(id==1){
                coat=hull*(.6+.4*smoothstep(-.4,.17,pos.y));
                coat=mix(coat,float3(.007,.036,.052),dkInk(abs(pos.z-.5)-.122,.013));
            }
            if(id==2){
                float3 glass=float3(.002,.012,.021)+float3(.012,.124,.197)*saturate(spec.y);
                glass+=float3(.52,1.15,1.29)*(powr(saturate(dot(spec,sun)),14.)+.24*rim);
                glass+=float3(.35,.76,.85)*exp2(-abs(spec.y-.51)*13)*(.32+.61*caustic);
                float ring=abs(length((pos.xy-float2(0,.455))*float2(1.,1.16))-.552);
                glass+=float3(1.18,.078,.008)*(1.87*exp2(-ring*70)+.33*exp2(-ring*9))*smoothstep(-.04,.43,-pos.z);
                coat=glass;
            }
            if(id==3)coat=float3(.003,.011,.022)*(.45+1.7*nl);
            if(id==4){
                float2 grille=float2(abs(pos.x)-.82,pos.y+.145);
                float blade=min(abs(grille.x),abs(grille.y));
                float rail=min(blade-.016,abs(length(grille)-.26)-.018);
                float2 bladeSpin=turn(grille,s*6.);
                coat=mix(float3(.004,.011,.014)+.008*exp2(-abs(bladeSpin.x)*21),hull*1.5,dkInk(rail,.008));
            }
            coat+=float3(.29,.76,.86)*(.21*rim+1.65*powr(saturate(dot(spec,sun)),51.));
            col=mix(col,coat,strength);
        }
        return col+lamps*strength;
    }
    float3 dive(float2 p,float c,bool deep)const{
        float2 q=turn(p,.083*sin(.72*s));
        float2 cloud=q*float2(6.2,11.)-float2(.29*s,.18*s);
        float L=f.cloud(cloud);
        float shafts=f.cloud(float2((q.x-.18)/(1.35-q.y)*9+s*.16,-s*.06));
        float caustic=abs(L-.5);
        float horizon=smoothstep(.1,.66,q.y+.14*L);
        float3 col=mix(float3(.001,.007,.028),float3(.002,.091,.154),saturate(.54+.87*q.y));
        col+=float3(.009,.29,.331)*shafts*shafts*(.66+1.6*q.y);
        col+=float3(.046,.55,.59)*horizon*(.4+L+exp2(-32*caustic));
        col*=.72+.36*f.cloud(q*3+s*.16);
        if(deep){
            float3 rd=ray(q,float3(0,0,1),.99,0);
            float y=.19*sin(c*.73);
            float arc=smoothstep(2.2,9.2,c)-smoothstep(10.1,15.8,c);
            float departure=smoothstep(15.,24.,c);
            float lead=1.32*cos(c*.37);
            float depth=4.34-.85*cos(c*.66)+departure*6.;
            col=sub(col,float3(lead+.8,-.51-y,-8.3+1.42*sin(c*.72)),rd,.4*sin(c*.68),.47);
            col=sub(col,float3(-lead,-y,-depth),rd,.33*sin(c*.92)+1.18*arc,.92-.43*departure);
        }else{
            // A bright falling trace breaks the water and leaves vortices.
            float2 r=turn(q,.61-.12*c)-float2(.12,-.16+.25*cos(1.04*c));
            float trail=abs(r.x+.065*sin(12*r.y+s*4));
            float opacity=exp2(-sq(trail/.205))*smoothstep(-.38,.55,r.y);
            col+=float3(.213,.66,.68)*opacity*(.16+1.92*f.cloud(r*14+s*.89));
        }
        for(int j=0;j<3;j++){
            float scale=6.+9.*float(j);
            float2 uv=q*scale-float2(s*.41,s*(1.14+float(j)));
            float2 cell=floor(uv),b=fract(uv)-.5;
            float amp=hash(cell);
            b+=.33*float2(sin(amp*43+s*.78),cos(52*amp));
            float a=length(b);
            float air=deep ? 1.:2.1;
            float dotLight=exp2(-sq(a*21./air))+.112*exp2(-abs(a-.038*air)*115.);
            col+=float3(.32,.68,.77)*dotLight*powr(amp,deep ? 9.:1.62);
        }
        return col;
    }
    float3 expose(float2 p)const{
        // Cut list based on the chronology of TmKh7lAwnBI. The local master
        // ends before the promotional slate. The last ten seconds are a coda.
        if(s<16.18)return vessel(p,s,false);
        if(s<35.23)return bandstand(p,s-16.18,false);
        if(s<39.6)return embers(p,s-35.23,true);
        if(s<43.35)return bandstand(p,s-39.6,false);
        if(s<47.1){
            float fall=smoothstep(44.41,47.1,s);
            float2 edge=turn(p,.057+.59*fall);
            edge.y-=.37*fall;
            float3 boat=vessel(edge,s-43.35,false);
            float spray=surf(edge*float2(2,1)+s*.42);
            return mix(boat,float3(.43,.77,.82)*(spray+.6),smoothstep(.71,1.11,fall+.22*spray));
        }
        if(s<52.71)return dive(p,s-47.1,false);
        if(s<63.6)return embers(p,s-52.71,true);
        if(s<78.9)return chamber(p,s-63.6,false);
        if(s<91.95)return embers(p,s-78.9,false);
        if(s<99.6)return bandstand(p,s-91.95,true);
        if(s<105.07)return shades(p,s-99.6);
        if(s<112.5)return wakes(p,s-105.07);
        if(s<117.3)return embers(p,s-112.5,false);
        if(s<123.48)return wakes(p,s-116.35);
        if(s<130.1)return vessel(p,s-123.48,true);
        if(s<157.43)return chamber(p,s-130.1,true);
        if(s<163.8)return dive(p,s-157.43,false)*float3(1.2,1.56,1.52);
        if(s<169.75)return shades(p,s-163.8);
        if(s<174.87)return chamber(p,s-169.75,false)*float3(4.71,.154,.126)+float3(.32,.008,.008);
        float3 film=dive(p,s-174.87,true);
        if(s>192.07){
            // The yellow bells become a double reflection of the lost pavilion.
            float dissolve=smoothstep(192.07,200.2,s);
            float2 surface=p+.028*(f.noise(p*float2(4,25)-s*.31).rg-.5);
            float3 echo=bandstand(surface*(1+.23*(s-192.07)),s-192.07,true);
            film=mix(film,echo*float3(.49,1.13,1.74),dissolve);
        }
        return film*(1-smoothstep(201.46,205.06,s));
    }
};

kernel void dakiti(texture2d<float> tiles [[texture(0)]],texture2d<half,access::write> dst [[texture(1)]],
                   constant Drive &u [[buffer(0)]],uint2 xy [[thread_position_in_grid]]) {
    IslandCut scene{Field{tiles},u.air.z,u.beat,u.hit,u.low};
    float2 p=domain(xy,dst,u);
    float s=u.air.z;
    float wet=1.-smoothstep(0.,.61,min(abs(s-47.1),min(abs(s-157.43),abs(s-174.87))));
    p*=1.-.009*u.hit-.052*wet;
    float3 col=scene.expose(p);
    float offset=abs(p.x)*.91+abs(p.y)*.37;
    float blur=(.84+1.78*offset*offset+wet*4.7)*(float(dst.get_height())/540.);
    col=mix(col,float3(.18,.68,.77),wet*.4);
    col*=.96+.054*u.low+.044*u.mid;
    dst.write(half4(half3(clamp(col,0.,14.)),half(blur)),xy);
}
