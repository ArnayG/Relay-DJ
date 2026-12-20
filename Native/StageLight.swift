import AppKit

extension VJFrame {
    // Alternate wide mirrored fans with expanding wavefronts. Floor the
    // motion at the bar rate so it reads from the back of a room.
    func lighting(scene:Int,count:Double,kick:Double) {
        g.saveGState();defer{g.restoreGState()}
        g.setBlendMode(.plusLighter)
        let beams=StageBeams(g)
        defer {beams?.finish(g)}
        let palette=[0x44ccff,0xff5b23,0x44fff8,0xffb03b,0xef276d,0x68ffae,0x449aff,0xfb418e,0xff4351,0x57eaff,0xfe52bc,0x9c69ff]
        let hue=color(palette[(scene-1)%palette.count])
        let span=sin(count*pi/16+Double(scene))
        let spread=0.43+0.42*sin(count*pi/8)+0.15*mid
        let drive=0.12+low*0.37+high*0.21+kick*0.3
        if span<0.4 {
            g.saveGState()
            let intensity=clamp((0.4-span)*2)*drive
            if beams==nil {g.setAlpha(intensity)}
            for i in 0..<7 {
                let p=(Double(i)+count*0.78).truncatingRemainder(dividingBy:7)/7
                let r=64+p*p*width*0.64
                let strength=sin(pi*p)
                let h=r*(0.45+0.45*abs(cos(t*0.4+p*2)))
                let oval=R(x:-r,y:-h,width:2*r,height:2*h)
                for (thick,alpha) in [(23.0,0.05),(6.0,0.18),(1.4,0.76)] {
                    if let beams {
                        beams.pen(hue,alpha*strength*intensity,thick*(1+kick))
                        beams.oval(r,h)
                        continue
                    }
                    g.setStrokeColor(hue.withAlphaComponent(alpha*strength).cgColor)
                    g.setLineWidth(thick*(1+kick));g.strokeEllipse(in:oval)
                }
            }
            g.restoreGState()
        }
        if span > -0.4 {
            let strength=clamp((span+0.4)*2)*drive
            if beams==nil {g.setAlpha(strength)}
            for side in [-1.0,1.0] {
                let start=CGPoint(x:side*(34+70*spread),y:-35+45*sin(t*0.6))
                for i in 0..<15 {
                    let f=Double(i)/14-0.5
                    let az=f*(0.46+1.55*spread)+0.5*cos(t*0.66)+kick*f*0.24
                    let end=CGPoint(x:start.x+side*width*cos(az),y:start.y+width*sin(az))
                    let intensity=0.6+0.4*cos(f*19+t*3)
                    for (weight,alpha) in [(21.0,0.06),(4.0,0.25),(1.15,0.84)] {
                        if let beams {
                            beams.pen(hue,alpha*intensity*strength,weight)
                            beams.trace(start,end)
                            continue
                        }
                        g.setLineWidth(weight);g.setStrokeColor(hue.withAlphaComponent(alpha*intensity).cgColor)
                        g.move(to:start);g.addLine(to:end);g.strokePath()
                    }
                }
            }
        }
    }
}
