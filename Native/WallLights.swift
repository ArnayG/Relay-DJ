import AppKit
import CoreText

private enum WallInk {
    static let rgb = CGColorSpaceCreateDeviceRGB()
    static let orange = color(0xff4d00).cgColor
    static let ochre = color(0x8e2200).cgColor
    static let ember = color(0x451003).cgColor
    static let peach = color(0xffb45e).cgColor
    static let ink = color(0x030305).cgColor
    static let paper = color(0xfff9e7).cgColor
    static let red = color(0xff103e).cgColor
    static let steel = color(0x45475a).cgColor
    static let silver = color(0xa5abbe).cgColor
    static let bone = color(0xe6e9ed).cgColor
    static let white = color(0xffffff).cgColor
    static let royal = color(0x0d37ff).cgColor
    static let sky = color(0x369cff).cgColor
    private static let reflection = [
        0x090211,0x17092b,0x36136d,0x8439ff,0xd19dff,0xfeeaff,0x7b42ed,
        0x210267,0x080314,0x070710,0x201738,0x5c4a75,0xaca4c0,0xebeaff,
        0xffffff,0xa098bb,0x383146,0x100b1f,0x03030b,0x0e0427,0x4006a2,
        0x6920e0,0x9872f0,0xe2d6f8,0xffffff,0x928ba1,0x1b1326,0x070414
    ]
    static let mercury:[CGColor] = {
        var ramp=[CGColor]()
        for (a,b) in zip(reflection,reflection.dropFirst()) {
            let middle = ((a & 0xfefefe) >> 1) + ((b & 0xfefefe) >> 1)
            ramp.append(color(a).cgColor)
            ramp.append(color(middle).cgColor)
        }
        ramp.append(color(reflection.last!).cgColor)
        return ramp
    }()
}

// The same CoreText outlines drive all billboard strips until the next word.
private final class BillboardRun {
    private static let cache:NSCache<NSString,BillboardRun> = {
        let c=NSCache<NSString,BillboardRun>()
        c.countLimit=48
        return c
    }()
    static func word(_ title:String,_ beat:Double) -> BillboardRun {
        let first = title.prefix(100).split(separator:"(").first ?? title.prefix(100)
        let words = first.split(whereSeparator:{$0.isWhitespace})
        let i = Int(floor(beat/4)) % max(1,words.count)
        let word = words.isEmpty ? "LIVE" : words[abs(i)].uppercased()
        let key = word as NSString
        if let cached = cache.object(forKey:key) {return cached}
        let cached = BillboardRun(word)
        cache.setObject(cached,forKey:key)
        return cached
    }
    let line:CTLine, width:Double, height:Double
    private init(_ word:String) {
        let font = CTFontCreateWithName("BarlowCondensed-Regular" as CFString,200,nil)
        let attributes:[NSAttributedString.Key:Any] = [
            .font:font, .kern:7,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true
        ]
        line = CTLineCreateWithAttributedString(NSAttributedString(string:word,attributes:attributes))
        width = max(1,CTLineGetTypographicBounds(line,nil,nil,nil))
        height = max(1,CTFontGetCapHeight(font))
    }
    func paint(_ g:CGContext,_ x:Double,_ y:Double,_ w:Double,_ h:Double,
               _ ink:CGColor,_ stroke:Double,_ outline:Bool=false) {
        g.saveGState()
        g.translateBy(x:x,y:y)
        g.scaleBy(x:w/width,y:h/height)
        g.textMatrix = .identity
        g.textPosition = CGPoint(x:-width/2,y:-height/2)
        g.setTextDrawingMode(outline ? .stroke:.fillStroke)
        g.setLineWidth(stroke)
        g.setLineJoin(.bevel)
        g.setFillColor(ink)
        g.setStrokeColor(ink)
        CTLineDraw(line,g)
        g.restoreGState()
    }
}

