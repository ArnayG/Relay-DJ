// A closed-course drift run. Units are metres, X points through
// the front bumper, Z across the axles. All of the car, wheel and
// woodland geometry is generated here, with no downloaded vehicle models.
import * as T from 'three/webgpu'
import { abs, attribute, cameraPosition, clamp, dot, exp2, float, floor, fract, length,
  max, min, mix, normalWorld, normalize, positionWorld, pow, reflect, sin, smoothstep,
  uniform, uv, vec2, vec3, cos, texture } from 'three/tsl'
import { bell, drive, field, install, surface, tau } from './studio.mjs'

const { sin:S, cos:C, PI }=Math
const white=[0.65,0.68,0.71], rubber=[0.009,0.011,0.016],trim=[0.022,0.026,0.03],glass=[0.004,0.016,0.029]
const lamps=[0.71,0.795,0.854],red=[0.62,0.018,0.006],brass=[0.42,0.23,0.12]
const front=1.36, rear=-1.37, axleY=0.343, halfTrack=0.874
// Merge small stamped pieces. Per-vertex trim and glass response keeps a
// complete coupe at one body draw and four independently steering wheels.
class Parts {
  vertices=[]; normals=[]; colors=[]; lacquer=[]
  join(shape,color,coat=0.2,at=[0,0,0],angles=[0,0,0]){
    const m=new T.Matrix4().makeRotationFromEuler(new T.Euler(...angles))
    m.setPosition(...at)
    const g=shape.index ? shape.toNonIndexed():shape
    g.applyMatrix4(m)
    const v=g.attributes.position,n=g.attributes.normal
    for(let j=0;j<v.count;j++){
      this.vertices.push(v.getX(j),v.getY(j),v.getZ(j))
      this.normals.push(n.getX(j),n.getY(j),n.getZ(j))
      this.colors.push(...color); this.lacquer.push(coat)
    }
  }
  box(at,size,color,coat,angles){
    this.join(new T.BoxGeometry(...size),color,coat,at,angles)
  }
  rod(a,b,width,color,gloss=0.29,depth=width){
    const start=new T.Vector3(...a),end=new T.Vector3(...b)
    const dir=end.clone().sub(start)
    const mid=start.addScaledVector(dir,0.5)
    const rotation=new T.Quaternion().setFromUnitVectors(new T.Vector3(1,0,0),dir.clone().normalize())
    const geometry=new T.BoxGeometry(dir.length()+width*0.24,width,depth)
    geometry.applyQuaternion(rotation)
    this.join(geometry,color,gloss,mid.toArray())
  }
  skin(rows,color,coat,smooth=true){
    const g=new T.BufferGeometry(),ids=[],stride=rows[0].length
    g.setAttribute('position',new T.Float32BufferAttribute(rows.flat(2),3))
    for(let r=1;r<rows.length;r++)for(let s=1;s<stride;s++){
      const a=(r-1)*stride+s-1,b=a+stride
      ids.push(a,a+1,b,b,a+1,b+1)
    }
    g.setIndex(ids)
    const mesh=smooth?g:g.toNonIndexed()
    mesh.computeVertexNormals()
    this.join(mesh,color,coat)
  }
  finish(){
    const g=new T.BufferGeometry()
    for(const [name,list,n] of [['position',this.vertices,3],['normal',this.normals,3],
      ['tone',this.colors,3],['finish',this.lacquer,1]])g.setAttribute(name,new T.Float32BufferAttribute(list,n))
    return g
  }
}

