import AppKit

extension VJFrame {
    func field(_ scene:Int,_ beat:Double,_ kick:Double) {
        g.saveGState()
        defer {g.restoreGState()}
        let paper:Int
        switch scene {
        case 9:paper=0x100810
        case 10:paper=0x200c24
        case 11:paper=0x081417
        default:paper=0xe7dfc9
        }
        g.setFillColor(color(paper).cgColor)
        g.fill(CGRect(x:-width/2,y:-height/2,width:width,height:height))
        switch scene {
        case 9:afterimage(beat,kick)
        case 10:vernier(beat,kick)
        case 11:trefoil(beat,kick)
        case 12:starling(beat,kick)
        default:break
        }
    }

    // Integrate the Lorenz system once. Reproject the same orbit each frame
    // so scrubbing a track moves the light trails backwards along the curves.
    private static let orbit:[SIMD3<Double>] = {
        var p=SIMD3<Double>(1,1,1)
        func flow(_ v:SIMD3<Double>)->SIMD3<Double> {
            SIMD3(10*(v.y-v.x),v.x*(28-v.z)-v.y,v.x*v.y-v.z*(8/3))
        }
        var points=[SIMD3<Double>]()
        let warmup=7800
        for i in 0..<(warmup+44*80*3) {
            p+=0.004*flow(p+0.002*flow(p))
            if i>=warmup && i%3==0 { points.append(p) }
        }
        return points
    }()
    private func afterimage(_ beat:Double,_ kick:Double){
        let a=0.77+0.42*sin(beat*0.112),b=0.28*cos(t*0.4)+0.12
        let ca=cos(a),sa=sin(a),cb=cos(b),sb=sin(b)
        let scale=12.1+low+kick
        g.rotate(by:0.24*sin(beat*0.08)+0.14)
        let copper=color(0xfa552e).cgColor,ivory=color(0xffdda1).cgColor
        g.setLineJoin(.bevel)
        var last=CGPoint.zero
        for j in 0..<44 {
            let trace=CGMutablePath()
            if j>0 {trace.move(to:last)}
            for i in 0..<80 {
                let p=Self.orbit[j*80+i]
                let x=p.x*ca+p.y*sa,z=p.y*ca-p.x*sa
                let zoom=scale*152/(152-z)
                last=CGPoint(x:x*zoom*1.25,y:((p.z-24)*cb+z*sb)*zoom)
                if j==0 && i==0 {trace.move(to:last)} else {trace.addLine(to:last)}
            }
            let w=Double(j)*2*Double.pi/10-beat*Double.pi/2
            let fire=pow(0.5+0.5*cos(w),10)
            if fire>0.22 {
                g.setStrokeColor(copper);g.setAlpha(0.24+0.15*fire)
                g.setLineWidth(2.1+fire*(3+mid));g.addPath(trace);g.strokePath()
            }
            g.setStrokeColor(ivory);g.setAlpha(0.41+0.57*fire)
            g.setLineWidth(1.05+fire*(1+high));g.addPath(trace);g.strokePath()
        }
    }

    // Two nearly coincident sets of contours print in separate inks.
    // The lens reverses the displacement of both plates.
    private func vernier(_ beat:Double,_ kick:Double){
        let reach=hypot(width,height)*0.52
        let radius=242+30*low+18*kick
        let x=126*sin(beat*0.14),y=54*cos(beat*0.23)
        let lens=CGRect(x:x-radius,y:y-radius,width:2*radius,height:2*radius)
        g.rotate(by:0.39*sin(t*0.23)+0.53)
        let inks=[color(0xf95634).cgColor,color(0x73c3ac).cgColor]
        for pass in 0...1 {
            g.saveGState()
            if pass==1 {
                g.addEllipse(in:lens);g.clip()
                g.setFillColor(color(0x190f26).cgColor);g.fill(lens)
                g.translateBy(x:x,y:y);g.rotate(by:0.94+0.33*sin(beat*0.17));g.translateBy(x:-x,y:-y)
            }
            let extent=pass==1 ? radius+max(abs(x),abs(y))+60:reach
            for plate in 0...1 {
                let k=plate==0 ? -1.0:1.0
                let spacing=17.0+k*0.43
                let n=Int((extent+135)/spacing)
                let path=CGMutablePath()
                var edge=[CGPoint](repeating:.zero,count:49)
                for i in -n...n {
                    let row=Double(i)*spacing
                    let shear=k*(0.09*sin(t*0.7)+0.06)
                    let phase=beat*0.21+row*0.004+k*0.29
                    for j in 0...48 {
                        let u=extent*(Double(j)/24-1)
                        let warp=sin(u*0.008+phase)*(66+14*mid)
                        let ripple=cos(u*0.012-row*0.007-beat*0.16+k*0.7)*(28+8*kick)
                        let p=CGPoint(x:u,y:row+warp+ripple+u*shear)
                        if j==0 {path.move(to:p)} else {path.addLine(to:p)}
                        edge[j]=CGPoint(x:u,y:p.y+6+high)
                    }
                    for p in edge.reversed(){path.addLine(to:p)}
                    path.closeSubpath()
                }
                g.setAlpha(plate==0 ? 1:0.77)
                g.addPath(path);g.setFillColor(inks[plate]);g.fillPath()
            }
            g.restoreGState()
        }
    }

