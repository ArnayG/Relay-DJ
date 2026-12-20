import Foundation
import Metal
import simd

private typealias RidePoint = SIMD3<Float>
private typealias RideVector = SIMD4<Float>

// One closed cubic B-spline in metres. The same moving frame builds the
// rails, footings and front seat. A C² path keeps the crest and the changes
// of banking smooth even at the two stacked crossings.
private struct CoasterFrame {
    let point, tangent, right, up:RidePoint
    let distance, time, bank, speed:Float
}

private struct CoasterPath {
    private static let handles:[RidePoint] = [
        .init(-2,33,-73), .init(0,46,-46), .init(0,49,-27),
        .init(0,47,-16), .init(0,8,6), .init(7,4,36),
        .init(33,9,63), .init(68,21,60), .init(82,17,23),
        .init(61,8,-7), .init(38,6,-36), .init(53,22,-75),
        .init(95,25,-69), .init(116,9,-27), .init(98,6,22),
        .init(52,9,36), .init(16,24,23), .init(-18,29,44),
        .init(-55,10,72), .init(-92,6,46), .init(-85,15,6),
        .init(-64,19,-29), .init(-92,7,-60), .init(-69,10,-106),
        .init(-28,10,-127), .init(-4,18,-111)
    ]

    private static func point(_ index:Float)->RidePoint {
        let h=handles,n=h.count
        let i=Int(floor(index)),u=index-Float(i),r=1-u
        let a=h[(i-1+n)%n]*(r*r*r)
        let b=h[(i+n)%n]*(4-6*u*u+3*u*u*u)
        let c=h[(i+1+n)%n]*(4-6*r*r+3*r*r*r)
        let d=h[(i+2+n)%n]*(u*u*u)
        return (a+b+c+d)/6
    }

    let frames:[CoasterFrame]
    var length:Float {frames.last!.distance}
    var duration:Float {frames.last!.time}
    static let vertical=RidePoint(0,1,0)

    init() {
        let n=Self.handles.count*48
        var data=[CoasterFrame]()
        data.reserveCapacity(n+1)
        var s:Float=0,t:Float=0
        for i in 0...n {
            let q=Float(i)/48
            let p=Self.point(q)
            let lead=Self.point(q+0.09),trail=Self.point(q-0.09)
            let tangent=simd_normalize(lead-trail)
            let horizontal=simd_normalize(simd_cross(Self.vertical,tangent))
            let delta=simd_normalize(lead-p)-simd_normalize(p-trail)
            let curvature=2*simd_dot(delta,horizontal)/simd_distance(lead,trail)
            // Convert height to running speed, then bank into the turn
            // according to the ratio of lateral acceleration to gravity.
            let speed=sqrt(max(70,2*9.81*(51.6-p.y)))
            let bank=max(-1.17,min(1.17,atan(curvature*speed*speed/9.81)))
            let right=horizontal*cos(bank)-simd_cross(tangent,horizontal)*sin(bank)
            let up=simd_cross(tangent,right)
            if let last=data.last {
                let step=simd_distance(last.point,p)
                s+=step
                t+=step*2/(last.speed+speed)
            }
            data.append(CoasterFrame(point:p,tangent:tangent,right:right,up:up,
                                     distance:s,time:t,bank:bank,speed:speed))
        }
        // Ease into turns over multiple ties instead of instantly rolling
        // to the local curvature. The window wraps around the summit.
        var smooth=[CoasterFrame]()
        smooth.reserveCapacity(n+1)
        for j in 0...n {
            var a:Float=0,weight:Float=0
            for k in -36...36 {
                let f=data[(j+k+n)%n]
                let w=1+cos(Float(k)*Float.pi/36)
                a+=f.bank*w;weight+=w
            }
            let f=data[j],lean=a/weight
            let x=simd_normalize(simd_cross(Self.vertical,f.tangent))
            let right=x*cos(lean)-simd_cross(f.tangent,x)*sin(lean)
            smooth.append(CoasterFrame(point:f.point,tangent:f.tangent,right:right,
                up:simd_cross(f.tangent,right),distance:f.distance,time:f.time,bank:lean,speed:f.speed))
        }
        frames=smooth
    }

    func sample(_ key:Float,byTime:Bool=false)->CoasterFrame {
        let period=byTime ? duration:length
        let u=key-floor(key/period)*period
        var lo=0,hi=frames.count-1
        while lo+1<hi {
            let m=(lo+hi)/2
            if (byTime ? frames[m].time:frames[m].distance)<u {lo=m}else{hi=m}
        }
        let a=frames[lo],b=frames[hi]
        let k=byTime ? (u-a.time)/(b.time-a.time):(u-a.distance)/(b.distance-a.distance)
        let forward=simd_normalize(a.tangent+(b.tangent-a.tangent)*k)
        let right=simd_normalize(a.right+(b.right-a.right)*k)
        return CoasterFrame(point:a.point+(b.point-a.point)*k,tangent:forward,right:right,
            up:simd_cross(forward,right),distance:a.distance+(b.distance-a.distance)*k,
            time:a.time+(b.time-a.time)*k,bank:a.bank+(b.bank-a.bank)*k,speed:a.speed+(b.speed-a.speed)*k)
    }

    func camera(_ transport:SIMD8<Float>,aspect:Float,ride:SIMD4<Float>)->[RideVector] {
        // Stage.travel is already a smooth integral of the track's energy.
        // Never multiply the absolute ride position by an instantaneous hit.
        func pose(_ time:Float)->[RideVector] {
            let seat=sample(time,byTime:true)
            let lead=sample(seat.distance+4.46)
            let eye=seat.point+seat.up*1.43
            let aim=lead.point+lead.up*0.81
            let forward=simd_normalize(aim-eye)
            let horizon=simd_normalize(simd_cross(Self.vertical,forward))
            let approach=sample(seat.distance+12).bank,exit=sample(seat.distance-12).bank
            let roll=(seat.bank*0.238+(approach+exit)*0.139)*max(0,min(1.73,1+ride.z))
            let right=horizon*cos(roll)-simd_cross(forward,horizon)*sin(roll)
            let up=simd_cross(forward,right)
            let focal:Float=0.728-0.0028*seat.speed
            return [RideVector(eye,aspect),RideVector(right,focal),RideVector(up,seat.speed),
                    RideVector(forward,seat.distance)]
        }
        let time=transport[0]*0.59+2.14+ride.w*duration
        return pose(time)+[transport.lowHalf,transport.highHalf]+pose(time-0.011)+[ride]
    }
}