function coupe(paint,style){
  const b=new Parts()
  const dims=[
    [-2.24,0.81,0.76],[-2.19,0.90,0.845],[-2.03,0.98,0.873],
    [-1.83,1.009,0.9],[-1.5,1.025,0.917],[-1.21,1.02,0.903],[-0.95,0.989,0.87],
    [-0.51,0.955,0.853],[0.0,0.944,0.84],[0.52,0.965,0.824],
    [0.99,0.995,0.824],[1.32,1.014,0.842],[1.64,1.006,0.818],
    [1.86,0.97,0.771],[2.09,0.919,0.708],[2.22,0.819,0.635],[2.265,0.713,0.59]]
  function shape(x){
    let i=0
    while (i+2<dims.length && x>dims[i+1][0])i++
    const a=dims[i],q=dims[i+1],t=(x-a[0])/(q[0]-a[0])
    const wide=a[1]+(q[1]-a[1])*t,high=a[2]+(q[2]-a[2])*t
    const d=Math.min(Math.abs(x-front),Math.abs(x-rear))
    const arch=d<0.395 ? axleY+Math.sqrt(0.395**2-d*d):0.137
    return {wide,high,arch}
  }
  const xs=dims.map(d=>d[0])
  for(const c of [front,rear]){
    xs.push(c-0.397,c+0.397)
    for(let j=0;j<=22;j++)xs.push(c+0.39495*C(PI*j/22))
  }
  xs.sort((a,b)=>a-b)
  const half=(x,d)=>{
    const {wide:w,high:h,arch:a}=shape(x),h0=Math.max(a+0.039,h-0.1)
    return [[x,a,d*(w-0.012)],[x,a+(h0-a)*0.26,d*w],[x,h0,d*w],
      [x,h0+(h-h0)*0.52,d*w*0.984],[x,h-0.005,d*w*0.84],[x,h-0.022,d*w*0.74],
      [x,h-0.028,d*w*0.61],[x,h-0.024,d*w*0.56],[x,h-0.013,d*w*0.38]]
  }
  b.skin(xs.map(x=>[...half(x,-1),[x,shape(x).high-0.008,0],...half(x,1).reverse()]),paint,0.88)
  if(style===0){
    // Separate dark bonnet insert with a rolled edge and a cooling slot.
    const cuts=xs.filter(x=>x>=1.015 && x<2.11)
    b.skin(cuts.map(x=>[-1,-0.84,-0.72,0,0.72,0.84,1].map(k=>{
      const dim=shape(x)
      return [x,dim.high+0.008-0.021*k*k,dim.wide*0.72*k]
    })),[0.021,0.024,0.035],0.95)
    for(let i=0;i<4;i++)b.box([1.37+i*0.069,0.894-0.01*i,0],[0.037,0.014,0.67],trim,0.18,[0,0,-0.31])
  }
  b.box([0,0.315,0],[4.26,0.36,1.48],rubber)
  b.box([0,0.48,0],[1.86,0.52,1.77],trim)
  for(const x of [rear,front]){
    for(const d of [-1,1]){
      const points=Array.from({length:25},(_,j)=>{
        const a=j*PI/24,v=x+0.397*C(a)
        return [v,axleY+0.397*S(a),d*(shape(v).wide-0.007)]
      })
      b.skin(points.map(([t,y,z],j)=>[[t,y,z],[t,y,z*0.76]]),rubber,0.03)
      for(let j=1;j<points.length;j++) b.rod(points[j-1],points[j],0.024,paint,0.68)
    }
  }
  // Roof rails and continuous curved glazing. The windscreen has enough
  // facets to carry continuous highlights as the drivers change heading.
  const cabin=[[-1.85,0.88,0.76],[-1.43,1.04,0.728],[-0.92,1.27,0.688],[-0.69,1.337,0.654],
    [-0.42,1.361,0.64],[0.04,1.366,0.637],[0.23,1.332,0.64],[0.41,1.257,0.665],
    [0.69,1.085,0.71],[0.98,0.89,0.785],[1.112,0.78,0.817]]
  const panes=cabin.map(([x,y,z])=>[-1,-0.89,-0.6,0,0.6,0.89,1].map(f=>[x,y+0.052*(1-f*f),z*f]))
  b.skin(panes.slice(0,4),glass,0.66);b.skin(panes.slice(3,7),paint,0.98)
  b.skin(panes.slice(6),glass,0.75)
  for(const d of [-1,1]){
    const struts=cabin.map(([x,y,z])=>[x,y,z*d])
    const sill=cabin.map(([x,y,z])=>[x,shape(x).high-0.033,(0.845-0.023*x)*d])
    b.skin(struts.map((v,j)=>[v,sill[j]]),glass,0.61)
    for(let j=1;j<cabin.length;j++){
      b.rod(struts[j-1],struts[j],j<4 ? 0.074:0.047,paint,0.85)
      b.rod(sill[j-1],sill[j],0.025,trim,0.38)
    }
    b.rod([-0.62,1.32,d*0.66],[-0.74,0.88,d*0.856],0.064,trim,0.23)
    b.rod([-1.48,1.033,d*0.76],[-1.02,0.86,d*0.9],0.115,paint,0.85)
    b.rod([0.66,0.906,d*0.76],[0.58,0.936,d*1.037],0.045,rubber)
    b.box([0.58,0.977,d*1.06],[0.158,0.105,0.204],paint,0.68,[0,-d*0.15,-0.04])
    b.box([0.5,0.984,d*1.06],[0.018,0.082,0.183],glass,0.8)
    b.box([-0.015,0.158,d*0.96],[1.941,0.084,0.075],trim,0.45)
    b.box([-0.012,0.107,d*0.993],[1.975,0.032,0.112],rubber)
    const side=(x,y,extra=0.004)=>[x,y,d*(shape(x).wide+extra)]
    b.rod(side(-0.66,0.76),side(-0.78,0.29),0.012,trim)
    b.rod(side(0.81,0.755),side(0.71,0.205),0.012,trim)
    b.rod(side(-0.78,0.29),side(0.71,0.205),0.010,trim)
    b.rod(side(-0.57,0.704),side(-0.39,0.707),0.031,trim)
    b.rod(side(0.6,0.615),side(0.823,0.608),0.048,rubber)
    b.rod(side(0.644,0.53),side(0.813,0.522),0.037,rubber)
    b.rod(side(-1.87,0.687),side(-2.124,0.683),0.049,red,-1)
  }
  // Black intake, bumper ducts, projector lights, splitter.
  b.box([2.222,0.387,0],[0.093,0.416,1.60],paint,0.74)
  b.box([2.272,0.365,0],[0.056,0.244,0.957],rubber)
  b.box([2.259,0.122,0],[0.152,0.045,1.656],rubber)
  for(let y=0.273;y<0.46;y+=0.024)b.box([2.302,y,0],[0.014,0.012,0.879],white,0.57)
  b.box([2.314,0.418,0.49],[0.012,0.171,0.318],[0.72,0.74,0.71])
  for(let j=0;j<4;j++)b.box([2.324,0.393,0.392+0.068*j],[0.013,0.074,0.023],trim)
  b.box([2.252,0.083,0],[0.197,0.048,1.815],paint,0.7)
  for(const d of [-1,1]){
    b.box([2.25,0.37,d*0.67],[0.078,0.191,0.247],rubber,0.05,[0,d*0.19,0])
    b.box([2.218,0.588,d*0.656],[0.13,0.146,0.471],glass,0.28,[0,d*0.31,-0.1])
    b.rod([2.314,0.607,d*0.423],[2.206,0.672,d*0.88],0.026,lamps,-1)
    b.rod([2.272,0.601,d*0.663],[2.24,0.505,d*0.795],0.022,lamps,-1)
    b.rod([2.318,0.56,d*0.495],[2.286,0.566,d*0.602],0.05,lamps,-1)
    b.box([2.09,0.149,d*0.877],[0.329,0.086,0.189],trim,0.45)
    b.rod([1.97,0.765,d*0.29],[1.08,0.868,d*0.445],0.014,trim,0.64)
  }
  // Deck lid, airfoil and segmented rear lamp signatures.
  b.box([-2.187,0.452,0],[0.129,0.564,1.662],paint,0.69)
  b.box([-2.258,0.612,0],[0.039,0.207,1.642],glass,0.65)
  b.box([-2.233,0.181,0],[0.162,0.135,1.67],rubber)
  if(style!==2)b.box([-2.035,1.088,0],[0.235,0.04,1.94],trim,0.86,[0,0,-0.122])
  b.box([-2.283,0.65,0],[0.02,0.018,1.576],[1.35,0.009,0.005],-1)
  b.box([-2.266,0.392,0],[0.014,0.146,0.423],trim,0.36)
  for(const d of [-1,1]){
    if(style!==2)b.box([-2.044,1.069,d*0.955],[0.303,0.121,0.029],trim)
    if(style!==2)b.rod([-1.96,0.838,d*0.57],[-2.024,1.088,d*0.57],0.042,trim)
    for(let j=0;j<5;j++)b.box([-2.29,0.596,d*(0.383+j*0.09)],[0.028,0.075,0.057],red,-1,[d*0.38,0,0])
    b.join(new T.TorusGeometry(0.063,0.012,7,20),white,0.85,[-2.353,0.218,d*0.627],[0,PI/2,0])
    for(let j=0;j<3;j++)b.box([-2.292,0.135,d*(0.15+0.15*j)],[0.15,0.115,0.03],trim)
  }
  return b.finish()
}