extension VJFrame {
    func wall(_ id:Int,_ beat:Double,_ kick:Double,headline:String,caption:Bool=false) {
        if id>=22 {prints(id,beat,kick);return}
        if id>=19 {spatial(id,beat,kick);return}
        g.saveGState()
        defer {g.restoreGState()}
        g.setBlendMode(.normal)
        g.setFillColor(WallInk.ink)
        g.fill(CGRect(x:-width/2,y:-height/2,width:width,height:height))
        switch id {
        case 13:billboard(beat,kick,headline,caption)
        case 14:driver(beat,kick)
        case 15:quicksilver(beat,kick)
        case 16:bloom(beat,kick)
        case 17:vanishingPoint(beat,kick)
        case 18:blackbox(beat,kick)
        default:break
        }
    }

    // A split mechanical sign. Give the live lyric renderer the entire
    // centre panel whenever a timed line is active.
    private func billboard(_ beat:Double,_ kick:Double,_ headline:String,_ caption:Bool) {
        let run=BillboardRun.word(headline,beat)
        let phase=beat.truncatingRemainder(dividingBy:4)
        let fall=exp(-phase*4.8)
        let shift=sin(beat*pi/4+t*0.27)
        let w=width*(0.86+0.055*low+0.035*kick)
        let h=height*(0.39+0.045*mid+0.025*kick)
        let angle=0.043*sin(beat*pi/8)+0.011*shift
        g.rotate(by:angle)
        let pitch=h*0.62+16
        for sign in [-1.0,1.0] {
            let y=sign*(h*0.62+pitch/2)
            let offset=sign*width*(0.16*shift+0.27*fall)
            g.saveGState()
            g.clip(to:CGRect(x:-width*0.6,y:y-pitch*0.48,width:width*1.2,height:pitch*0.96))
            run.paint(g,offset,y,w*1.10,pitch*0.93,WallInk.red,3.4+1.4*high,true)
            run.paint(g,offset-sign*8,y+sign*4,w*1.10,pitch*0.93,WallInk.paper,0.85,true)
            g.restoreGState()
        }
        guard !caption else {return}
        let panel=CGRect(x:-width*0.61,y:-h*0.57,width:width*1.22,height:h*1.14)
        g.setFillColor(WallInk.red)
        g.fill(panel)
        let offset=(2+kick*11)*cos(beat*pi/2)
        // Separate throws for each physical strip, with short travel at the
        // start of a four-beat group. There is always a readable foreground.
        for n in 0..<3 {
            let lane=Double(n)-1
            let x=lane*width*(0.086*fall+0.009*mid*shift)+offset
            let y=panel.minY+Double(n)*panel.height/3
            g.saveGState()
            g.clip(to:CGRect(x:panel.minX,y:y,width:panel.width,height:panel.height/3-1.1))
            run.paint(g,x+6, -6,w,h,WallInk.ink,5)
            run.paint(g,x,0,w,h,WallInk.paper,4)
            g.restoreGState()
        }
    }

