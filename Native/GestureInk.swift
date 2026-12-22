import CoreGraphics
import Foundation
import Metal

/// A private sheet containing a few animated hand movements for one exact
/// edit. Rows are sorted by source time, never wall time or deck progress.
/// The projector never runs Vision, opens a network connection or waits on
/// a motion job. Missing, stale and untrusted sheets are ordinary quiet shots.
struct GestureSheet {
    typealias Row=SIMD16<Float>
    let marks:[Row]
    let aspect:Double
    enum Stroke {case lift,sweep,open,fall}
    // Keep the decision fixed for a complete gesture even on seeks. A
    // camera pan moves the neck with the hands, so work relative to it.
    private let strokes:[Float:Stroke]
    static func same(_ a:Row,_ b:Row)->Bool {
        a[1]==b[1] && a[2]==b[2] && a[3]==b[3]
    }
    static func reach(_ row:Row,_ aspect:Double)->SIMD2<Double> {
        SIMD2(aspect*Double(row[4]-row[8]),Double(row[5]-row[9]))
    }
    init?(_ key:String,source:URL) {
        let sheet=LibraryFilm.root.appendingPathComponent("gestures/"+key+".bin")
        guard !key.contains("/"),let info=try? source.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              let size=info.fileSize,let modified=info.contentModificationDate,
              let count=try? sheet.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              (96...4194304).contains(count),let data=try? Data(contentsOf:sheet,options:.mappedIfSafe),
              data.count==count,data.prefix(8)==Data("RLGEST01".utf8) else{return nil}
        let header=data.withUnsafeBytes{ raw in
            (raw.loadUnaligned(fromByteOffset:8,as:Int64.self),
             raw.loadUnaligned(fromByteOffset:16,as:Int64.self),
             raw.loadUnaligned(fromByteOffset:24,as:UInt32.self),
             raw.loadUnaligned(fromByteOffset:28,as:Float.self))
        }
        guard header.0==size,abs(Double(header.1)-modified.timeIntervalSince1970*1000)<1.2,
              data.count==32+64*Int(header.2),(0.35...4).contains(header.3) else{return nil}
        var rows=[Row](repeating:.zero,count:Int(header.2))
        _=rows.withUnsafeMutableBytes{data.copyBytes(to:$0,from:32..<count)}
        self.init(marks:rows,aspect:Double(header.3))
    }

    init?(marks rows:[Row],aspect:Double) {
        guard (0.35...4).contains(aspect) else{return nil}
        var last:Float = -1
        for r in rows {
            guard (0..<16).allSatisfy({r[$0].isFinite}),r[0]>last,r[1]>=0,r[1]<=r[0],r[0]<=r[2],
                  r[2]-r[1]>0.5,r[2]-r[1]<4,r[3] != 0,abs(r[3])<65536,
                  (4...13).allSatisfy({(-0.5...1.5).contains(r[$0])}),
                  (0.04...0.84).contains(r[14]),(0...1).contains(r[15]) else{return nil}
            last=r[0]
        }
        var kinds=[Float:Stroke](),i=0
        while i<rows.count {
            let first=rows[i],span=Double(first[14])
            var j=i,paired=0,minimum=Double.infinity,maximum=0.0
            while j<rows.count,Self.same(first,rows[j]) {
                let row=rows[j]
                if row[12] != row[8] || row[13] != row[9] {
                    paired+=1
                    let dx=Double(row[12]-row[4])*aspect,dy=Double(row[13]-row[5])
                    let distance=hypot(dx,dy)/Double(row[14])
                    minimum=min(minimum,distance); maximum=max(maximum,distance)
                }
                j+=1
            }
            let travel=Self.reach(rows[j-1],aspect)-Self.reach(first,aspect)
            let kind:Stroke
            if paired*4 >= (j-i)*3 && maximum>0.7 && maximum-minimum>0.34 {kind = .open}
            else if abs(travel.y)>max(abs(travel.x)*0.8,span*0.28) {kind=travel.y<0 ? .lift:.fall}
            else {kind = .sweep}
            kinds[first[1]]=kind
            i=j
        }
        marks=rows;self.aspect=aspect;strokes=kinds
    }

    func stroke(_ r:Row)->Stroke {strokes[r[1]] ?? .sweep}

    // Direction and velocity in shoulder widths per second. Discard motion
    // outside this take and bound a bad detection's influence on the ink.
    func velocity(_ r:Row)->SIMD2<Double> {
        let t=Double(r[0])
        let a=at(t-0.09).flatMap{Self.same(r,$0) ? $0:nil} ?? r
        let b=at(t+0.065).flatMap{Self.same(r,$0) ? $0:nil} ?? r
        let dt=Double(b[0]-a[0])
        guard dt>0.04 else{return .zero}
        let v=(Self.reach(b,aspect)-Self.reach(a,aspect))/(dt*Double(r[14]))
        return v/max(1,hypot(v.x,v.y)/4.5)
    }