function wheel(){
  const b=new Parts()
  b.join(new T.CylinderGeometry(0.343,0.343,0.254,40,1),rubber,0.06,undefined,[PI/2,0,0])
  b.join(new T.TorusGeometry(0.302,0.042,9,42),rubber,0.07,[0,0,0.096])
  b.join(new T.TorusGeometry(0.248,0.022,8,36),white,0.81,[0,0,0.139])
  b.join(new T.CylinderGeometry(0.223,0.223,0.01,28),[0.032,0.038,0.044],0.43,[0,0,0.13],[PI/2,0,0])
  b.join(new T.CylinderGeometry(0.058,0.058,0.069,14),brass,0.6,[0,0,0.164],[PI/2,0,0])
  for(let j=0;j<6;j++){
    let a=j*tau/6
    b.rod([0.04*C(a),0.04*S(a),0.161],[0.235*C(a+0.18),0.235*S(a+0.18),0.154],0.047,trim,0.79)
  }
  return b.finish()
}


// World coordinates and the scalar road shader use the same analytic S bend.
// Taper slip as the driver crosses the crown into the opposite corner.
const ridge=x=>10.5*C(x*0.070)
const slope=x=>-0.735*S(x*0.070)
const R=x=>Math.sqrt(1+slope(x)**2)
function randomStream(seed){
  return ()=>((seed=Math.imul(seed,1664525)+1013904223>>>0)/4294967296)
}
function air(light) {
  const d=length(positionWorld.sub(cameraPosition))
  const haze=smoothstep(3,76,d).mul(0.43)
  return mix(light,vec3(0.501,0.601,0.656),haze)
}
function opening(p){
  const q=p.xz.add(p.y.mul(vec2(0.63,-0.28)))
  const patch=field(q.mul(0.157)).g.mul(0.5).add(field(q.mul(0.53)).a.mul(0.24))
    .add(field(q.mul(1.99)).r.mul(0.15)).add(field(q.mul(7.8)).b.mul(0.11))
  const side=q.y.sub(cos(q.x.mul(0.07)).mul(10.5))
  return smoothstep(0.41,0.62,patch.sub(side.mul(0.033)))
}
function road(scene,cars){
  const p=positionWorld.xz,wave=p.x.mul(0.07),s=sin(wave).mul(-0.735)
  const across=p.y.sub(cos(wave).mul(10.5)).div(s.mul(s).add(1).sqrt())
  const fine=field(p.mul(44.76)),stones=field(p.mul(21.18)),patch=field(p.mul(0.85))
  const grain=fine.g.sub(0.5).mul(0.68).add(stones.b.sub(0.5).mul(0.33))
  const sun=opening(positionWorld)
  const loam=textureMix(field(p.mul(4.9)).r,stones.r)
  const verge=abs(across).add(loam.sub(0.5).mul(0.17))
  const grass=smoothstep(3.77,4.11,verge.add(patch.r.mul(0.41)))
  const green=mix(vec3(0.019,0.04,0.009),vec3(0.175,0.25,0.042),loam)
  const dirt=mix(vec3(0.122,0.089,0.051),green,grass).mul(grain.add(0.95))
    .mul(sun.mul(1.91).add(0.23)).mul(smoothstep(0,1,patch.g).mul(0.56).add(0.67))
  const rubble=field(p.mul(2.26)).r.mul(0.34).add(fine.b.mul(0.36)).add(stones.g.mul(0.3))
  const exit=cos(wave.add(0.36))
  const rubberLine=across.sub(exit.mul(0.61)).add(fine.r.mul(0.022))
  const tread=field(vec2(p.x.mul(0.139),rubberLine.mul(6.3)))
  const marks=bell(abs(rubberLine).sub(0.94),1.45).mul(tread.g.mul(0.79).add(0.43))
    .add(bell(abs(rubberLine.add(sin(wave.mul(1.67)).mul(0.68))).sub(0.89),5.4).mul(0.56))
  const sheen=dot(normalize(cameraPosition.sub(positionWorld)),normalize(vec3(0.87,0.13,-0.37))).max(0)
  const stone=vec3(0.169,0.166,0.159).mul(mix(vec3(0.63,0.717,0.83),vec3(1.66,1.55,1.39),sun))
    .mul(rubble.mul(0.85).add(0.58)).mul(grain.mul(0.73).add(1.03))
    .mul(float(1).sub(marks.mul(0.32))).mul(patch.b.mul(0.17).add(0.91))
    .add(vec3(0.08,0.089,0.097).mul(pow(sheen,4)).mul(grain.add(0.82)))
  let light=mix(stone,dirt,smoothstep(3.34,3.53,verge))
  for(const car of cars){
    const q=car.pose,d=p.sub(q.xy)
    const f=d.x.mul(q.z).sub(d.y.mul(q.w)),z=abs(d.x.mul(q.w).add(d.y.mul(q.z)))
    const body=bell(max(0,abs(f).sub(1.82)),2.34).mul(bell(max(0,z.sub(0.75)),4.28))
    const tire=bell(abs(f).sub(1.36),4.41).mul(bell(z.sub(0.88),5.97))
    const shadow=bell(f,0.4).mul(bell(z,0.87)).mul(0.43).add(body.mul(0.86)).add(tire).min(1)
    light=light.mul(float(1).sub(shadow.mul(0.982)))
  }
  const mesh=install(scene,new T.PlaneGeometry(218,142),surface(air(light)))
  mesh.rotation.x=-PI/2
  function textureMix(a,b){return a.mul(0.65).add(b.mul(0.35))}
}

