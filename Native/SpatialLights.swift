import AppKit

// Keep the few continuous light profiles resident across frames and across decks.
private enum SpatialInk {
    static let rgb = CGColorSpaceCreateDeviceRGB()
    static let gray = CGColorSpaceCreateDeviceGray()
    static let cold = [0x030e27,0x002665,0x0064d8,0x19baff,0xa1faff,0xffffff].map{color($0).cgColor}
    static let hot = [0x2d070d,0xa01605,0xf23a04,0xff740e,0xffd294,0xffffff].map{color($0).cgColor}
    static func ramp(_ stops: [(CGFloat, Int, CGFloat)]) -> CGGradient {
        let colors = stops.map { color($0.1).cgColor.copy(alpha: $0.2)! }
        return CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: stops.map { $0.0 })!
    }
    static let aperture = ramp([(0,0x000007,1), (0.3,0x000007,1), (0.58,0x010b26,0.71),
                                (0.82,0x0350b0,0.18), (1,0x1b35ca,0)])
    static let enamel = ramp([(0,0x6a7401,1), (0.29,0xc1d302,1), (0.47,0xf5ff20,1),
                              (0.53,0xfbff87,1), (0.57,0xf4ff00,1), (1,0xa5b300,1)])
    static let graphite = ramp([(0,0x090a09,1), (0.36,0x12120e,1), (0.49,0x3d4036,1),
                                (0.51,0x65685d,1), (0.54,0x262823,1), (0.69,0x101110,1), (1,0x040505,1)])
    static let fog = ramp([(0,0xffffff,0.53), (0.18,0xffffff,0.26), (0.56,0xffffff,0.085),
                           (1,0xffffff,0)])
    static let lamp = ramp([(0,0xffffff,1), (0.23,0xffffff,1), (0.26,0xffffff,0.9),
                            (0.32,0xffffff,0.32), (0.52,0xffffff,0.085), (1,0xffffff,0)])
}

private struct CoilSection {
    let x,y,dx,dy,camber,light:Double
    func point(_ u:Double,_ flare:Double=0) -> CGPoint {
        let v = u + camber*max(0,1-u*u) + flare*light
        return CGPoint(x:x+dx*v,y:y+dy*v)
    }
}

private struct MovingHead {
    let x,y,radius,facing,angle,power:Double
}

extension VJFrame {
    func spatial(_ scene:Int,_ beat:Double,_ kick:Double) {
        g.saveGState()
        defer { g.restoreGState() }
        g.setBlendMode(.normal)
        g.setFillColor(color(scene == 19 ? 0x000612 : 0x020303).cgColor)
        g.fill(CGRect(x:-width/2,y:-height/2,width:width,height:height))
        switch scene {
        case 19: slipstream(beat, kick)
        case 20: louver(beat, kick)
        case 21: followspot(beat, kick)
        default: break
        }
    }