// Vertex data is immutable and uploaded once. The fourth components hold
// a material ID and a continuous track distance or a fixture address.
private enum CoasterPart:Int {
    case rail,paint,steel,bolt,strip,bulb,building,crown,pier,kiosk,rim,spoke,cab,lamp,cap,halo,guide
}

private struct CoasterMesh {
    typealias P=RidePoint
    var packed=[RideVector]()
    var indices=[UInt32]()
    private var random:UInt32=0x764328ef
    private mutating func roll()->Float {
        random=random &* 1664525 &+ 1013904223
        return Float(random>>8)/16777216
    }
    private var cursor:UInt32 {UInt32(packed.count/2)}
    private mutating func add(_ p:P,_ n:P,_ type:CoasterPart,_ phase:Float) {
        packed.append(RideVector(p,Float(type.rawValue)))
        packed.append(RideVector(n,phase))
    }
    private mutating func join(_ a:UInt32,_ b:UInt32,_ c:UInt32,_ d:UInt32) {
        indices.append(a);indices.append(b);indices.append(c)
        indices.append(b);indices.append(d);indices.append(c)
    }
    private mutating func face(_ m:P,_ a:P,_ b:P,_ n:P,_ type:CoasterPart,_ phase:Float) {
        let offset=cursor
        add(m-a-b,n,type,phase);add(m+a-b,n,type,phase)
        add(m-a+b,n,type,phase);add(m+a+b,n,type,phase)
        join(offset,offset+1,offset+2,offset+3)
    }
    private mutating func box(_ m:P,_ a:P,_ b:P,_ c:P,_ type:CoasterPart,_ phase:Float=0) {
        let x=simd_normalize(a),y=simd_normalize(b),z=simd_normalize(c)
        face(m-a,b,c,-x,type,phase);face(m+a,b,c,x,type,phase)
        face(m-b,a,c,-y,type,phase);face(m+b,a,c,y,type,phase)
        face(m-c,a,b,-z,type,phase);face(m+c,a,b,z,type,phase)
    }
    private mutating func block(_ m:P,_ radius:P,_ type:CoasterPart,_ phase:Float=0) {
        box(m,P(radius.x,0,0),P(0,radius.y,0),P(0,0,radius.z),type,phase)
    }
    private mutating func rod(_ a:P,_ b:P,_ radius:Float,_ type:CoasterPart,_ sides:Int=6,_ phase:Float=0) {
        let h=simd_normalize(b-a)
        let x=simd_normalize(simd_cross(h,abs(h.y)>0.9 ? P(0,0,1):P(0,1,0)))
        let y=simd_cross(h,x),base=cursor
        for j in 0..<sides {
            let angle=Float(j)*2*Float.pi/Float(sides)
            let n=x*cos(angle)+y*sin(angle)
            add(a+n*radius,n,type,phase);add(b+n*radius,n,type,phase)
            let n0=base+UInt32(j*2),n1=base+UInt32(((j+1)%sides)*2)
            join(n0,n0+1,n1,n1+1)
        }
    }
    private mutating func rail(_ path:CoasterPath,_ x:Float,_ y:Float,_ radius:Float,
                               _ sides:Int,_ type:CoasterPart) {
        // Reuse the exact previous ring to avoid cracks on tight curves.
        let count=Int(ceil(path.length/0.8))
        for i in 0...count {
            let d=path.length*Float(i)/Float(count)
            let f=path.sample(d)
            let location=f.point+f.right*x+f.up*y
            let k=cursor
            for j in 0..<sides {
                let a=2*Float.pi*Float(j)/Float(sides)
                let n=f.right*cos(a)+f.up*sin(a)
                add(location+n*radius,n,type,d)
                if i>0 {
                    let u=k+UInt32(j),v=k+UInt32((j+1)%sides),r=UInt32(sides)
                    join(u-r,v-r,u,v)
                }
            }
        }
    }



    private mutating func canopy(_ path:CoasterPath) {
        // A banked open-air gallery on the western curve, suspended from
        // the spine. Continuous side runs carry the chase through the ribs.
        func hoop(_ f:CoasterFrame,_ angle:Float,_ radius:Float)->P {
            f.point+f.up*(1.36+cos(angle)*radius)+f.right*(sin(angle)*radius)
        }
        let start:Float=653,span:Float=9.2
        for i in 0...11 {
            let d=start+Float(i)*span
            let frame=path.sample(d)
            let last=path.sample(d-span)
            for sign:Float in [-1,1] {
                let heel=hoop(frame,2.13*sign,3.19)
                rod(frame.point-frame.up*0.61,heel,0.116,.steel)
                for segment in 0..<10 {
                    let a=Float(segment)*0.213*sign,b=a+0.213*sign
                    rod(hoop(frame,a,3.19),hoop(frame,b,3.19),0.107,.steel,7)
                    if segment<7 {
                        rod(hoop(frame,a,3.091),hoop(frame,b,3.091),0.026,.halo,5,d)
                    }
                }
                if i==0 {continue}
                let old=hoop(last,2.13*sign,3.19)
                rod(old,heel,0.084,.steel)
                for k in 0..<5 {
                    let f=path.sample(d-span*Float(k)/5)
                    let g=path.sample(d-span*Float(k+1)/5)
                    for angle:Float in [0.82,1.52] {
                        rod(hoop(f,angle*sign,3.236),hoop(g,angle*sign,3.236),0.094,.bolt)
                        rod(hoop(f,angle*sign,3.137),hoop(g,angle*sign,3.137),0.035,.guide,5,d+angle*8)
                    }
                }
            }
        }
    }

    private mutating func lift(_ path:CoasterPath) {
        // The last incline and first summit are one span around the splice.
        // Run a chain trough down its center with a grated service walkway.
        let low:Float = -57
        let high:Float = 53
        let y=P(0,1,0)
        for i in 0..<55 {
            let d=low+Float(i)*2
            let f=path.sample(d+1)
            let p=f.point,u=f.up,r=f.right,t=f.tangent
            let step=p-r*1.65-u*0.34
            box(step,r*0.485,u*0.071,t*1.012,.steel)
            for k in 0..<5 {
                let c=step+t*(Float(k)*0.4-0.8)
                box(c+u*0.083,r*0.463,u*0.014,t*0.064,.bolt)
            }
            let post=p-r*2.08
            let end=path.sample(min(high,d+3))
            let next=end.point-end.right*2.08
            rod(post-u*0.42,post+y*0.88,0.041,.bolt)
            rod(post+y*0.87,next+y*0.87,0.047,.paint)
            rod(post+y*0.43,next+y*0.43,0.029,.bolt)
            if i==54 {rod(next-end.up*0.42,next+y*0.87,0.041,.bolt)}
            if i%4==0 {
                block(post+y*0.93,P(0.081,0.074,0.081),.bulb,d)
            }
            rod(p-u*0.66,post-u*0.4,0.113,.steel)
            box(p-u*0.025,r*0.182,u*0.151,t*1.002,.steel)
            for side:Float in [-1,1] {
                box(p+r*(0.156*side)+u*0.114,r*0.025,u*0.024,t*1.011,.bolt)
            }
            for j in 0..<6 {
                let c=p+t*(Float(j)/3-0.833)
                box(c+u*0.145,r*0.091,u*0.024,t*0.103,.bolt)
                box(c+u*0.171,r*0.046,u*0.013,t*0.061,.steel)
            }
        }
    }