// Build branch clusters once and distribute them in depth around tapered
// trunks. The coverage texture has its own stem, leaf veins and translucent
// edges. No screen-space scenery follows the lens.
function leaves(rand){
  const canvas=document.createElement('canvas')
  canvas.width=canvas.height=512
  const g=canvas.getContext('2d')
  g.lineCap='round'
  function twig(x,y,angle,size,depth,tone){
    const x1=x+C(angle)*size,y1=y+S(angle)*size
    g.strokeStyle='rgb(31,35,16)';g.lineWidth=0.6+size*0.034
    g.beginPath();g.moveTo(x,y);g.lineTo(x1,y1);g.stroke()
    if(depth>0){
      for(let k=-1;k<=1;k++)twig(x1,y1,angle+k*(0.47+rand()*0.53)+rand()*0.49-0.24,
        size*(0.52+0.31*rand()),depth-1,tone*0.8+rand()*0.2)
    }
    if(depth>2)return
    for(let n=0;n<8;n++){
      const a=rand()*tau,r=rand()*29,dx=x1+r*C(a),dy=y1+r*S(a)
      const shade=Math.floor((42+tone*136+51*rand())*(1.14-dy/1024))
      g.fillStyle='rgb('+shade+','+Math.floor(shade*(0.79+0.19*rand()))+',0)'
      g.beginPath();g.ellipse(dx,dy,2.7+5.7*rand(),1.37+1.76*rand(),a+rand()*2,0,tau);g.fill()
    }
  }
  for(let k=0;k<26;k++){
    const x=131+rand()*241,y=122+rand()*267
    twig(x,y,rand()*tau,24+rand()*31,3,rand())
  }
  const tile=new T.CanvasTexture(canvas)
  tile.anisotropy=2
  return tile
}