    // The camera moves inside a bent tube. Logarithmic depth samples give the
    // outer wall enough resolution as it sweeps past the edge of the lens.
    private func slipstream(_ beat:Double,_ kick:Double) {
        let reach = hypot(width,height)*0.88
        let throat = 32 + 14*low + 13*kick
        let perspective = log(reach/throat)
        let turn = 0.19*beat + 0.41*t
        let flight = beat*pi/2 + t*0.24
        let cx = width*0.105*sin(0.34*t + cross*1.2)
        let cy = height*0.116*cos(beat*0.19 + t*0.21)
        let count = 112
        var sections = [CoilSection]()
        sections.reserveCapacity(count+1)
        func skin(_ left:Double,_ right:Double,_ ink:CGColor,_ flare:Double=0) {
            g.beginPath()
            g.move(to:sections[0].point(left))
            for j in 1...count { g.addLine(to:sections[j].point(left)) }
            for j in stride(from:count, through:0, by:-1) { g.addLine(to:sections[j].point(right,flare)) }
            g.closePath()
            g.setFillColor(ink)
            g.fillPath()
        }
        for blade in 0..<6 {
            sections.removeAll(keepingCapacity:true)
            let lane = Double(blade)*pi/3
            let inks = blade == 1 || blade == 4 ? SpatialInk.hot : SpatialInk.cold
            let runner = beat*0.24 + Double(blade%3)/3
            for j in 0...count {
                let u = Double(j)/Double(count), z = 1-u
                let wave = 10*z + flight
                let radius = throat * exp(perspective*u) * (1 + 0.085*sin(wave)*(0.55+low))
                let warp = sin(5*z+t*0.65+lane*2) * 0.13
                let a = lane + turn + 2.7*z + 6.5*z*z + warp + 0.15*mid*cos(wave)
                let c = cos(a), s = sin(a)
                let bank = 1.08*sin(lane + 8*z + beat*0.69)
                let radial = (0.13 + 0.07*low)*sin(bank)
                let tangent = (0.28 + 0.065*mid)*cos(bank)
                let bend = radius*0.23*sin(u*5.4+t*0.49)
                let x = cx*z + bend + radius*c
                let y = cy*z + radius*(s*0.91 + 0.135*cos(u*5.1+beat*0.17))
                let shine = max(0,cos((u-runner)*2*pi))
                let streak = shine*shine*shine
                let curve = 0.36*cos(bank*1.6+u*7.3+lane+t*0.71)
                sections.append(CoilSection(x:x,y:y,dx:radius*(radial*c-tangent*s),
                                            dy:radius*(radial*s+tangent*c)*0.91,
                                            camber:curve,light:streak*streak))
            }
            // Adjacent facets minimize overdraw. Rolling highlights follow
            // the changing surface normal and taper at both ends.
            skin(-1.04,-0.91,inks[0])
            skin(-0.93,-0.60,inks[3])
            skin(-0.61,-0.04,inks[2])
            skin(-0.05,0.46,inks[1])
            skin(0.45,1.04,inks[0])
            skin(-0.88,-0.81,inks[4],0.27)
            skin(-0.86,-0.84,inks[5],0.18)
            skin(0.74,0.81,inks[2],0.025)
            skin(1.21,1.23+0.021*high,inks[3])
        }
        let center = CGPoint(x:cx,y:cy)
        g.drawRadialGradient(SpatialInk.aperture,startCenter:center,startRadius:0,
                             endCenter:center,endRadius:throat*3.25,options:[])
    }