    // Roll the cone surround, diaphragm and dust cap at different depths.
    // Bass physically changes the excursion of the inner corrugations.
    private func driver(_ beat:Double,_ kick:Double) {
        let phase=t*0.37+beat*0.13
        let throwDepth=0.065*low+0.11*kick
        let radius=min(height*0.53,width*0.37)*(1+throwDepth)
        g.translateBy(x:width*0.079*sin(beat*pi/12),y:height*0.045*cos(phase))
        g.rotate(by:0.16*cos(phase))
        g.scaleBy(x:0.86+0.12*sin(phase*0.47),y:1)
        func circle(_ r:Double,_ shade:CGColor,_ thickness:Double=0) {
            let d=radius*r
            let box=CGRect(x:-d,y:-d,width:d*2,height:d*2)
            if thickness>0 {
                g.setStrokeColor(shade);g.setLineWidth(thickness);g.strokeEllipse(in:box)
            } else {g.setFillColor(shade);g.fillEllipse(in:box)}
        }
        func sector(_ r:Double,_ w:Double,_ a:Double,_ span:Double,_ shade:CGColor) {
            g.beginPath()
            g.addArc(center:.zero,radius:r*radius,startAngle:a,endAngle:a+span,clockwise:false)
            g.setLineWidth(radius*w);g.setStrokeColor(shade);g.strokePath()
        }
        g.setLineCap(.butt)
        for side in [-1.0,1.0] {
            let y=radius*0.19*sin(phase)*side
            g.setFillColor(WallInk.ochre)
            let length=max(0,width*0.76-radius*0.64)
            g.fill(CGRect(x:side<0 ? -width*0.76:radius*0.64,y:y-3,width:length,height:6))
            g.setFillColor(WallInk.orange)
            g.fill(CGRect(x:side<0 ? -width*0.76:radius*0.64,y:y-1,width:length,height:2))
        }
        circle(1.09,WallInk.ink)
        circle(1.04,WallInk.ochre,2.8)
        circle(0.975,WallInk.orange,13)
        circle(0.922,WallInk.peach,1.6)
        for n in 0..<12 {
            let a=Double(n)*pi/6+phase
            sector(1.025,0.050,a,0.28+0.095*mid,WallInk.orange)
            sector(0.865,0.095,a-1.4*phase,0.49,n%3==0 ? WallInk.orange:WallInk.ember)
            sector(0.846,0.008,a-1.4*phase,0.42,WallInk.peach)
        }
        circle(0.78,WallInk.orange)
        let center=CGPoint(x:radius*0.14*cos(phase),y:radius*0.08*sin(t*0.52))
        for n in 0..<19 {
            let z=Double(n)/19
            let radial=radius*(0.77-z*0.47+throwDepth*z*(0.75+0.25*z))
            let focus=CGPoint(x:center.x*z,y:center.y*z)
            let ring=CGRect(x:focus.x-radial,y:focus.y-radial,width:2*radial,height:2*radial)
            let beam=0.5+0.5*cos(z*11.5-beat*pi/2)
            g.setStrokeColor((n%5==2 ? WallInk.ochre:WallInk.ink))
            let gap=radius*(0.47-throwDepth*(0.75+0.5*z))/19
            g.setLineWidth((0.35+beam*0.53)*gap);g.strokeEllipse(in:ring)
        }
        g.translateBy(x:center.x,y:center.y)
        circle(0.34+throwDepth,WallInk.ink)
        circle(0.31+throwDepth,WallInk.ochre,4)
        for n in 0..<4 {
            let a=Double(n)*pi/2-phase
            sector(0.255+throwDepth,0.048,a,0.92+0.48*low,WallInk.orange)
            sector(0.208+throwDepth,0.008,a+0.23,1.05,WallInk.peach)
        }
        circle(0.16+throwDepth,WallInk.ember,2.5)
    }

