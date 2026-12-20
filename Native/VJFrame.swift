import AppKit

struct VJFrame {
    let g:CGContext
    let width,height,t,pulse,low,mid,high,cross:Double
    private var frame:R {R(x:-width/2,y:-height/2,width:width,height:height)}
    private func stroke(_ path:CGPath,_ color:C,_ thickness:Double){
        g.setStrokeColor(color.cgColor);g.setLineWidth(thickness)
        g.addPath(path);g.strokePath()
    }

    // A vaulted passage. Near ribs advance faster than distant ones.
    func cathedral(){
        let ember=color(0xff390b).blended(withFraction:cross,of:color(0xff1468))!
        let copper=color(0xffc082), ink=color(0x0f0507)
        box(frame,ink)
        g.scaleBy(x:1+pulse,y:1+pulse)
        g.translateBy(x:sin(t*0.4)*78,y:-48+cos(t*0.63)*28)
        g.rotate(by:0.115*cos(t*0.4))
        g.setBlendMode(.plusLighter)
        for n in 0..<38 {
            let q=(Double(n)+(t*2.1).truncatingRemainder(dividingBy:1))/38
            let r=32/(1.02-q)
            let path=CGMutablePath()
            path.move(to:CGPoint(x:-r,y:-r*0.86))
            path.addLine(to:CGPoint(x:-r,y:r*0.14))
            path.addCurve(to:CGPoint(x:0,y:r*1.42),control1:CGPoint(x:-r,y:r*0.9),control2:CGPoint(x:-r*0.33,y:r*1.18))
            path.addCurve(to:CGPoint(x:r,y:r*0.14),control1:CGPoint(x:r*0.33,y:r*1.18),control2:CGPoint(x:r,y:r*0.9))
            path.addLine(to:CGPoint(x:r,y:-r*0.86))
            path.closeSubpath()
            let beam=0.5+0.5*sin(0.93*Double(n)-t*2)
            stroke(path,ember.withAlphaComponent(0.09),r*0.11)
            stroke(path,ember.withAlphaComponent(0.33+0.5*beam),r*0.025)
            stroke(path,copper.withAlphaComponent(0.4+high*0.5),max(0.7,r*0.004))
            let floor=CGMutablePath()
            for i in -5...5 {
                floor.move(to:CGPoint(x:Double(i)*r*0.2,y:-r*0.86))
                floor.addLine(to:CGPoint(x:Double(i)*r*0.2*1.9,y:-r*0.86*1.9))
            }
            stroke(floor,ember.withAlphaComponent(0.18),1)
        }
        for sign in [-1.0,1.0] {
            let rays=CGMutablePath()
            for n in 0..<28 {
                let slope=Double(n)*0.018-0.27+sin(t)*0.17
                rays.move(to:CGPoint(x:sign*32,y:0))
                rays.addLine(to:CGPoint(x:sign*width,y:slope*width))
            }
            stroke(rays,copper.withAlphaComponent(0.22+high*0.33),0.68)
        }
        disc(0,0,10+low*6,color(0xffecd5))
    }

    // Long-exposure ripples. Each row reads one older band sample.
    func tidal(_ history:[Double]){
        let ocean=color(0x020f16), mint=color(0x2cffe5)
        let coral=color(0xffb8fa)
        box(frame,ocean)
        g.rotate(by:0.13*sin(t*0.4+1.8))
        let start=width*0.65
        let surface=StageContours(g,ocean)
        var profile=[Double](repeating:0,count:225)
        defer {surface?.finish(g)}
        for j in 0..<94 {
            let q=Double(j)/93, depth=history[Int(q*39)]
            let amp=55+mid*32+depth*55+22*cos(q*5)
            let path=CGMutablePath()
            for i in 0...224 {
                let x=(Double(i)/112-1)*start
                let z=x/165
                let a=sin(z*1.47+q*7+t)
                let b=cos(z*0.83-q*10-t*0.7)
                let ridge=exp(-pow(z-1.9*sin(q*8+t*0.7),2)*0.37)
                let rough=sin(11*z+q*19+t*3)*cos(4*z+q*21)
                let base=height*(0.47-q)
                let y=base+amp*(a*0.45+b*0.27+ridge*1.3-0.2)+rough*(4+high*12)
                if surface != nil {profile[i]=y;continue}
                let pt=CGPoint(x:x,y:y)
                if i==0 {path.move(to:pt)}else{path.addLine(to:pt)}
            }
            let hue=clamp(q*0.85+cross*0.3-0.07)
            let tint=mint.blended(withFraction:hue,of:coral)!
            let surge=pow(0.5+0.5*sin(q*22-t*1.7),5)
            if let surface {
                surface.strip(profile,reach:start,tint:tint,alpha:0.39+0.59*surge,
                              stroke:0.8+surge*1.5,translucent:true)
                continue
            }
            let body=path.mutableCopy()!
            body.addLine(to:CGPoint(x:start,y:-height));body.addLine(to:CGPoint(x:-start,y:-height))
            g.setFillColor(ocean.withAlphaComponent(0.38).cgColor)
            g.addPath(body);g.fillPath()
            stroke(path,tint.withAlphaComponent(0.39+0.59*surge),0.8+surge*1.5)
        }
    }

    // Block-print solar poster. Counter-rotating petals, not a raster animation.
    func solar(){
        let paper=color(0xff5025).blended(withFraction:cross,of:color(0xffad2d))!
        let black=color(0x170d13),cream=color(0xffedbd)
        box(frame,paper)
        g.rotate(by:-t*0.15)
        let reach=hypot(width,height)
        for n in 0..<56 {
            let a=Double(n)*2*pi/56
            let gap=0.017+0.012*sin(5*a+t)
            let path=CGMutablePath()
            path.move(to:.zero)
            path.addLine(to:CGPoint(x:reach*cos(a-gap),y:reach*sin(a-gap)))
            path.addLine(to:CGPoint(x:reach*cos(a+gap),y:reach*sin(a+gap)))
            g.addPath(path);g.setFillColor(black.cgColor);g.fillPath()
        }
        g.rotate(by:t*0.33)
        disc(0,0,277,black)
        for n in 0..<32{
            g.rotate(by:pi/16)
            let len=132+40*sin(Double(n)*pi/4+t*2)+low*32
            g.setFillColor(cream.cgColor)
            g.fillEllipse(in:R(x:-13,y:103,width:26,height:len))
        }
        g.rotate(by:-t*0.18)
        disc(0,0,146+129*pulse,black)
        disc(0,0,134,paper)
        let eyelid=CGMutablePath()
        let open=64+18*sin(t)+mid*19
        eyelid.move(to:CGPoint(x:-119,y:0))
        eyelid.addQuadCurve(to:CGPoint(x:119,y:0),control:CGPoint(x:0,y:2*open))
        eyelid.addQuadCurve(to:CGPoint(x:-119,y:0),control:CGPoint(x:0,y:-2*open))
        g.addPath(eyelid);g.setFillColor(cream.cgColor);g.fillPath()
        g.addPath(eyelid);g.clip()
        let cx=42*sin(0.8*t),cy=17*cos(t*0.9)
        disc(cx,cy,62,black);disc(cx,cy,46,paper);disc(cx,cy,30+9*high,black)
        disc(cx-15,cy+20,10,cream)
    }
}