function woods(scene){
  const rand=randomStream(346572)
  const trunks=new Parts(),canopy=[],grass=[]
  const bark=[0.064,0.048,0.035]
  const add=(x,y,z,size)=>canopy.push([x,y,z,size*(1.12+rand()*0.48),size*(0.69+rand()*0.55),rand()*PI,rand()*0.78-0.39])
  const branch=(a,b,w)=>trunks.rod(a,b,w,bark,0.12,w*(0.71+rand()*0.41))
  for(const side of [-1,1]) {
    for(let row=0;row<4;row++){
      for(let j=-68;j<69;j+=1.4+rand()*2.35){
        const d=6.05+row*4.66+rand()*3.5
        const z=ridge(j)+side*d*R(j)
        if(j>0&&j<29&&row===0)continue
        if(j< -6&&j> -26&&side>0&&row===0)continue
        const h=6.5+rand()*9.8
        let x=j,z1=z,bottom=[x,-0.34,z1],w=0.093+0.188*rand()
        for(let n=1;n<=3;n++) {
          x+=0.72*rand()-0.36;z1+=0.71*rand()-0.35
          const tip=[x,n*h/3,z1]
          branch(bottom,tip,w*(1.16-n*0.18))
          for(let k=0;k<(row<2?3:2);k++){
            const a=k*tau/3+n+rand()*2,r=0.9+rand()*2.8
            const end=[x+r*C(a),tip[1]+rand()*2+0.34,z1+r*S(a)]
            branch(tip,end,0.033+rand()*0.088)
            add(...end,2.52+rand()*4.3)
            if(row===0){
              const b=[end[0]+rand()*1.3-0.65,end[1]+1.12,end[2]+1.67*rand()-0.81]
              branch(end,b,0.033)
              add(...b,1.67+rand()*2.26)
            }
          }
          bottom=tip
        }
      }
    }
    for(let j=-70;j<70;j+=0.19+rand()*0.71){
      const gap=j>=-16&&j<=31
      const r=4.89+rand()*3.61+(gap?4.8:0)
      const d=ridge(j)+side*r*R(j)
      const h=rand()**2*2.36
      add(j,h*0.43+0.17,d,1.1+h*1.36)
      if(rand()<0.26){
        branch([j,0,d],[j+0.34,1.86,d],0.036)
        add(j+0.35,2.1,d,1.82)
      }
    }
    for(let j=-59;j<60;j+=0.058+rand()*0.082){
      const r=3.74+rand()*1.05
      const z=ridge(j)+side*r*R(j)
      const height=0.017+0.17*rand()
      grass.push([j,height*0.28,z,height*(1.59+rand()),height*1.62,rand()*PI,0.49*rand()])
    }
  }
  const barkTexture=field(vec2(positionWorld.x.add(positionWorld.z).mul(33),positionWorld.y.mul(4.7)))
  const trunkLight=attribute('tone','vec3').mul(barkTexture.r.add(0.37)).mul(opening(positionWorld).mul(1.62).add(0.54))
  install(scene,trunks.finish(),surface(air(trunkLight)))
  const mask=texture(leaves(rand),uv())
  const leaflet=mask.r.mul(0.69).add(mask.g.mul(0.19)).mul(field(uv().mul(106)).g.mul(0.64).add(0.69))
  const position=positionWorld
  const sun=opening(position)
  const high=smoothstep(0.5,8,position.y)
  const green=mix(vec3(0.005,0.022,0.012),vec3(0.175,0.333,0.053),leaflet)
  const shade=green.mul(vec3(0.25,0.24,0.39)).add(vec3(0.007,0.014,0.021))
  const exposed=green.mul(vec3(2.09,1.72,1.47)).add(vec3(0.129,0.124,0.029).mul(leaflet))
  const material=surface(air(mix(shade,exposed,sun.mul(0.78).add(high.mul(0.21))))
    .mul(leaflet.mul(1.29).add(0.217)),{side:T.DoubleSide,alphaTest:0.32})
  material.opacityNode=mask.a
  function grove(rows){
    const plant=install(scene,new T.PlaneGeometry(1,1),material,rows.length)
    const tmp=new T.Object3D()
    rows.forEach(([x,y,z,w,h,spin,tilt],i)=>{
      tmp.position.set(x,y,z)
      tmp.scale.set(w,h,1)
      tmp.rotation.set(tilt,spin,0,'YXZ')
      tmp.updateMatrix()
      plant.setMatrixAt(i,tmp.matrix)
    })
    plant.instanceMatrix.needsUpdate=true
  }
  grove(canopy);grove(grass)
  scene.background=new T.Color(1.13,1.19,1.31)
}