    private mutating func track(_ path:CoasterPath) {
        let y=P(0,1,0)
        rail(path,0,-0.58,0.245,10,.paint)
        for sign:Float in [-1,1] {
            rail(path,sign*0.955,0,0.102,12,.rail)
            rail(path,sign*0.717,-0.152,0.02,5,.strip)
            rail(path,sign*0.718,-0.23,0.069,6,.paint)
        }
        let count=Int(path.length/1.94)
        for i in 0..<count {
            let d=path.length*Float(i)/Float(count)
            let f=path.sample(d)
            let p=f.point,r=f.right,u=f.up,t=f.tangent
            let head=p-u*0.19
            box(head,r*1.15,u*0.081,t*0.122,.paint,d)
            box(head-u*0.095,r*1.16,u*0.022,t*0.152,.steel)
            for side:Float in [-1,1] {
                let seat=head+r*(0.954*side)
                let shoe=p-u*0.566
                let pad=head+r*(side*0.53)+u*0.081
                box(pad,r*0.131,u*0.007,t*0.085,.bolt)
                rod(pad,pad+u*0.029,0.054,.cap,6)
                box(pad+u*0.029,r*0.035,u*0.006,t*0.034,.cap)
                box(seat,r*0.173,u*0.14,t*0.19,.bolt)
                rod(seat,shoe,0.102,.paint)
                if i%4==0 {
                    let post=seat+r*(0.26*side)
                    box(post,r*0.09,u*0.087,t*0.11,.steel)
                    box(post+u*0.095,r*0.069,u*0.019,t*0.071,.bulb,d)
                }
            }
            if i%5 != 0 {continue}
            // Keep the lower train's clearance envelope free at crossings.
            var clear=true
            for other in stride(from:0,to:path.frames.count,by:5) {
                let diff=path.frames[other].point-p
                if diff.y < -4, diff.x*diff.x+diff.z*diff.z<26 {clear=false;break}
            }
            if !clear {continue}
            let mount=p-u*0.72
            let direction=simd_normalize(simd_cross(y,t))
            let foot=P(mount.x,0.27,mount.z)
            let spread=min(4.7,mount.y*0.138)
            rod(mount-u*0.15,mount+u*0.23,0.336,.bolt,8)
            for side:Float in [-1,1] {
                let base=foot+direction*(side*spread)
                rod(base,mount,0.165,.steel,7)
                rod(base,base+y*0.71,0.246,.bolt)
                block(base,P(0.53,0.28,0.53),.pier)
                let stages=max(1,Int(mount.y/6.3))
                for b in 1..<stages {
                    let h=Float(b)/Float(stages),q=Float(b-1)/Float(stages)
                    let a=base+(mount-base)*h
                    let back=foot-direction*(side*spread)
                    rod(a,back+(mount-back)*q,0.061,.steel,4)
                    if side>0 {rod(a,back+(mount-back)*h,0.082,.steel,5)}
                }
            }
        }
    }

    private mutating func wheel() {
        let axle=P(41,31,106),offset=P(0,0,1.34)
        let r:Float=25
        for side:Float in [-1,1] {
            let upper=axle+offset*(side*1.72)
            for direction:Float in [-1,1] {
                let base=P(axle.x+10.4*direction,0.21,axle.z+5*side)
                rod(base,upper,0.57,.paint,9)
                block(base,P(1.6,0.32,1.7),.pier)
            }
        }
        rod(axle-offset*2.2,axle+offset*2.2,1.21,.steel,12)
        let seats=32
        for i in 0..<seats {
            let a=Float(i)*2*Float.pi/Float(seats)
            let b=Float(i+1)*2*Float.pi/Float(seats)
            let spoke=P(cos(a),sin(a),0),next=P(cos(b),sin(b),0)
            let p=axle+spoke*r
            for side:Float in [-1,1] {
                let root=axle+offset*side
                let top=root+spoke*r
                let inner=root+spoke*(r-1.61)
                rod(top,root+next*r,0.242,.rim,6,a)
                rod(inner,root+next*(r-1.61),0.093,.spoke,5,a)
                rod(inner,root+next*r,0.07,.spoke,4,a)
                rod(root,top,0.114,.spoke,4,a)
                if i%2==0 {rod(root+spoke*1.9,top,0.12,.rim,4,a+0.7)}
            }
            rod(p-offset,p+offset,0.106,.spoke,4,a)
            block(p-P(0,0.85,0),P(0.87,0.71,0.98),.cab,a)
            block(p-P(0,0.14,0),P(0.99,0.08,1.09),.cab,a)
        }
    }

    private mutating func grove(_ center:P,_ scale:Float) {
        // Crossed branch layers give the canopy gaps without thousands
        // of separate needles. Use the same crown mask in the shadow pass.
        let y=P(0,1,0)
        rod(center,center+y*scale*0.82,0.018*scale,.steel,4)
        let seed=roll()
        for i in 0..<3 {
            let a=(Float(i)/3+seed)*Float.pi
            let d=P(cos(a),0,sin(a))*(scale*0.42)
            let j=cursor
            add(center-d,P(-1,0,a),.crown,seed)
            add(center+d,P(1,0,a),.crown,seed)
            add(center-d+y*scale,P(-1,1,a),.crown,seed)
            add(center+d+y*scale,P(1,1,a),.crown,seed)
            join(j,j+1,j+2,j+3)
        }
    }