    func at(_ time:Double)->Row? {
        let t=Float(time)
        var lo=0,hi=marks.count
        while lo<hi {
            let mid=(lo+hi)/2
            if marks[mid][0]<=t {lo=mid+1} else {hi=mid}
        }
        guard lo>0 else{return nil}
        let a=marks[lo-1]
        guard t<=a[2],t>=a[1] else{return nil}
        if t==a[0] {return a}
        guard lo<marks.count else{return nil}
        let b=marks[lo]
        guard Self.same(a,b),b[0]-a[0]<0.28 else{return nil}
        // Preserve the exact timed samples and soften changes in direction
        // between them. Never borrow a tangent from another performer.
        let prev=lo>=2 && Self.same(marks[lo-2],a) && a[0]-marks[lo-2][0]<0.28 ? marks[lo-2]:a
        let next=lo+1<marks.count && Self.same(marks[lo+1],b) && marks[lo+1][0]-b[0]<0.28 ? marks[lo+1]:b
        let dt=b[0]-a[0],s=(t-a[0])/dt
        let enter=(b-prev)*(dt/(b[0]-prev[0]))
        let leave=(next-a)*(dt/(next[0]-a[0]))
        let interpolation=a+(b-a)*(s*s*(3-2*s))
        var row=interpolation+(enter*(1-s)-leave*s)*(s*(1-s))
        row[0]=t
        row[14]=max(0.04,min(0.84,row[14]))
        row[15]=max(0,min(1,row[15]))
        return row
    }
}

/// The brush lives on the serial projection worker. The two surfaces cover
/// a splice with two simultaneous gestures. StageFilm completes both passes
/// before either surface can be written by another frame.
final class GestureInk {
    private typealias Point=SIMD2<Double>
    private let device:MTLDevice
    private let paper:CGContext
    private let width=960,height=540
    private var surfaces=[MTLTexture?](repeating:nil,count:2),slot=0

