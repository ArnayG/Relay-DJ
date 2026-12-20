import AppKit

extension VJFrame {
    func plot(_ scene:Int,_ beat:Double,_ kick:Double){
        let ground=color(0x08090a)
        box(R(x:-width/2,y:-height/2,width:width,height:height),ground)
        func trace(_ p:CGPath,_ ink:C,_ weight:Double){
            g.setStrokeColor(ink.cgColor);g.addPath(p);g.setLineWidth(weight);g.strokePath()
        }
        let run=beat*pi/8
        switch scene {
        case 5:
            // A sampled height field, projected from far to near. Occlude each
            // slice with its successor to leave only the visible contour.
            let ice=color(0xcad4c5),red=color(0xff4b2e)
            g.rotate(by:0.08*sin(run/4))
            let surface=StageContours(g,ground)
            var profile=[Double](repeating:0,count:149)
            defer {surface?.finish(g)}
            for j in 0...76 {
                let z=(Double(j)+beat.truncatingRemainder(dividingBy:1))/77
                let q=1/(1.32-z),p=CGMutablePath()
                for k in 0...148 {
                    let x=(Double(k)-74)/74
                    let u=x*6/q+sin(run*0.3)
                    let v=Double(j)/7
                    let front=sin(3*u+v)*cos(5*u-v*0.5)+high*sin(15*u+v)
                    let ridge=exp(-0.48*pow(u-1.8*cos(v*0.65+run),2))
                    let h=(100+125*low+80*kick)*ridge+front*(15+mid*32)
                    let pt=CGPoint(x:x*width*0.63,y:270-262*q+h*q*0.66)
                    if surface != nil {profile[k]=pt.y;continue}
                    if k==0 {p.move(to:pt)}else{p.addLine(to:pt)}
                }
                let accent=(j-Int(beat))%16==0
                if let surface {
                    surface.strip(profile,reach:width*0.63,tint:accent ? red:ice,
                                  alpha:accent ? 1:0.38+0.5*z,stroke:accent ? 2.8:0.87,
                                  translucent:false)
                    continue
                }
                let face=p.mutableCopy()!
                face.addLine(to:CGPoint(x:width,y:-height*2));face.addLine(to:CGPoint(x:-width,y:-height*2))
                g.addPath(face);g.setFillColor(ground.cgColor);g.fillPath()
                trace(p,accent ? red:ice.withAlphaComponent(0.38+0.5*z),accent ? 2.8:0.87)
            }
        case 6:
            // Chladni nodal lines. Sample a vibrating square plate as dashes
            // tangent to the implicit contours of the two standing waves.
            let a=Double(3+Int(beat/16)%4),b=Double(7+Int(beat/32)%3)
            let gain=1+0.38*sin(run)+0.23*mid
            g.rotate(by:run*0.03)
            let lines=CGMutablePath(),dust=CGMutablePath()
            for j in -66...66 {
                let y=Double(j)*6.3,v=y/243
                let sy=sin(a*v),cy=cos(a*v),ty=sin(b*v),dy=cos(b*v)
                for k in -111...111 {
                    let x=Double(k)*6.3,u=x/243
                    let sx=sin(a*u),cx=cos(a*u),tx=sin(b*u),dx=cos(b*u)
                    let f=cx*dy-gain*dx*cy
                    guard abs(f)<0.39+low*0.23 else{continue}
                    let gx=b*gain*tx*cy-a*sx*dy,gy=a*gain*dx*sy-b*cx*ty
                    let scale=(4+high*7+kick*9)/(0.2+hypot(gx,gy))
                    let path=abs(f)<0.12 ? lines:dust
                    path.move(to:CGPoint(x:x-gy*scale,y:y+gx*scale))
                    path.addLine(to:CGPoint(x:x+gy*scale,y:y-gx*scale))
                }
            }
            trace(dust,color(0x666257),0.65);trace(lines,color(0xffea9a),1.36)
        case 7:
            // Two oscillators with an audio-modulated phase difference.
            g.setBlendMode(.plusLighter)
            let beams=StageBeams(g)
            defer {beams?.finish(g)}
            for j in 0..<38 {
                let f=Double(j)/38,angle=run*0.13+f*0.53
                let p=CGMutablePath()
                let ink=j%9==0 ? color(0xff5322):color(0x54dc99)
                let alpha=0.14+0.36*f*f,weight=j%9==0 ? 2.1:0.87
                beams?.pen(ink,alpha,weight)
                var prior=CGPoint.zero
                for k in 0...520 {
                    let u=Double(k)*2*pi/520
                    let x=sin(3*u+angle)+0.32*cos(5*u+run*0.6+mid*f)
                    let y=sin(4*u+low*0.25)+0.28*cos(9*u+angle*4)
                    let z=1/(1.4+cos(5*u-angle)*0.34)
                    let pt=CGPoint(x:x*z*(435+kick*70),y:y*z*325)
                    if let beams {
                        if k>0 {beams.trace(prior,pt)}
                        prior=pt
                        continue
                    }
                    if k==0 {p.move(to:pt)}else{p.addLine(to:pt)}
                }
                if beams==nil {trace(p,ink.withAlphaComponent(alpha),weight)}
            }
        default:
            // Optical slits through a continuously twisting triangular prism.
            let inks=[color(0xff4625),color(0x4640ff),color(0xebe8d5)]
            g.rotate(by:0.14+sin(run*0.25)*0.16)
            for j in -88...88 {
                let x=Double(j)*9,u=Double(j)*0.063
                let phase=0.7*u+run+sin(1.8*u+run*0.5)*(1+mid)
                let h=234+low*68+kick*66+67*cos(u+run)
                for k in 0...2 {
                    let a=phase+Double(k)*2*pi/3,b=a+2*pi/3
                    guard cos(a+pi/3)>0 else{continue}
                    let p=CGMutablePath()
                    p.move(to:CGPoint(x:x,y:h*sin(a)));p.addLine(to:CGPoint(x:x,y:h*sin(b)))
                    trace(p,inks[k],6.2+high*2)
                }
            }
        }
    }
}