    // Project a folded, rippling sheet. The mirrored seam remains fixed
    // while the normal of the surface moves through a strip of reflected light.
    private func quicksilver(_ beat:Double,_ kick:Double) {
        // The left and right wave fronts are exact reflections. Compute and
        // shade the moving surface once, then project both halves from it.
        // Bound the work on Retina and 4K screens independently of the GPU.
        let half=width/2
        let target=CGRect(x:0,y:-height/2,width:half,height:height)
        let w=Int(clamp(hypot(g.ctm.a,g.ctm.b)*half,96,640).rounded(.up))
        let h=Int(clamp(Double(w)*height/half,54,800).rounded(.up))
        let format=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let tile=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                 space:WallInk.rgb,bitmapInfo:format) else {
            for side in [1.0,-1.0] {
                g.saveGState();g.scaleBy(x:side,y:1)
                foldedSurface(g,beat,kick)
                g.restoreGState()
            }
            return
        }
        tile.translateBy(x:0,y:Double(h)/2)
        tile.scaleBy(x:Double(w)/half,y:Double(h)/height)
        tile.setFillColor(WallInk.ink)
        tile.fill(target)
        foldedSurface(tile,beat,kick)
        guard let image=tile.makeImage() else {return}
        g.interpolationQuality = .low
        g.draw(image,in:target)
        g.scaleBy(x:-1,y:1)
        g.draw(image,in:target)
    }

    private func foldedSurface(_ g:CGContext,_ beat:Double,_ kick:Double) {
        let colors=WallInk.mercury
        let phase=t*0.72+beat*0.19
        let drift=0.15*sin(beat*pi/4)
        let size=height*(0.86+0.12*low+0.08*kick)
        let steps=84
        var front=[CGPoint](repeating:.zero,count:steps+1)
        var back=front
        func edge(_ v:Double,_ points:inout [CGPoint]) {
            let ripple=phase+2.6*v
            let band=0.17*v+0.068*sin(3.7*v+phase*0.7)
            for j in 0...steps {
                let distance=Double(j)/Double(steps)*1.36
                let u=hypot(distance,0.04)-0.04
                let s=sin(pi*u)
                let theta=6.15*u+drift+sin(3.8*u+phase)*0.52
                let fold=sin(theta+v*(1.25+0.42*mid)+0.8*sin(phase*0.75))
                let trough=0.17*cos(theta+0.72*sin(ripple))
                let shear=0.17*sin(6*u+ripple)*s
                let x=width*0.51*(distance+shear+0.065*fold*sin(u*8))
                let y=size*(band+trough+0.18*fold+0.06*cos(ripple+u*10))
                points[j]=CGPoint(x:x,y:y)
            }
        }
        edge(-1,&front)
        for n in colors.indices {
            let q=Double(n+1)/Double(colors.count)
            let v=2*q-1+sin(q*2*pi)*0.052*sin(beat*pi/4)
            edge(v,&back)
            let strip=CGMutablePath()
            strip.move(to:front[0])
            for i in 1...steps {strip.addLine(to:front[i])}
            for p in back.reversed() {strip.addLine(to:p)}
            strip.closeSubpath()
            g.setFillColor(colors[n]);g.addPath(strip)
            g.fillPath()
            // Overlap adjacent strips slightly. Two antialiased edges sharing
            // the same pixel would otherwise expose the dark backdrop.
            for i in front.indices {
                front[i]=CGPoint(x:0.84*back[i].x+0.16*front[i].x,
                                 y:0.84*back[i].y+0.16*front[i].y)
            }
        }
    }

    // A ring of broad hinged leaves. Their front edge rolls toward the
    // audience while the aperture opens on the downbeat.
    private func bloom(_ beat:Double,_ kick:Double) {
        let turn=beat*0.19+t*0.16
        let aperture=0.5+0.5*cos(beat*pi/4+t*0.37)
        let core=86+94*aperture+38*kick
        let reach=height*(0.46+0.074*low+0.05*kick)
        let tilt=0.38*sin(t*0.51)
        let ct=cos(tilt),st=sin(tilt)
        g.translateBy(x:0.063*width*sin(beat*0.23),y:height*0.028*cos(turn))
        let petals=9
        func point(_ i:Int,_ u:Double,_ edge:Double) -> CGPoint {
            let a=Double(i)*2*pi/Double(petals)+turn
            let arc=sin(u*pi)
            let angle=a+u*(0.79+0.25*mid)-0.15*arc
            let wave=cos(3*a-turn*4.2+u*2)
            let base=core+(reach-core)*u
            let offset=edge*(0.15+0.133*arc)*base
            let rim=sin(pi*(edge+1.15)/2.15)*0.062*reach*u*u*u*u
            let r=base+arc*22*wave-edge*14*arc+rim
            let x=r*cos(angle)-offset*sin(angle)
            let y=r*sin(angle)+offset*cos(angle)
            let rise=sin(beat*pi/4-3.75*u)
            let z=rise*69+arc*(71+19*wave)+offset*0.31
            let scale=1250/(1250-z*ct-y*st)
            return CGPoint(x:x*scale,y:(y*ct-z*st)*scale)
        }
        func petal(_ i:Int,_ lo:Double,_ hi:Double,_ ink:CGColor) {
            g.beginPath()
            g.move(to:point(i,0,lo))
            for k in 1...28 {g.addLine(to:point(i,Double(k)/28,lo))}
            // Continue the same curved lip across all four shades.
            for j in 1...9 {
                let edge=lo+(hi-lo)*Double(j)/9
                g.addLine(to:point(i,1,edge))
            }
            for k in (0..<28).reversed() {g.addLine(to:point(i,Double(k)/28,hi))}
            g.closePath();g.setFillColor(ink);g.fillPath()
        }
        for i in 0..<petals {
            petal(i,-1.15,-0.78,WallInk.steel)
            petal(i,-0.80,-0.46,WallInk.silver)
            petal(i,-0.49,0.87,WallInk.bone)
            petal(i,0.46,1,WallInk.white)
        }
    }

    // Receding frames travel on a smoothly banked rail. The beam ends move
    // on two different pan clocks, so their crossing point never stays put.
    private func vanishingPoint(_ beat:Double,_ kick:Double) {
        let drive=0.76*beat+t*0.46
        let advance=drive-floor(drive)
        let drift=beat*0.17+cross*0.38
        let dx=width*0.117*sin(drift),dy=height*0.125*cos(drift*0.67)
        let aperture=0.21*sin(beat*pi/8)
        let reach=hypot(width,height)*0.69
        let frames=21
        for i in 0..<frames {
            let q=(Double(i)+advance)/Double(frames)
            let size=32*exp(log(reach/32)*q)
            let lean=(1-q)*aperture+0.072*sin(t*0.7+q*5)
            let ca=cos(lean),sa=sin(lean)
            let x=dx*(1-q)+0.10*size*sin(5*q+t)
            let y=dy*(1-q)+0.08*size*cos(6*q+t)
            let yaw=0.092*cos(q*6+drift)
            let halfH=size*(0.57+0.025*low+0.021*kick)
            func corner(_ h:Double,_ v:Double) -> CGPoint {
                let scale=1/(1-yaw*h+0.045*v)
                return CGPoint(x:x+(size*h*ca-halfH*v*sa)*scale,
                               y:y+(size*h*sa+halfH*v*ca)*scale)
            }
            g.beginPath()
            g.move(to:corner(-1,-1))
            g.addLine(to:corner(1,-1));g.addLine(to:corner(1,1));g.addLine(to:corner(-1,1))
            g.closePath()
            guard let path=g.path else {continue}
            let pass=0.5+0.5*cos(2*pi*(q*2-beat*0.24))
            let lit=pass*pass*pass
            let opacity=clamp(q*6)
            let thick=max(1,size*(0.027+lit*0.024))
            g.setAlpha(0.24*opacity);g.setStrokeColor(WallInk.royal)
            g.setLineWidth(2.15*thick);g.strokePath()
            g.setAlpha(0.98*opacity)
            g.addPath(path);g.setLineWidth(thick);g.strokePath()
            g.setAlpha((0.22+0.74*lit)*opacity)
            g.setStrokeColor(WallInk.sky)
            g.addPath(path);g.setLineWidth(max(0.6,thick*0.28));g.strokePath()
        }
        for side in [-1.0,1.0] {
            for lane in 0...1 {
                let sign=lane==0 ? 1.0:-1.0
                let phase=beat*pi/4+side*1.07+sign*0.91
                let start=CGPoint(x:dx+side*96,y:dy+sign*54)
                let end=CGPoint(x:-side*width*(0.55+0.33*mid),y:height*(0.87*sin(phase)+sign*0.22))
                let length=max(1,hypot(end.x-start.x,end.y-start.y))
                let px=(end.y-start.y)/length,py=(start.x-end.x)/length
                let opening=12+high*22+kick*36
                for (scale,opacity) in [(3.3,0.045),(2.15,0.09),(1.26,0.16),(0.68,0.26),(0.27,0.74)] {
                    let r=scale*opening
                    g.beginPath();g.move(to:start)
                    g.addLine(to:CGPoint(x:end.x-r*px,y:end.y-r*py))
                    g.addLine(to:CGPoint(x:end.x+r*px,y:end.y+r*py));g.closePath()
                    g.setAlpha(opacity);g.setFillColor(WallInk.white);g.fillPath()
                }
            }
        }
    }

    // A stack of solid dark slabs. A moving red slit is exposed only when
    // its neighbours separate. The faces are sorted before drawing the cap.
    private func blackbox(_ beat:Double,_ kick:Double) {
        let turn=beat*0.15+t*0.28
        let twist=0.43*sin(beat*pi/8)
        let elevation=0.33+0.16*cos(turn*0.64)
        let ca=cos(elevation),sa=sin(elevation)
        let focal=1400.0
        let lift=0.5+0.5*cos(beat*pi/4)
        let spacing=54+12*lift+14*kick
        let half=194+31*low
        let scarlet=color(0xff1608).cgColor
        let ruby=color(0x7f0504).cgColor
        let ash=color(0x190406).cgColor
        let ink=color(0x030103).cgColor
        g.rotate(by:0.12*sin(t*0.38))
        g.setFillColor(ruby)
        for j in -1...1 {
            g.fill(CGRect(x:-width*0.61,y:Double(j)*spacing*0.72,width:width*1.22,height:j==0 ? 2.4:0.9))
        }
        for n in -3...3 {
            let q=Double(n)/3
            let y=Double(n)*spacing
            let a=turn+twist*q+0.064*mid*sin(4*q+beat*pi/2)
            let c=cos(a),s=sin(a)
            let shift=sin(t+q*2.6)*(18+34*lift)
            func point(_ x:Double,_ z:Double,_ dy:Double) -> CGPoint {
                let px=shift+half*(c*x+s*z)
                let depth=half*(z*c-x*s)
                let k=focal/(focal-depth*ca-(y+dy)*sa)
                return CGPoint(x:k*px,y:k*((y+dy)*ca-depth*sa))
            }
            func face(_ a:CGPoint,_ b:CGPoint,_ c:CGPoint,_ d:CGPoint,_ fill:CGColor) {
                g.beginPath();g.move(to:a);g.addLine(to:b);g.addLine(to:c);g.addLine(to:d)
                g.closePath();g.setFillColor(fill);g.fillPath()
            }
            let eyeX = -focal*ca*s-shift*c, eyeZ=focal*ca*c-shift*s
            let cornerX = eyeX>0 ? 1.0:-1.0
            let cornerZ = eyeZ>0 ? 1.0:-1.0
            let floor = -23.0, top=23.0
            let flare = max(0,cos(beat*pi/2-q*pi))
            for edge in 0...1 {
                if abs(edge==0 ? eyeZ:eyeX)<=half {continue}
                func end(_ n:Double,_ h:Double)->CGPoint {
                    edge==0 ? point(n*cornerX,cornerZ,h):point(cornerX,n*cornerZ,h)
                }
                face(end(1,floor),end(-1,floor),end(-1,top),end(1,top),edge==0 ? ash:ink)
                let light=3+7*flare+3*high
                face(end(1,top-light),end(-1,top-light),end(-1,top),end(1,top),scarlet)
                face(end(1,floor),end(-1,floor),end(-1,floor+1),end(1,floor+1),ruby)
            }
            let corners=[point(-1,-1,top),point(1,-1,top),point(1,1,top),point(-1,1,top)]
            face(corners[0],corners[1],corners[2],corners[3],n==3 ? ink:ruby)
            g.beginPath();g.addLines(between:corners);g.closePath()
            g.setLineWidth(2.5+flare*2.2);g.setStrokeColor(scarlet);g.strokePath()
            if n==3 {
                for r in [0.94,0.87,0.79] {
                    g.beginPath();g.move(to:point(-r,-r,top))
                    g.addLine(to:point(r,-r,top));g.addLine(to:point(r,r,top))
                    g.addLine(to:point(-r,r,top));g.closePath()
                    g.setLineWidth(r==0.94 ? 2.7:1.5);g.strokePath()
                }
            }
        }
    }
}