    init?(_ device:MTLDevice) {
        self.device=device
        let format=CGBitmapInfo.byteOrder32Big.rawValue|CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,
                    bytesPerRow:4*width,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:format) else{return nil}
        paper=ctx
    }

    private func texture()->MTLTexture? {
        slot=1-slot
        if surfaces[slot]==nil {
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:width,height:height,mipmapped:false)
            desc.usage=[.shaderRead];desc.storageMode = .shared
            surfaces[slot]=device.makeTexture(descriptor:desc)
        }
        return surfaces[slot]
    }
    private func point(_ p:Point)->CGPoint {CGPoint(x:p.x,y:p.y)}
    private func direction(_ angle:Double)->Point {Point(cos(angle),sin(angle))}
    private func unit(_ p:Point)->Point {p/max(1,hypot(p.x,p.y))}
    private func ease(_ x:Double)->Double {let t=clamp(x);return t*t*(3-2*t)}

    func draw(_ sheet:GestureSheet,at time:Double,scene:Int,beat:Double,treble:Double)->(MTLTexture,SIMD4<Float>)? {
        guard let now=sheet.at(time) else{return nil}
        let duration=Double(now[2]-now[1]),age=time-Double(now[1]),remaining=Double(now[2])-time
        let envelope=ease(age/min(0.24,duration*0.21))*ease(remaining/min(0.34,duration*0.29))
        let opacity=envelope*ease((Double(now[15])-0.23)/0.34)
        guard opacity>0.006,let surface=texture(),let ptr=paper.data else{return nil}
        let h=Double(height),w=h*sheet.aspect
        let id=Int(abs(now[3])),side=now[3]>0 ? 1.0 : -1.0
        let phase=age/duration
        let scale=clamp(h*Double(now[14]),60,185)
        let seed=Double(id)*2.93+Double(scene)*0.479
        let lift=0.9+0.16*clamp(treble)+0.08*cos(beat*Double.pi/4+seed)
        let flow=sheet.velocity(now),speed=ease(hypot(flow.x,flow.y)/3.1)
        let motif:Int
        switch sheet.stroke(now) {
        case .lift:motif=1
        case .fall:motif=0
        case .open:motif=2
        case .sweep:motif=3
        }
        // Keep the three custom palettes, but let the dancer choose the
        // gesture. A raised hand opens petals. Two hands stretch a ribbon.
        let tint:[Double]
        switch scene == -7 ? 1 : scene == -6 ? 2 : scene == -5 ? 0 : motif {
        case 0:tint=[0.17,0.86,1.0]
        case 1:tint=[1.0,0.17,0.34]
        case 2:tint=[1.0,0.49,0.09]
        default:tint=[0.42,0.36,1.0]
        }
        func joint(_ r:GestureSheet.Row,_ k:Int)->Point {
            Point(w*Double(r[k]),h*Double(r[k+1]))
        }
        func tip(_ row:GestureSheet.Row)->Point {
            let wrist=joint(row,4),elbow=joint(row,6)
            return wrist+unit(wrist-elbow)*min(16,Double(row[14])*h*0.105)
        }
        let start=tip(now),head=joint(now,10),neck=joint(now,8)
        let aim=unit(start-joint(now,6)),outward=unit(start-neck)
        let bias=Point(0,motif==0 ? 0.38:-0.22)
        let lead=unit(flow)*(0.88*speed)
        let fromFace=unit(start-head)
        let feeler=aim*0.45+outward*0.61+bias+lead
        let inward=min(0,feeler.x*fromFace.x+feeler.y*fromFace.y)
        let away=unit(feeler+fromFace*(0.24-inward))
        let transverse=Point(-away.y,away.x)*side
        func color(_ warmth:Double,_ alpha:Double) {
            let f=clamp(warmth)
            let c=CGColor(red:tint[0]+(1-tint[0])*f,green:tint[1]+(0.86-tint[1])*f,
                          blue:tint[2]+(0.61-tint[2])*f,alpha:clamp(alpha*opacity))
            paper.setFillColor(c);paper.setStrokeColor(c)
        }
        paper.saveGState()
        paper.clear(CGRect(x:0,y:0,width:width,height:height))
        paper.translateBy(x:0,y:h)
        paper.scaleBy(x:Double(width)/w,y:-1)
        paper.setLineCap(.round);paper.setLineJoin(.round)
        // A narrow translucent wash under a split-nib flourish. The taper
        // is geometric so it survives downsampling to a small projector.
        func quill(_ points:[Point],_ breadth:Double,_ hue:Double,_ alpha:Double) {
            guard points.count>2 else{return}
            let path=CGMutablePath()
            var edges=[Point]()
            for i in points.indices {
                let v=unit(points[min(points.count-1,i+1)]-points[max(0,i-1)])
                let f=Double(i)/Double(points.count-1)
                let size=breadth*pow(max(0,sin(Double.pi*f)),0.72)*(0.85+0.15*sin(13*f+seed))
                let lateral=Point(-v.y,v.x)*size
                if i==0 {path.move(to:point(points[i]))}else{path.addLine(to:point(points[i]+lateral))}
                edges.append(points[i]-lateral)
            }
            for q in edges.reversed(){path.addLine(to:point(q))}
            path.closeSubpath()
            color(hue,alpha);paper.addPath(path);paper.fillPath()
        }
        // Measured history moves with the dancer. Every strand departs
        // the hand at its own instant then drifts away under its own weight.
        let reach=min(0.78,age)
        var path=[Point]()
        for j in 0...30 {
            let f=Double(j)/30
            guard let old=sheet.at(time-f*reach),GestureSheet.same(old,now) else{break}
            let loft=Point(0,-0.22*f*f)+transverse*(0.10*f*sin(5*f+seed+age))
            path.append(tip(old)+loft*scale)
        }
        quill(path,5.2,0.02,0.19)
        quill(path,1.46,0.83,0.96)
        for strand in 0...2 {
            let t=Double(strand)
            let wire=path.enumerated().map{ i,p -> Point in
                let f=Double(i)/30
                return p+transverse*(scale*f*(0.04+0.048*t)*sin(6*f-2*age+t*2))
            }
            quill(wire,0.58+0.15*t,0.29*t,0.83-0.16*t)
        }
        // Foil petals, an astrolabe, pearl spray or a sweep of ink. Never
        // paint a frame outline. Allow the wrist to write into empty space.
        let bloom=ease(phase*3.5)
        let arc=scale*(0.15+0.47*bloom)*lift*(0.82+0.36*speed)
        let baseAngle=atan2(away.y,away.x)
        if motif==2 {
            let other=joint(now,12)
            let axis=unit(other-start)
            let separation=hypot(other.x-start.x,other.y-start.y)
            // Offline tracking chooses one or two hands for the entire
            // event. Stay attached as the second hand enters or leaves.
            let bridge=other != neck && separation>scale*0.14
            let centre=bridge ? (start+other)*0.5:start+away*(0.46*arc)
            let radius=bridge ? separation*0.49:0.52*arc
            let initial=bridge ? atan2(axis.y,axis.x)+Double.pi:baseAngle+Double.pi
            for layer in 0...3 {
                let d=Double(layer)
                let turn=initial+0.16*d*sin(age*1.72+seed)
                let along=direction(turn),up=direction(turn+Double.pi/2)
                let sweep=(1.14+d*0.21)*Double.pi*bloom
                var curve=[Point]()
                for j in 0...55 {
                    let a=sweep*Double(j)/55*(layer%2==0 ? 1 : -1)
                    let r=radius*(0.98+0.014*d)
                    let depth=0.26+0.22*sin(d*1.51+age*1.95)
                    curve.append(centre+along*(r*cos(a))+up*(r*depth*sin(a)))
                }
                quill(curve,layer==0 ? 1.46:0.74,0.22*d,0.95)
                if let end=curve.last {
                    color(0.95,0.94);paper.fillEllipse(in:CGRect(x:end.x-1.65,y:end.y-1.65,width:3.3,height:3.3))
                }
            }
        } else {
            for leaf in 0..<(motif==1 ? 10:6) {
                let u=Double(leaf),s=sin(seed*17+u*3.12)
                let lobe=sin(1.43*u+seed)
                let fan=motif==3 ? 0.26:motif==0 ? 0.50:0.98
                let turn=baseAngle+fan*lobe+0.10*sin(age*3.72+u)
                let spine=direction(turn),across=direction(turn+Double.pi/2)
                let draw=ease(phase*3.0-u*0.059)
                let extent=arc*(0.82+0.21*s+0.20*sin(u*6.72))
                let curl=0.31*sin(seed+u+age*1.47)
                var plume=[Point]()
                for j in 0...22 {
                    let f=draw*Double(j)/22
                    let sway=curl*sin(f*4.4)*f+0.042*sin(u+f*7.6)*f
                    plume.append(start+(spine*f+across*sway)*extent+Point(0,0.088*f*f*scale))
                }
                quill(plume,leaf%3==0 ? 1.42:0.68,0.32+0.32*s,0.84)
                guard let end=plume.last,draw>0.54 else{continue}
                if motif==1 {
                    let spread=(0.18+0.05*s)*scale*draw
                    let petal=(0...14).map{ i -> Point in
                        let x=Double(i)/14
                        return end+(spine*x+across*(0.32*sin(x*2.6)))*spread
                    }
                    quill(petal,2.1+0.94*lobe,0.5+0.45*lobe,0.95)
                }else if motif==0 {
                    color(0.8,0.96)
                    paper.setLineWidth(0.98)
                    let r=2.3+s
                    paper.strokeEllipse(in:CGRect(x:end.x-r,y:end.y-r,width:2*r,height:2*r))
                }
            }
        }
        // Emit at fixed source timestamps. Flecks retain the velocity
        // of that wrist at release, even if the dancer reverses direction.
        // Seeking straight to the same source frame gives the same path.
        for i in 0..<32 {
            let u=Double(i),birth=Double(now[1])+duration*(u+0.5)/32
            let delay=time-birth,life=0.48+0.27*abs(cos(u*12.4))
            guard delay>=0,delay<life,let old=sheet.at(birth),
                  GestureSheet.same(old,now),old[15]>0.40 else{continue}
            let velocity=sheet.velocity(old)
            let initial=unit(tip(old)-joint(old,8))
            let angle=atan2(initial.y,initial.x)+1.03*sin(23.3*u+seed)
            let ray=direction(angle)*(0.29+0.36*abs(cos(u*7.4)))
            let coast=(ray+velocity*0.29)*(delay/(1+1.65*delay))
            let gravity=Point(0,delay*(0.59*delay-0.20))
            let dust=tip(old)+(coast+gravity)*clamp(h*Double(old[14]),60,185)
            let f=delay/life
            let r=(0.54+1.55*pow(abs(sin(u*0.69)),6))*(1-0.42*f)
            color(0.5+0.5*sin(u*3),0.80*ease(delay/0.075)*(1-ease(f)))
            paper.fillEllipse(in:CGRect(x:dust.x-r,y:dust.y-r,width:2*r,height:2*r))
        }
        // Keep the performing face legible, including the foreground eye.
        paper.setBlendMode(.destinationOut)
        paper.setFillColor(CGColor(gray:0,alpha:0.41))
        for i in 0..<8 {
            let r=(0.32-0.018*Double(i))*scale
            paper.fillEllipse(in:CGRect(x:head.x-r,y:head.y-1.2*r,width:r*2,height:r*2.4))
        }
        paper.restoreGState()
        surface.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:ptr,bytesPerRow:4*width)
        return (surface,SIMD4(Float(opacity),now[10],now[11],now[14]))
    }
}