    private mutating func fairground(_ path:CoasterPath) {
        wheel()
        for i in 0..<3 {
            let axis=[P(-52,0,81),P(-45,0,88),P(99,0,-104)][i]
            let h:Float=i==1 ? 38:58
            let y=P(0,1,0)
            rod(axis,axis+y*h,0.76,.steel,9)
            rod(axis+y*h,axis+y*(h+0.7),0.79,.bulb,9)
            for side:Float in [-1,1] {
                let mark=axis+P(0.71*side,0,-0.28)
                rod(mark,mark+y*h,0.084,.lamp,4,Float(i))
            }
            for j in 0...2 {
                let band=axis+y*(h-Float(j)*1.67-2.6)
                rod(band,band+y*0.63,1.31,.strip,8,Float(j*8))
            }
        }
        for i in 0..<11 {
            let x=Float(i-5)*9.4
            let k=P(x,1.68,78.2+0.0041*x*x)
            block(k,P(4.06,1.68,3.16),.kiosk,Float(i))
            block(k+P(0,1.73,0),P(4.38,0.155,3.43),.lamp,Float(i))
            block(k+P(0,1.91,0),P(4.54,0.092,3.67),.steel)
        }
        for i in 0..<45 {
            let angle=Float(i)*2*Float.pi/45
            let p=P(132*sin(angle),0,137*cos(angle))
            rod(p,p+P(0,5.63,0),0.094,.steel,5)
            rod(p+P(0,5.64,0),p+P(0,6.17,0),0.22,.bulb,5,Float(i))
            rod(p,p+P(0,6.4,0),0.034,.bolt,4)
        }
        for _ in 0..<1340 {
            let x=(roll()-0.5)*306,z=(roll()-0.5)*315
            if x*x+z*z>151*151 || (abs(x)<59 && z>73) {continue}
            var limit:Float=144
            for i in stride(from:0,to:path.frames.count,by:6) {
                let center=path.frames[i].point
                let u=x-center.x,v=z-center.z
                limit=min(limit,u*u+v*v)
            }
            if limit>37 {
                let clearance:Float=x < -46 && abs(z)<63 ? 4.4:1.9
                let size=min(3.67+11.7*roll(),(sqrt(limit)-clearance)*2.13)
                if size>1.87 {grove(P(x,0,z),size)}
            }
        }
        // Towers sit beyond a ring of water. A few mechanical penthouses
        // and aerials separate silhouettes as the camera sweeps past.
        for i in 0..<238 {
            let angle=(Float(i)+roll()*0.6)*2*Float.pi/238
            let d=358+roll()*241
            let x=d*sin(angle),z=d*cos(angle)
            let h=14+roll()*roll()*118
            let width=5.61+roll()*6.27,depth=5.98+roll()*6.5
            let seed=roll()
            block(P(x,h*0.5,z),P(width,h*0.5,depth),.building,seed)
            if i%3==0 {
                block(P(x,h+1.4,z),P(width*0.66,1.4,depth*0.82),.building,seed)
                if h>43 {
                    rod(P(x,h+2,z),P(x,h+12,z),0.22,.steel,4)
                    block(P(x,h+12,z),P(0.43,0.41,0.43),.lamp,seed)
                }
            }
        }
    }

    init(path:CoasterPath) {
        packed.reserveCapacity(380_000)
        indices.reserveCapacity(670_000)
        track(path)
        lift(path)
        canopy(path)
        fairground(path)
    }
}

// All geometry and pipelines belong to FilmScreen's worker. Playback only
// moves the camera and uniforms, with no dynamic vertex or index uploads.
final class StageFilmCoaster {
    static let scene=42
    private let device:MTLDevice
    private let path=CoasterPath()
    private let points,indices:MTLBuffer
    private let count,samples:Int
    private let material,backdrop,shadow:MTLRenderPipelineState
    private let map:MTLTexture
    private let shutter:MTLComputePipelineState
    private var prepared=false
    private let depth:MTLDepthStencilState
    private var zbuffer,antialias,negative:MTLTexture?