    // Project each rib perpendicular to the knot tangent. Depth sorting the
    // opaque sections makes over/under crossings follow the rotation.
    private func trefoil(_ beat:Double,_ kick:Double){
        let a=0.87*sin(t*0.37),b=0.49*sin(beat*0.18)
        let ca=cos(a),sa=sin(a),cb=cos(b),sb=sin(b)
        func knot(_ u:Double)->SIMD3<Double> {
            let x=sin(u)+2*sin(2*u),y=cos(u)-2*cos(2*u),z=sin(3*u)*1.22
            let h=y*ca-z*sa,d=y*sa+z*ca
            return SIMD3(x*cb-d*sb,h,x*sb+d*cb)
        }
        let dark=color(0x081417).cgColor, acid=color(0xd6f750).cgColor,ice=color(0x8ae3be).cgColor
        g.rotate(by:beat*0.074)
        let count=190
        var slices=[(Double,SIMD3<Double>)]()
        slices.reserveCapacity(count)
        for i in 0..<count {
            let u=(Double(i)+beat*2)*2*Double.pi/Double(count)
            slices.append((u,knot(u)))
        }
        slices.sort{$0.1.z<$1.1.z}
        for (u,p) in slices {
            let v=knot(u+0.001)-p
            let depth=12-p.z,zoom=1060/depth
            let fire=pow(0.5+0.5*sin(5*u-beat*Double.pi/2),5)
            let r=zoom*(0.47+0.10*low+fire*(0.19+0.18*kick))
            let dx=v.x+p.x*v.z/depth,dy=v.y+p.y*v.z/depth
            let tilt=abs(v.z)/sqrt(dx*dx+dy*dy+v.z*v.z)
            let ring=CGRect(x:-r,y:-r*tilt,width:r*2,height:2*r*tilt)
            g.saveGState()
            g.translateBy(x:p.x*zoom,y:p.y*zoom)
            g.rotate(by:atan2(-dx,dy))
            g.setFillColor(dark);g.fillEllipse(in:ring)
            g.setStrokeColor(fire>0.35 ? acid:ice)
            g.setLineWidth(1.05+fire*(1.7+high))
            g.setAlpha(0.62+0.11*p.z+fire*0.22)
            g.strokeEllipse(in:ring)
            g.restoreGState()
        }
    }

    // Advection through two travelling bends. Each bird has a stable lane,
    // wing phase and depth so the flock can turn without particle flicker.
    private func starling(_ beat:Double,_ kick:Double){
        let r=152+22*low+15*kick
        let cx=230*cos(beat*0.093),cy=62*sin(beat*0.15)
        g.setFillColor(color(0xe4381d).cgColor)
        g.fillEllipse(in:CGRect(x:cx-r,y:cy-r,width:2*r,height:2*r))
        let span=width+360
        for layer in 0..<3 {
            let z=Double(layer)
            let flock=CGMutablePath()
            for i in 0..<(1250 >> layer) {
                let key=Double(i+1)+z*1447
                let age=key*0.61803398875+beat*(0.046+z*0.009)
                let u=(age-floor(age)-0.5)*span
                let lane=sin(key*45.32)*cos(key*6.229)+0.36*sin(key*23.17)
                let a=u*0.0058-beat*0.32+lane*0.41
                let b=u*0.011+beat*0.24+z*0.4
                let depth=(106+68*cos(b)+42*mid)*lane
                let x=u+depth*0.52*sin(a*1.6)
                let y=144*sin(a)+54*cos(b)+depth*(1+0.26*kick)
                let slope=0.72*cos(a)-0.55*sin(b)
                let len=(2.7+1.4*cos(key*5.42))*(1+z*z*0.47)
                let wing=len*(0.4+0.6*sin(key*2.84+beat*8+high))
                flock.move(to:CGPoint(x:x-len,y:y-slope*len+wing))
                flock.addLine(to:CGPoint(x:x+len,y:y+slope*len))
                flock.addLine(to:CGPoint(x:x-len,y:y-slope*len-wing))
                flock.addLine(to:CGPoint(x:x,y:y))
                flock.closeSubpath()
            }
            g.setFillColor(color(0x131617).cgColor);g.setAlpha(0.68+z*0.16)
            g.addPath(flock);g.fillPath()
        }
    }
}