// A soft overcast sky is interrupted by real-world angular patches of
// foliage in the glass. The rocker panels receive warm reflected ground light.
function lacquer(){
  const paint=attribute('tone','vec3'),coat=attribute('finish','float')
  const eye=normalize(cameraPosition.sub(positionWorld)),raw=normalize(normalWorld)
  const n=dot(eye,raw).lessThan(0).select(raw.negate(),raw)
  const reflection=reflect(eye.negate(),n)
  const edge=pow(clamp(dot(eye,n),0,1).oneMinus(),4)
  const sky=smoothstep(-0.005,0.54,reflection.y)
  const q=reflection.mul(17).add(positionWorld)
  const coords=vec2(q.x.add(q.z),q.y)
  const foliage=field(coords.mul(0.41)).b.mul(0.5).add(field(coords.mul(1.5)).a.mul(0.32))
    .add(field(coords.mul(5.6)).r.mul(0.18))
  const open=smoothstep(0.54,0.64,foliage.add(reflection.y.mul(0.15)))
  const leaves=mix(vec3(0.034,0.066,0.042),vec3(1.22,1.34,1.47),open)
  const horizon=mix(vec3(0.125,0.099,0.085),vec3(0.018,0.035,0.016),smoothstep(-0.45,0.04,reflection.y))
  const environment=mix(horizon,leaves,sky)
  const glass=paint.g.lessThan(0.017).and(paint.b.greaterThan(0.022))
  const spec=environment.mul(edge.mul(0.54).add(glass.select(0.167,0.073))).mul(coat)
  const key=normalize(vec3(0.39,0.79,-0.43))
  const highlight=pow(max(0,dot(reflection,key)),116).mul(1.62)
  const light=dot(n,key).mul(0.32).add(0.7).mul(opening(positionWorld).mul(0.55).add(0.71))
  const shade=smoothstep(0.03,0.66,positionWorld.y).mul(0.75).add(0.34)
  const clear=paint.mul(light).add(spec).add(highlight.mul(coat)).mul(shade)
  const body=coat.lessThan(0).select(paint.mul(0.57).add(environment.mul(0.085)),clear)
  return surface(air(body),{side:T.DoubleSide})
}