    init?(_ device:MTLDevice) {
        let samples=device.supportsTextureSampleCount(4) ? 4:1
        self.samples=samples
        self.device=device
        do {
            let source=StageFilm.optics+"\n"+Self.source
            let library=try device.makeLibrary(source:source,options:nil)
            let d=MTLRenderPipelineDescriptor()
            d.colorAttachments[0].pixelFormat = .rgba16Float
            d.depthAttachmentPixelFormat = .depth32Float
            d.rasterSampleCount=samples
            func program(_ name:String)throws->MTLRenderPipelineState {
                d.vertexFunction=library.makeFunction(name:name+"Vertex")
                d.fragmentFunction=library.makeFunction(name:name+"Fragment")
                return try device.makeRenderPipelineState(descriptor:d)
            }
            guard let expose=library.makeFunction(name:"rideExposure") else{return nil}
            shutter=try device.makeComputePipelineState(function:expose)
            backdrop=try program("park")
            material=try program("coaster")
            d.colorAttachments[0].pixelFormat = .invalid
            d.rasterSampleCount=1
            shadow=try program("rideShadow")
            let sun=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:2048,height:768,mipmapped:false)
            sun.storageMode = .private
            sun.usage=[.renderTarget,.shaderRead]
            guard let map=device.makeTexture(descriptor:sun) else{return nil}
            self.map=map
        } catch {
            NSLog("Overbank projection failed. %@",String(describing:error))
            return nil
        }
        let check=MTLDepthStencilDescriptor()
        check.depthCompareFunction = .less
        check.isDepthWriteEnabled=true
        let mesh=CoasterMesh(path:path)
        func upload<A>(_ array:[A])->MTLBuffer? {
            array.withUnsafeBytes { p in
                guard let source=p.baseAddress else{return nil}
                return device.makeBuffer(bytes:source,length:p.count,options:.storageModeShared)
            }
        }
        guard let vertices=upload(mesh.packed),let ids=upload(mesh.indices),
              let test=device.makeDepthStencilState(descriptor:check) else{return nil}
        points=vertices
        indices=ids
        count=mesh.indices.count
        depth=test
    }

    private func attachment(_ size:MTLTexture,_ format:MTLPixelFormat)->MTLTexture? {
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:size.width,height:size.height,mipmapped:false)
        if samples>1 {d.textureType = .type2DMultisample;d.sampleCount=samples}
        d.storageMode = device.supportsFamily(.apple3) ? .memoryless:.private
        d.usage = .renderTarget
        return device.makeTexture(descriptor:d)
    }

    func encode(_ commands:MTLCommandBuffer,_ target:MTLTexture,_ noise:MTLTexture,_ parameters:SIMD8<Float>,_ ride:SIMD4<Float>)->Bool {
        // The sun, rails and park canopy are fixed. Reuse a single
        // shadow map at every preview size, including during wipes.
        if !prepared {
            let sun=MTLRenderPassDescriptor()
            sun.depthAttachment.texture=map
            sun.depthAttachment.loadAction = .clear
            sun.depthAttachment.storeAction = .store
            sun.depthAttachment.clearDepth=1
            guard let cast=commands.makeRenderCommandEncoder(descriptor:sun) else{return false}
            cast.setRenderPipelineState(shadow)
            cast.setDepthStencilState(depth)
            cast.setVertexBuffer(points,offset:0,index:1)
            cast.setFragmentTexture(noise,index:0)
            cast.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,indexBuffer:indices,indexBufferOffset:0)
            cast.endEncoding()
            prepared=true
        }
        if zbuffer?.width != target.width || zbuffer?.height != target.height {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:target.width,
                                                            height:target.height,mipmapped:false)
            d.usage=[.renderTarget,.shaderRead]
            d.storageMode = .private
            negative=device.makeTexture(descriptor:d)
            zbuffer=attachment(target,.depth32Float)
            if samples>1 {antialias=attachment(target,.rgba16Float)}
        }
        guard let zbuffer,let negative else{return false}
        let pass=MTLRenderPassDescriptor()
        pass.depthAttachment.texture=zbuffer
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth=1
        pass.depthAttachment.storeAction = .dontCare
        pass.colorAttachments[0].loadAction = .dontCare
        if samples>1 {
            guard let antialias else{return false}
            pass.colorAttachments[0].texture=antialias
            pass.colorAttachments[0].resolveTexture=negative
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture=negative
            pass.colorAttachments[0].storeAction = .store
        }
        guard let encoder=commands.makeRenderCommandEncoder(descriptor:pass) else{return false}
        let view=path.camera(parameters,aspect:Float(target.width)/Float(target.height),ride:ride)
        view.withUnsafeBytes { b in
            encoder.setVertexBytes(b.baseAddress!,length:b.count,index:0)
            encoder.setFragmentBytes(b.baseAddress!,length:b.count,index:0)
        }
        encoder.setFragmentTexture(noise,index:0)
        encoder.setFragmentTexture(map,index:1)
        encoder.setRenderPipelineState(backdrop)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.setRenderPipelineState(material)
        encoder.setDepthStencilState(depth)
        encoder.setVertexBuffer(points,offset:0,index:1)
        encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,indexBuffer:indices,indexBufferOffset:0)
        encoder.endEncoding()

        guard let exposure=commands.makeComputeCommandEncoder() else{return false}
        exposure.setComputePipelineState(shutter)
        view.withUnsafeBytes { b in exposure.setBytes(b.baseAddress!,length:b.count,index:0) }
        exposure.setTexture(negative,index:0)
        exposure.setTexture(target,index:1)
        exposure.dispatchThreads(MTLSize(width:target.width,height:target.height,depth:1),
                                 threadsPerThreadgroup:MTLSize(width:16,height:8,depth:1))
        exposure.endEncoding()
        return true
    }

    private static let source="""
    struct TrainDrive { float t, beat, hit, fader, low, mid, high, pulse; };
    struct Rider {
        float4 eye,side,up,forward;
        TrainDrive music;
        float4 previousEye,previousSide,previousUp,previousForward;
        float4 ride;
    };
    constant float3 evening=float3(-.323f,.117f,.939f);
    constant float3 copper=float3(1.71f,.58f,.178f);
    constant float3 ocean=float3(.024f,.618f,.89f);
    float3 marquee(float hue){
        float3 spectrum=abs(fract(hue+.552f+float3(0,.666667f,.333333f))*6.0f-3.0f);
        return .024f+.87f*saturate(spectrum-1);
    }
    float3 coastLight(float3 v,float night){
        float sun=saturate(dot(v,evening));
        float3 air=float3(.087f,.122f,.181f)+float3(.219f,.055f,.038f)*pow(sun,4.0f)
              +float3(.41f,.211f,.042f)*pow(sun,19.0f);
        float3 blueHour=float3(.032f,.037f,.141f)+float3(.265f,.054f,.023f)*pow(sun,9.0f);
        float3 dark=float3(.011f,.021f,.057f)+float3(.016f,.013f,.043f)*pow(sun,5.0f);
        return mix(mix(air,blueHour,smoothstep(0.0f,.58f,night)),dark,smoothstep(.48f,1.0f,night));
    }

    enum CoasterFinish : uint {
        trackRail, crimson, darkSteel, clampMetal, runningLight, warmBulb, skyline,
        treeTop, cement, pavilion, outerRim, wheelSpoke, cabin, trimLight, stud, archHalo, gallery
    };

    float4 sunGrid(float3 p){
        float3 right=normalize(float3(.939f,0,.323f));
        float3 sun=normalize(float3(-.323f,.184f,.939f));
        float3 up=cross(sun,right);
        return float4(dot(p,right)/176.0f,(dot(p,up)-15)/64.0f,.5f-dot(p,sun)/390.0f,1);
    }
    struct ShadeSample {
        float4 clip [[position]];
        float3 p;
        float3 local;
        float seed;
        uint kind [[flat]];
    };
    vertex ShadeSample rideShadowVertex(uint i [[vertex_id]],device const float4 *mesh [[buffer(1)]]) {
        float4 a=mesh[2*i],b=mesh[2*i+1];
        float4 clip=sunGrid(a.xyz);
        uint type=uint(a.w);
        if(type==skyline || type==outerRim || type==cabin || type==wheelSpoke)clip=float4(3,0,0,1);
        return {clip,a.xyz,b.xyz,b.w,type};
    }

    float pine(float3 local,float seed,float3 p,Field f) {
        float h=local.y;
        float2 leaf=p.xy*float2(1.55f,3.1f)+p.z*float2(1.78f,.41f);
        float n=f.noise(leaf).r*.71f+.29f*f.raw(leaf*3.14f);
        float x=abs(local.x);
        float branches=fract(h*(9.0f+seed*4.28f)+x*.69f+seed);
        float width=sqrt(max(.0f,1.0f-h))*(.47f+.39f*branches)*(.74f+.52f*seed);
        float spread=width*(smoothstep(.081f,.29f,h)+.03f);
        if(x>spread*(.31f+1.28f*n))discard_fragment();
        return n;
    }
    fragment void rideShadowFragment(ShadeSample q [[stage_in]],texture2d<float> tiles [[texture(0)]]){
        if(q.kind==treeTop)pine(q.local,q.seed,q.p,Field{tiles});
    }

    constexpr sampler shadeFilter(coord::normalized,address::clamp_to_edge,filter::linear,compare_func::less_equal);
    float castLight(float3 p,depth2d<float> source,float blur) {
        float3 plane=sunGrid(p).xyz;
        if(max(abs(plane.x),abs(plane.y))>1.0f || abs(plane.z-.5f)>.49f)return 1;
        float2 uv=plane.xy*float2(.5f,-.5f)+.5f;
        float2 pixel=blur/float2(source.get_width(),source.get_height());
        float z=plane.z-.00072f;
        float a=source.sample_compare(shadeFilter,uv+pixel*float2(-.5f,-.79f),z);
        a+=source.sample_compare(shadeFilter,uv+pixel*float2(.79f,-.5f),z);
        a+=source.sample_compare(shadeFilter,uv+pixel*float2(.5f,.79f),z);
        a+=source.sample_compare(shadeFilter,uv+pixel*float2(-.79f,.5f),z);
        return a*.25f;
    }

    struct ParkScreen { float4 clip [[position]]; float3 ray; };
    vertex ParkScreen parkVertex(uint i [[vertex_id]],constant Rider &r [[buffer(0)]]) {
        float2 xy=float2(i==1?3:-1,i==2?3:-1);
        float3 v=r.forward.xyz*r.side.w+r.side.xyz*(xy.x*.5f*r.eye.w)+r.up.xyz*(xy.y*.5f);
        return {float4(xy,.99999f,1),v};
    }
    fragment half4 parkFragment(ParkScreen input [[stage_in]],constant Rider &r [[buffer(0)]],
                                texture2d<float> tiles [[texture(0)]],depth2d<float> shadowMap [[texture(1)]]){
        Field f={tiles};
        float3 eye=r.eye.xyz,v=normalize(input.ray);
        float sun=saturate(dot(v,evening));
        float2 azimuth=v.xz/max(.001f,length(v.xz));
        float night=saturate(r.ride.x),twilight=smoothstep(.04f,.67f,night);
        float after=smoothstep(.37f,1.0f,night);
        float3 accent=marquee(r.ride.y);
        float3 mist=coastLight(v,night);
        float3 color=mist;
        float depth=0;
        float t=r.music.t;
        if(v.y>-.067f){
            float h=saturate(v.y);
            float3 top=float3(.011f,.032f,.113f);
            float3 blush=float3(.58f,.165f,.163f)+float3(.36f,.048f,.019f)*pow(sun,4.0f);
            top=mix(top,float3(.002f,.004f,.017f),twilight);
            blush=mix(blush,float3(.137f,.091f,.281f),twilight);
            blush=mix(blush,float3(.016f,.039f,.09f),after);
            float3 sky=mix(blush,top,smoothstep(.018f,.64f,h));
            float2 uv=v.xz/max(.118f,h+.115f);
            float wind=t*.019f;
            float2 point=uv*float2(1.81f,4.2f)+float2(wind,9.3f);
            float vapor=f.cloud(point);
            float cloud=f.cloud(point*2.21f+vapor*1.46f);
            float shadow=smoothstep(.44f,.71f,vapor*.72f+cloud*.34f);
            float rim=exp2(-sq((vapor*.72f+cloud*.34f-.494f)*12.0f));
            float3 bank=mix(float3(.054f,.055f,.108f),float3(.212f,.055f,.087f),1.0f-h);
            bank=mix(bank,float3(.037f,.022f,.081f),twilight);
            bank=mix(bank,float3(.01f,.008f,.028f),after);
            sky=mix(sky,bank,shadow*.75f);
            sky+=float3(.42f,.122f,.042f)*rim*(.15f+.85f*sun)*(.42f+cloud)*(1.0f-twilight);
            float3 sunset=normalize(evening-float3(0,night*.256f,0));
            float dist=length(v-sunset);
            sky+=float3(1.4f,.68f,.137f)*exp2(-sq(dist*3.7f))*(1.0f-night);
            sky+=copper*(4.4f*exp2(-sq(dist*21.0f))+21.0f*(1.0f-smoothstep(.024f,.026f,dist)))*(1.0f-twilight);
            if(after>.001f){
                float3 moon=normalize(float3(.42f,.332f,1));
                float a=length(v-moon);
                float2 stars=v.xz*184.0f/max(.7f,1+v.y);
                float2 stellar=f.noise(floor(stars)+.5f).gb*.64f+.18f;
                float star=smoothstep(.981f,1.0f,hash(floor(stars)));
                float pin=exp2(-sq(length(fract(stars)-stellar)*5.43f));
                float moonLight=.13f*exp2(-sq(a*7.9f))+.27f*exp2(-sq(a*21.0f));
                float plate=(1-smoothstep(.029f,.031f,a))*(.88f+.51f*f.cloud(v.xy*187));
                sky+=float3(.57f,.751f,1.18f)*after*(moonLight+plate+star*pin*.29f)*(1.0f-.74f*shadow);
            }
            float3 atmosphere=mix(mist,sky,smoothstep(-.006f,.041f,v.y));
            float farline=.039f+.194f*sq(f.cloud(azimuth*5.1f+11.7f));
            float range=.006f+.146f*sq(f.cloud(azimuth*8.6f));
            float front=-.015f+.095f*sq(f.cloud(azimuth*12.8f+3));
            float m=1.0f-smoothstep(farline-.003f,farline+.003f,v.y);
            atmosphere=mix(atmosphere,mist*.92f+float3(.09f,.035f,.041f)*(1.0f-.94f*night),m);
            if(v.y<range)atmosphere=mist*.68f+float3(.021f,.031f,.038f)*(1.0f-.87f*night);
            if(v.y<front)atmosphere=mist*.39f+float3(.019f,.026f,.034f)*(1.0f-.94f*night);
            color=atmosphere;
        }
        if(v.y<0.0f){
            float d=eye.y/-v.y;
            float2 p=eye.xz+d*v.xz;
            float radial=length(p);
            if(radial<800.0f){
                depth=d;
                float4 soil=f.noise(p*.39f);
                float4 detail=f.noise(p*1.52f);
                float turf=f.cloud(p*.079f+soil.g*.25f);
                float edge=158.0f+6.4f*f.cloud(p*.041f);
                float3 ground;
                if(radial>edge && radial<342.0f){
                    float4 chop=f.noise(p*float2(.45f,2.16f)+float2(t*.16f,t*.32f));
                    float shine=saturate(dot(reflect(v,normalize(float3((chop.x-.5f)*.19f,1,(chop.z-.5f)*.21f))),evening));
                    float reflection=pow(shine,193.0f)*(.08f+3.12f*pow(chop.b,6.0f));
                    ground=mix(float3(.024f,.055f,.098f),float3(.107f,.103f,.17f),chop.r);
                    ground*=mix(float3(1),float3(.102f,.19f,.34f),night);
                    float2 towers=azimuth*51+chop.rb*.84f;
                    float stain=f.noise(towers).r;
                    float3 reflected=mix(accent,copper,.5f+.5f*sin(towers.x*4.62f+towers.y*3.7f));
                    ground+=reflected*step(.57f,stain)*pow(chop.g,4.0f)*(.076f+.34f*twilight);
                    ground+=copper*reflection*(1.0f-twilight);
                    ground+=float3(.61f,.21f,.023f)*pow(detail.b,12.0f)*(.3f+.7f*soil.a);
                } else {
                    float sunlight=radial<166 ? castLight(float3(p.x,0,p.y),shadowMap,1.85f):.65f;
                    ground=mix(float3(.007f,.029f,.037f),float3(.084f,.078f,.058f),turf);
                    ground*=.64f+soil.g*.4f+detail.b*.23f;
                    float2 path=p+float2(3.2f*sin(p.y*.059f),3.1f*cos(p.x*.063f));
                    float2 tile=abs(fract((path+4.2f)/float2(44,54))-.5f)*float2(44,54);
                    float road=min(min(tile.x,tile.y),abs(radial-131));
                    if(road<2.72f || (abs(p.x)<56 && p.y>71)){
                        float groove=abs(fract((p.x+p.y)*.91f)-.5f);
                        ground=mix(float3(.029f,.033f,.042f),float3(.131f,.115f,.104f),soil.a)*(.83f+.29f*detail.a);
                        ground*=.68f+.32f*smoothstep(.015f,.072f,groove);
                        ground+=float3(.091f,.064f,.041f)*exp2(-sq((road-2.2f)*5));
                    }
                    if(abs(radial-edge)<3.1f)ground=float3(.123f,.116f,.119f);
                    float2 paths=float2(tile.x-2.76f,tile.y-2.76f);
                    float lip=min(abs(paths.x),abs(paths.y));
                    float k=fract((p.x+p.y)*.091f)-.5f;
                    float bulb=exp2(-sq(lip*1.64f)-sq(k*7.6f));
                    if(radial>172)bulb=0;
                    ground*=mix(float3(.24f,.33f,.47f),float3(1.51f,.89f,.69f),sunlight);
                    ground*=mix(float3(1),float3(.23f,.32f,.63f),night)*(.944f+.163f*r.music.low);
                    ground+=mix(copper,accent,night*turf)*bulb*(.068f+.13f*r.music.low+.09f*night);
                }
                color=mix(ground,mist,1.0f-exp(-min(620.0f,d)*.00161f));
            }
        }
        return half4(half3(color),depth);
    }

    struct CarSample {
        float4 clip [[position]];
        float3 where;
        float3 normal;
        float address;
        uint kind [[flat]];
    };
    vertex CarSample coasterVertex(uint i [[vertex_id]],constant Rider &r [[buffer(0)]],
                                    device const float4 *mesh [[buffer(1)]]) {
        float4 a=mesh[2*i],b=mesh[2*i+1];
        uint kind=uint(a.w);
        float3 p=a.xyz,n=b.xyz;
        if(kind==outerRim || kind==wheelSpoke || kind==cabin) {
            float angle=.043f*r.music.t;
            float2 center=float2(41,31);
            if(kind==cabin) {
                float2 ref=25.0f*float2(cos(b.w),sin(b.w));
                p.xy+=turn(ref,angle)-ref;
            } else {
                p.xy=turn(p.xy-center,angle)+center;
                n.xy=turn(n.xy,angle);
            }
        }
        float3 offset=p-r.eye.xyz;
        float x=dot(offset,r.side.xyz),y=dot(offset,r.up.xyz),z=dot(offset,r.forward.xyz);
        float scale=2.0f*r.side.w;
        float4 clip=float4(scale*x/r.eye.w,scale*y,(z-.065f)*1.00008f,z);
        return {clip,p,n,b.w,kind};
    }

    fragment half4 coasterFragment(CarSample input [[stage_in]],constant Rider &r [[buffer(0)]],
                                     texture2d<float> tiles [[texture(0)]],depth2d<float> shadowMap [[texture(1)]]){
        Field f={tiles};
        float3 p=input.where,n=normalize(input.normal);
        float night=saturate(r.ride.x);
        float3 accent=marquee(r.ride.y);
        float3 v=p-r.eye.xyz;
        float d=length(v);
        v/=max(.001f,d);
        float3 h=reflect(v,n);
        float rim=pow(1.0f-saturate(abs(dot(n,v))),3.0f);
        float facing=saturate(dot(n,evening));
        float fall=saturate(dot(h,evening));
        float sunlight=d<185 ? castLight(p+n*.044f,shadowMap,.61f):1;
        float3 light=float3(.14f,.19f,.27f)*(.24f+.76f*saturate(n.y*.81f+.34f));
        light+=float3(.98f,.42f,.144f)*(.077f+.91f*facing*sunlight);
        light*=mix(float3(1),float3(.253f,.39f,.73f),night);
        float u=input.address;
        float3 hue=0;
        float chase=sq(.5f+.5f*cos(u*.39f-r.music.beat*tau/4.0f));
        float power=.53f+.51f*r.music.low+.27f*r.music.hit;
        float3 petrol=float3(.024f,.057f,.077f);
        float3 sunset=float3(1.31f,.42f,.124f);
        uint part=input.kind;
        if(part==trackRail || part==clampMetal || part==darkSteel || part==crimson || part==stud){
            float4 speck=f.noise(p.xy*4.22f+p.z*3.73f);
            float3 fleck=float3(.75f,.78f,.84f)+.31f*speck.g+.15f*speck.a;
            float highlight=pow(fall,54.0f)*sunlight*(1.0f-night);
            float3 reflection=mix(float3(.112f,.043f,.035f),float3(.36f,.527f,.711f),smoothstep(-.16f,.48f,h.y));
            reflection+=sunset*exp2(-sq((h.y-.102f)*5.6f))*(.179f+.81f*fall);
            reflection*=mix(float3(1),float3(.164f,.274f,.581f),night);
            if(part==trackRail){
                float ridge=exp2(-sq((h.y-.27f)*18.7f));
                hue=light*float3(.43f,.41f,.39f)+reflection*.41f;
                hue+=float3(1.41f,.763f,.282f)*(2.16f*highlight+.48f*pow(fall,9.0f));
                hue+=float3(1.12f,1.32f,1.49f)*(.24f*ridge+.14f*rim);
                float galleryFill=smoothstep(638.0f,655.0f,u)*(1-smoothstep(753.0f,771.0f,u));
                hue+=accent*(.11f+.16f*night)*power*chase;
                hue+=accent*exp2(-sq((h.y-.68f)*11.0f))*galleryFill*.6f;
            }
            if(part==crimson){
                hue=float3(.534f,.034f,.009f)*light;
                hue+=accent*night*.034f*chase;
                hue+=reflection*(.023f+.11f*rim)+.35f*sunset*highlight;
            }
            if(part==darkSteel)hue=petrol*light+reflection*(.044f+.133f*rim)+.48f*sunset*highlight;
            if(part==clampMetal)hue=float3(.154f,.171f,.186f)*light+reflection*.103f;
            if(part==stud)hue=reflection*.69f+light*.38f;
            // Midrange drives reflected colour along the running gear. Reserve
            // sharp transients for the smaller lamps rather than the whole sky.
            hue*=.907f+.21f*r.music.mid;
            hue+=accent*r.music.mid*(.029f+.055f*chase)*(.31f+.69f*saturate(n.y));
            if(part==darkSteel)hue+=night*accent*.009f*saturate(n.y+.59f);
            hue*=fleck;
        }
        if(part==gallery || part==archHalo){
            float pattern=.5f+.5f*cos(u*.146f-r.music.beat*tau/8.0f);
            float3 tint=mix(accent,copper,pattern*pattern*.87f);
            float gain=part==gallery ? .94f:.22f;
            hue=tint*(.48f+power*1.35f)*gain;
        }
        if(part==runningLight){
            hue=accent*(.194f+power*(.33f+1.86f*chase));
        }
        if(part==warmBulb)hue=copper*(.96f+power*1.22f);
        if(part==trimLight)hue=mix(accent,copper,.5f+.5f*cos(u))*(.73f+power*1.43f);
        if(part==skyline || part==pavilion) {
            float2 uv=float2(p.x+p.z,p.y);
            float2 cell=uv*(part==skyline?float2(.39f+u*.19f,.226f+u*.108f):float2(.766f,.857f));
            float2 grid=abs(fract(cell)-.5f);
            float lamp=hash(floor(cell)+floor(u*116));
            float offices=hash(float2(floor(u*354),floor(cell.y)));
            float window=smoothstep(.094f,.193f,min(.51f-grid.x,.51f-grid.y));
            float3 pane=mix(float3(.013f,.025f,.052f),float3(.069f,.063f,.061f),fract(u*17.22f));
            hue=pane*(.47f+light)+float3(.191f,.173f,.18f)*pow(fall,17.0f);
            hue*=mix(float3(1),float3(.18f,.22f,.41f),night);
            if(n.y<.3f) {
                hue*=.41f+.65f*window;
                float density=lamp*.71f+offices*.29f;
                float3 glazing=mix(copper,float3(.47f,.63f,1.14f),step(.43f,u));
                float on=step(.68f,density)*(.33f+.41f*lamp);
                hue+=glazing*window*on*sq(lamp)*(.36f+.19f*night);
                if(part==skyline){
                    float line=exp2(-sq((grid.y-.45f)*22.0f));
                    float panel=step(.82f,u)*line*step(.8f,offices);
                    hue+=mix(accent,sunset,step(.9f,u))*panel*.24f;
                }
                if(part==pavilion)hue+=mix(accent,sunset,step(.5f,lamp))*window*(.19f+1.02f*lamp);
            }
        }
        if(part==treeTop) {
            float leaf=pine(input.normal,u,p,f);
            float grain=f.raw(p.yx*5.7f+p.z*4.1f);
            float3 albedo=mix(float3(.012f,.054f,.052f),float3(.16f,.137f,.041f),u);
            float edge=saturate(abs(input.normal.x)+input.normal.y*.44f);
            float3 lit=float3(.124f,.166f,.221f)+(copper*.43f)*sunlight*edge;
            hue=albedo*lit*sq(leaf*1.22f+.58f*grain)*mix(float3(1),float3(.39f,.56f,.83f),night);
        }
        if(part==cement)hue=float3(.21f,.194f,.178f)*light;
        if(part==wheelSpoke)hue=float3(.43f,.496f,.534f)*light;
        if(part==outerRim){
            float flag=.5f+.5f*cos(u*3+r.music.beat*tau/8);
            hue=mix(accent,copper,flag)*(1.1f+1.21f*r.music.high+.34f*r.music.hit);
        }
        if(part==cabin){
            float center=31.0f+25.0f*sin(u+.043f*r.music.t);
            hue=float3(.79f,.041f,.027f)*light;
            if(p.y>center-1.1f && p.y<center-.39f)hue=copper*(.46f+.26f*r.music.mid);
        }
        float haze=1.0f-exp(-d*.00183f);
        hue=mix(hue,coastLight(v,night),haze);
        return half4(half3(clamp(hue,0.0f,48.0f)),d);
    }

    // An eleven millisecond shutter, along the motion of the actual track.
    // Reprojection uses the previous mathematical pose, so a pause, cut or
    // time jump never blends in a stale frame. Leave distant scenery sharp.
    kernel void rideExposure(constant Rider &r [[buffer(0)]],
            texture2d<half> src [[texture(0)]],texture2d<half,access::write> dst [[texture(1)]],
            uint2 xy [[thread_position_in_grid]]) {
        float2 size=float2(dst.get_width(),dst.get_height());
        float2 uv=(float2(xy)+.5f)/size;
        half4 source=src.read(xy);
        float depth=float(source.w);
        float3 rgb=float3(source.xyz);
        if(depth>.27f && depth<96) {
            float2 q=(uv-.5f)*float2(r.eye.w,-1);
            float3 rd=normalize(r.forward.xyz*r.side.w+r.side.xyz*q.x+r.up.xyz*q.y);
            float3 prior=r.eye.xyz-r.previousEye.xyz+rd*depth;
            float2 projected=float2(dot(prior,r.previousSide.xyz),dot(prior,r.previousUp.xyz));
            projected*=r.previousSide.w/max(.01f,dot(prior,r.previousForward.xyz));
            float2 motion=(projected-q)*float2(1/r.eye.w,-1);
            float magnitude=length(motion*size);
            float gain=1-smoothstep(21.0f,96.0f,depth);
            motion*=gain*min(1.0f,.035f/max(.0001f,length(motion)));
            if(magnitude>.56f) {
                float weight=1;
                for(int j=-4;j<=4;j++){
                    if(j==0)continue;
                    half4 b=src.sample(imageLinear,uv+motion*(float(j)*.119f));
                    float blend=(1.0f-.118f*float(abs(j)))/(1.0f+sq((float(b.w)-depth)*1.7f/max(1.0f,depth)));
                    rgb+=float3(b.rgb)*blend;
                    weight+=blend;
                }
                rgb/=weight;
            }
        }
        dst.write(half4(half3(rgb),0),xy);
    }
    """
}