    // Two banks of hinged metal blades. Each blade is a solid with two faces,
    // a lip and a visible end cap, projected through the same off-axis camera.
    private func louver(_ beat:Double,_ kick:Double) {
        let reach = hypot(width,height)
        let step = reach/12.7
        let focal = reach*1.52
        let yaw = 0.38 + 0.19*sin(beat*0.126)
        let pitch = -0.16 + 0.16*cos(t*0.24)
        let ca = cos(yaw), sa = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        let graphite = color(0x13140d).cgColor, dark = color(0x030403).cgColor
        let yellow = color(0xedff08).cgColor, shade = color(0x889100).cgColor
        let glint = color(0xffffba).cgColor
        g.rotate(by:0.38+0.13*sin(t*0.33+cross))
        func quad(_ a:CGPoint,_ b:CGPoint,_ c:CGPoint,_ d:CGPoint) {
            g.beginPath()
            g.move(to:a); g.addLine(to:b); g.addLine(to:c); g.addLine(to:d)
            g.closePath()
        }
        for n in stride(from:11, through:-9, by:-1) {
            let i = Double(n)
            let x = step*(i+0.33*sin(t*0.53))
            let seam = height*0.115*sin(i*0.55 + beat*pi/8)
            let gap = 26 + 42*(1+cos(i*0.65-t)) + 58*kick
            for side in [-1.0,1.0] {
                let hinge = seam + side*gap*0.5
                let tip = hinge + side*reach*0.89
                let phase = beat*pi/5 - i*0.63 + side*1.02
                let angle = phase + (0.38+low*0.16)*sin(phase*2) + 0.28*mid*side
                let axis = yaw+angle, cosine = cos(axis), sine = sin(axis)
                let width = step*(0.468 + 0.018*low)
                let depth = step*0.052
                let cx = x*ca, cz = -x*sa + 36*cos(phase*1.2)
                func point(_ u:Double,_ v:Double,_ y:Double) -> CGPoint {
                    let px = cx + width*u*cosine + depth*v*sine
                    let pz = cz - width*u*sine + depth*v*cosine
                    let scale = focal/(focal - (y*sp+pz*cp))
                    return CGPoint(x:px*scale,y:(cp*y-sp*pz)*scale)
                }
                let eyeZ = focal*cp-cz
                let normal = (eyeZ*cosine-cx*sine)/hypot(eyeZ,cx)
                let face = normal >= 0 ? 1.0 : -1.0
                let edge = -eyeZ*sine-cx*cosine >= 0 ? 1.0 : -1.0
                let nearL = point(-1,face,hinge), nearR = point(1,face,hinge)
                let farL = point(-1,face,tip), farR = point(1,face,tip)
                let inner = point(0,face,hinge), outer = point(0,face,tip)
                let travel = 0.25*sin(i*0.42+beat*pi/4) + 0.1*high
                let start = CGPoint(x:inner.x+(outer.x-inner.x)*(travel-0.33),
                                    y:inner.y+(outer.y-inner.y)*(travel-0.33))
                let end = CGPoint(x:start.x+(outer.x-inner.x)*1.13,y:start.y+(outer.y-inner.y)*1.13)
                g.saveGState()
                quad(nearL,nearR,farR,farL)
                g.clip()
                g.drawLinearGradient(face>0 ? SpatialInk.enamel : SpatialInk.graphite,start:start,end:end,
                                     options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
                g.restoreGState()
                // The visible side and the turned-down lip exchange roles as
                // the painted face rolls out of view.
                quad(point(edge,face,hinge),point(edge,-face,hinge),point(edge,-face,tip),point(edge,face,tip))
                g.setFillColor(face>0 ? graphite : shade)
                g.fillPath()
                if (focal*sp-hinge)*side < 0 {
                    quad(nearL,nearR,point(1,-face,hinge),point(-1,-face,hinge))
                    g.setFillColor(face>0 ? shade : yellow);g.fillPath()
                }
                quad(nearL,nearR,point(1,face,hinge+side*5),point(-1,face,hinge+side*5))
                g.setFillColor(face>0 ? dark : yellow);g.fillPath()
                let ridge = edge*(0.963-0.012*high)
                quad(point(edge,face,hinge),point(ridge,face,hinge),point(ridge,face,tip),point(edge,face,tip))
                g.setFillColor(face>0 ? glint : graphite);g.fillPath()
            }
        }
    }

    private func followspot(_ beat:Double,_ kick:Double) {
        let focal = 1430.0
        let yaw = 0.48*cos(beat*0.13 + 0.6) + 0.24
        let tilt = 0.22*sin(t*0.46) + 0.19
        let cy = cos(yaw),sy = sin(yaw),ct = cos(tilt),st = sin(tilt)
        let chase = beat*pi/2
        let fan = 0.5+0.5*cos(beat*pi/8)
        let white = color(0xffffff).cgColor
        let shell = color(0x070707).cgColor
        // Haze contains only soft gradients. Keep its fill cost bounded even
        // on a Retina projector, then add the metal and lenses at full scale.
        let roll = -0.15+0.16*sin(beat*0.19)
        let w = 416
        let h = max(1,Int((Double(w)*height/width).rounded()))
        guard let air = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                  space:SpatialInk.gray,bitmapInfo:CGImageAlphaInfo.none.rawValue)
        else { return }
        let stage = CGRect(x:-width/2,y:-height/2,width:width,height:height)
        air.translateBy(x:Double(w)/2,y:Double(h)/2)
        air.scaleBy(x:Double(w)/width,y:Double(h)/height)
        air.setFillColor(gray:0.007,alpha:1)
        air.fill(stage)
        air.rotate(by:roll)
        var heads = [MovingHead]()
        heads.reserveCapacity(36)
        for row in 0..<4 {
            let r = Double(row)-1.5
            let sign = r<0 ? 1.0 : -1.0
            for column in -4...4 {
                let i = Double(column)
                let x = (i + 0.21*sign)*200
                let y = r*154 + sign*26*cos(beat*0.26)
                let z = -x*sy*ct + y*st
                let size = focal/(focal-z)
                let px = x*cy*size
                let py = (y*ct+x*sy*st)*size
                let phase = chase - i*1.05 + r*2.54
                let power = 0.5+0.5*cos(phase)
                let brightness = power*power*power
                let pan = 0.9*sin(beat*pi/4+r*1.3) - 0.19*i*fan
                let aim = sign*(0.28+0.49*fan)+0.33*cos(i*0.62+beat*0.89)
                let dx = sin(pan)*cos(aim), dy = sin(aim), dz = cos(pan)*cos(aim)
                let radius = (29+low*5+kick*3)*size
                // Perspective projection of the centerline of a widening
                // light cone from a moving head into the front of the room.
                let ray = 710+sin(phase)*82+mid*123
                let near = focal/max(290,focal-z-ray*dz)
                let vx = (px/size+ray*dx)*near-px
                let vy = (py/size+ray*dy)*near-py
                let length = hypot(vx,vy)
                let spread = (57+high*30+kick*48)*near
                let angle = atan2(vy,vx)
                let facing = clamp((dz-dx*px/focal-dy*py/focal)/sqrt(1+(px*px+py*py)/(focal*focal)),0.12,1)
                heads.append(MovingHead(x:px,y:py,radius:radius,facing:facing,angle:angle,power:brightness))
                guard brightness>0.08 else {continue}
                air.saveGState()
                air.translateBy(x:px,y:py)
                air.rotate(by:angle)
                air.setAlpha(brightness*facing)
                air.drawRadialGradient(SpatialInk.lamp,startCenter:.zero,startRadius:0,
                                       endCenter:.zero,endRadius:radius*(4.4+kick*0.85),options:[])
                if length>radius {
                    air.setAlpha(brightness*(0.75+low*0.22))
                    air.beginPath()
                    air.move(to:CGPoint(x:0,y:-radius*0.84))
                    air.addLine(to:CGPoint(x:length,y:-spread))
                    air.addLine(to:CGPoint(x:length,y:spread))
                    air.addLine(to:CGPoint(x:0,y:radius*0.84))
                    air.closePath()
                    air.clip()
                    air.drawLinearGradient(SpatialInk.fog,start:.zero,end:CGPoint(x:length,y:0),options:[])
                }
                air.restoreGState()
            }
        }
        if let haze = air.makeImage() {
            g.interpolationQuality = .low
            g.draw(haze,in:stage)
        }
        g.rotate(by:roll)
        for lamp in heads {
            let r = lamp.radius, f = lamp.facing
            let oval = CGRect(x:-r*f,y:-r,width:r*2*f,height:r*2)
            g.saveGState()
            g.translateBy(x:lamp.x,y:lamp.y)
            g.rotate(by:lamp.angle)
            g.setFillColor(shell)
            g.setAlpha(0.42*(1-lamp.power))
            g.fillEllipse(in:oval.insetBy(dx:-r*0.14,dy:-r*0.14))
            g.setStrokeColor(white)
            g.setAlpha(0.035+0.58*lamp.power)
            g.setLineWidth(r*0.055)
            g.strokeEllipse(in:oval)
            g.setAlpha(0.01+0.99*lamp.power)
            g.setFillColor(white)
            g.fillEllipse(in:oval.insetBy(dx:r*0.11*f,dy:r*0.11))
            g.restoreGState()
        }
    }
}