function vehicle(scene,finish,tires,paint,trail,index){
  const car=new T.Group()
  scene.add(car)
  const vehicle=install(car,coupe(paint,index),finish),wheels=[]
  for(const x of [front,rear])for(const z of [-1,1]){
    const m=install(car,tires,finish)
    m.position.set(x,axleY,halfTrack*z)
    m.scale.z=z
    m.rotation.order='YXZ'
    wheels.push(m)
  }
  return {car,vehicle,wheels,trail,pose:uniform(new T.Vector4())}
}
function positionAt(distance,trail){
  const x=distance-trail,theta=x*0.07
  const offset=0.73*C(theta+0.41)+0.2*S(theta*2+trail)
  const z=ridge(x)+offset
  const d=slope(x)-0.0511*S(theta+0.41)+0.028*C(theta*2+trail)
  const slip=0.784*Math.tanh(1.53*C(theta+0.36))*R(x)**-1.45
  const yaw=-Math.atan(d)+slip
  return {x,z,yaw,c:C(yaw),s:S(yaw),slip}
}

const Z=new T.Vector3(0,0,1)
function tireSmoke(scene){
  const per=27,quad=new T.PlaneGeometry(1,1)
  const opacity=new T.InstancedBufferAttribute(new Float32Array(per*6),1)
  quad.setAttribute('density',opacity)
  const d=uv().sub(0.5)
  const flat=positionWorld.xz.add(positionWorld.y.mul(0.72)).add(drive.seconds.mul(0.24))
  const haze=field(flat.mul(0.86)),dust=field(flat.mul(2.14)),fine=field(flat.mul(6.6))
  const turbulence=haze.r.mul(0.49).add(dust.g.mul(0.31)).add(fine.a.mul(0.20))
  const fade=smoothstep(0.02,0.46,float(0.5).sub(length(d)).add(turbulence.sub(0.5).mul(0.52)))
  const light=mix(vec3(0.345,0.414,0.536),vec3(0.91,0.953,0.986),opening(positionWorld))
  const material=surface(light.mul(turbulence.mul(0.65).add(0.61)),{transparent:true,depthWrite:false})
  material.opacityNode=attribute('density','float').mul(fade).mul(smoothstep(-0.067,0.15,positionWorld.y))
  const smoke=install(scene,quad,material,per*6),tmp=new T.Object3D(),yaw=new T.Quaternion()
  smoke.renderOrder=3
  return (distance,cars,camera,f)=>{
    let k=0
    for(const a of cars)for(const side of [-1,1])for(let j=0;j<per;j++){
      const id=j+(side+1)*0.34+0.053*a.trail
      const life=(distance/29+id/per+12)%1
      const p=positionAt(distance-life*29,a.trail)
      const offset=halfTrack*side
      const drift=life*(1.77+life*1.65)
      tmp.position.set(p.x+rear*p.c+offset*p.s+drift*(S(id*40)+0.08),
        0.139+life*(2.51+1.17*C(id*18)),p.z-rear*p.s+offset*p.c+drift*(C(id*46)+0.49))
      tmp.quaternion.copy(camera.quaternion)
      yaw.setFromAxisAngle(Z,id*4.4+life*2.9)
      tmp.quaternion.multiply(yaw)
      const size=0.74+Math.sqrt(life)*2.2+life*3.63+0.32*S(id*44)
      tmp.scale.set(size*1.44,size,1)
      tmp.updateMatrix()
      smoke.setMatrixAt(k,tmp.matrix)
      const torque=Math.min(1,Math.abs(p.slip)*1.92)
      opacity.setX(k,((camera.fov>39?0.105:0.188)+f.low*0.039)*(1-life)**1.28*Math.min(1,life*22)*torque)
      k++
    }
    smoke.instanceMatrix.needsUpdate=true
    opacity.needsUpdate=true
  }
}

export function sideways(){
  const scene=new T.Scene()
  const coating=lacquer(),tires=wheel()
  const cars=[vehicle(scene,coating,tires,[0.72,0.691,0.629],0,0),
    vehicle(scene,coating,tires,[0.033,0.044,0.076],10.3,1),
    vehicle(scene,coating,tires,[0.656,0.015,0.035],19.6,2)]
  road(scene,cars)
  woods(scene)
  const smoke=tireSmoke(scene)
  function update(camera,f){
    const {beat,hit}=f,pass=Math.floor(beat/8)
    const shot=(pass+Math.floor((f.take||0)*6))%6
    const progress=(beat%8)/8
    const x=progress*44-13+(shot===1?12:0)
    for(const v of cars){
      const p=v.at=positionAt(x,v.trail)
      v.car.position.set(p.x,0,p.z)
      v.car.rotation.y=p.yaw
      v.vehicle.rotation.x=p.slip*0.046
      v.vehicle.position.y=0.008*S(p.x*1.32)-0.008
      v.pose.value.set(p.x,p.z,p.c,p.s)
      v.wheels.forEach((wheel,j)=>{
        wheel.rotation.y=j<2?-p.slip*0.87:0
        wheel.rotation.z=-p.x*(j<2?3.23:4.33)
      })
    }
    let tx=4,tz=ridge(tx),ty=0.83,lens=22
    const target=cars[shot===3?1:0].at
    switch(shot){
      case 0:
        // A tripod looking down the inside of the bend. Let the field
        // enter, fan out at the apex, then leave the lens through the trees.
        camera.position.set(18.4,1.63,10.47)
        tx=3.1+5.6*progress;tz=9.22-1.39*progress;ty=0.78;lens=26.6
        break
      case 1:
        camera.position.set(-3.7,2.12,15.33)
        tx=9.21+2.1*progress;tz=ridge(tx);ty=0.79;lens=32
        break
      case 2:
        camera.position.set(19.7,1.14,-3.73)
        tx=Math.min(15.4,target.x*0.73);tz=ridge(tx);lens=26+18*progress
        break
      case 3:
        camera.position.set(x-17.15,1.29,ridge(x-17.15)-0.4)
        tx=target.x+1.9;tz=ridge(tx);ty=0.73;lens=43
        break
      case 4:
        camera.position.set(4.5,1.27,5.62)
        tx=-3.1+progress*6;tz=9.82;ty=0.52;lens=52
        break
      default:
        camera.position.set(x+8.88,1.01,ridge(x+8.88)-0.87)
        tx=target.x-1.8;tz=target.z;ty=0.69;lens=37
        break
    }
    camera.lookAt(tx,ty,tz)
    camera.rotateZ(f.spin*0.048+0.002*S(beat*0.91))
    camera.fov=lens*(1-0.009*hit-0.041*f.focus)
    smoke(x,cars,camera,f)
  }
  return {scene,update}
}
