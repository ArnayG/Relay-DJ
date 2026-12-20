import AppKit
typealias R=NSRect
typealias C=NSColor
func color(_ hex:Int)->C {C(srgbRed:CGFloat(hex>>16)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)}
let bg=color(RelaySkin.bg),consoleColor=color(RelaySkin.console),border=color(RelaySkin.border),muted=color(RelaySkin.muted),white=color(RelaySkin.white),blue=color(RelaySkin.blue),red=color(RelaySkin.red),mint=color(RelaySkin.mint),gold=color(RelaySkin.gold)
let colors=[blue,red]
func box(_ r:R,_ c:C,_ radius:Double=0,_ stroke:C?=nil){
    let p=NSBezierPath(roundedRect:r,xRadius:radius,yRadius:radius)
    c.setFill();p.fill()
    if let stroke {stroke.setStroke();p.lineWidth=1;p.stroke()}
}
func line(_ x:Double,_ y:Double,_ xx:Double,_ yy:Double,_ c:C,_ w:Double=1){
    let p=NSBezierPath();p.move(to:.init(x:x,y:y));p.line(to:.init(x:xx,y:yy));p.lineWidth=w;c.setStroke();p.stroke()
}
func disc(_ x:Double,_ y:Double,_ r:Double,_ c:C){
    let p=NSBezierPath(ovalIn:R(x:x-r,y:y-r,width:r*2,height:r*2));c.setFill();p.fill()
}
func arc(_ x:Double,_ y:Double,_ r:Double,_ a:Double,_ b:Double,_ c:C,_ width:Double){
    let p=NSBezierPath();p.appendArc(withCenter:.init(x:x,y:y),radius:r,startAngle:a,endAngle:b,clockwise:b<a)
    p.lineWidth=width;c.setStroke();p.stroke()
}
func text(_ s:String,_ x:Double,_ y:Double,_ size:Double,_ c:C=white,_ w:Double=200,_ align:NSTextAlignment = .left,_ mono:Bool=false,_ weight:NSFont.Weight = .semibold){
    let p=NSMutableParagraphStyle();p.alignment=align;p.lineBreakMode = .byTruncatingTail
    let face=RelaySkin.face(s,size,mono:mono,black:weight == .black)
    let f=NSFont(name:face,size:size) ?? NSFont.systemFont(ofSize:size,weight:weight)
    (s as NSString).draw(in:R(x:x,y:y,width:w,height:size*1.6),withAttributes:[.font:f,.foregroundColor:c,.paragraphStyle:p])
}
func label(_ s:String,_ r:R,_ size:Double=12,_ c:C=white){
    text(s,r.minX,r.midY-size*0.63,size,c,r.width,.center,false,.bold)
}
func timeString(_ seconds:Double)->String {String(format:"%02d:%02d",Int(seconds)/60,Int(seconds)%60)}
func logo(_ x:Double,_ y:Double,_ scale:Double){
    for i in 0...3 {
        let a=Double(i),s=i==0 || i==3 ? 6.0:0
        line(x+a*7,y+(24-s)*scale,x+a*7+(12-s)*scale,y+s*scale,i<2 ? blue:red,4*scale)
    }
}

// Static metalwork is rasterized once, independent of the position indicators.
func surface(_ r:R,_ a:C,_ b:C,_ radius:Double=0) {
    NSGradient(starting:a,ending:b)?.draw(in:NSBezierPath(roundedRect:r,xRadius:radius,yRadius:radius),angle:90)
}
func keycap(_ r:R,fill:C?=nil){
    box(r.offsetBy(dx:0,dy:1),color(0x4d4f50),3)
    box(r,bg,3)
    let base=fill ?? color(0x38393b)
    let cap=r.insetBy(dx:1.5,dy:1.5)
    surface(cap,base.blended(withFraction:0.10,of:.white)!,base.blended(withFraction:0.26,of:.black)!,2)
    line(cap.minX+2,cap.minY+1,cap.maxX-2,cap.minY+1,C.white.withAlphaComponent(0.21))
    line(cap.minX+1,cap.maxY-1,cap.maxX-1,cap.maxY-1,C.black.withAlphaComponent(0.46),2)
}
func fader(_ x:Double,_ y:Double,vertical:Bool){
    let w=vertical ? 38.0:23.0,h=vertical ? 23.0:38.0
    let r=R(x:x-w/2,y:y-h/2,width:w,height:h)
    box(r.offsetBy(dx:0,dy:2),.black,2)
    box(r,bg,2)
    surface(r.insetBy(dx:1,dy:1),color(0x767573),color(0x1c1e1e),1)
    for n in [-8.0,-5,5,8] {
        if vertical {line(x-16,y+n,x+16,y+n,bg,1.4)}
        else {line(x+n,y-16,x+n,y+16,bg,1.4)}
    }
    if vertical {line(x-17,y,x+17,y,white,2.5)}
    else {line(x,y-17,x,y+17,white,2.5)}
}
let platter:NSImage = {
    let result=NSImage(size:NSSize(width:222,height:222))
    result.lockFocusFlipped(true)
    let x=111.0
    disc(x,x+2,110,color(0x535456));disc(x,x,110,bg)
    disc(x,x,107,color(0x090909))
    for k in 0..<1440 {
        let a=Double(k)*pi/720
        let light=0.32+0.13*cos(a*4+0.7)+0.06*sin(a*9)+0.035*cos(a*23)
        let m=C(white:light,alpha:1)
        line(x+88*sin(a),x+88*cos(a),x+105*sin(a),x+105*cos(a),m,1.2)
    }
    for radius in [104.0,102,99,93,90] {arc(x,x,radius,0,360,C.black.withAlphaComponent(0.44),0.7)}
    for j in 0..<96 {
        let a=Double(j)*pi/48
        disc(x+96*sin(a),x+96*cos(a),j%4==0 ? 2.55:1.6,bg)
    }
    disc(x,x,89,bg)
    for j in 0..<17 {arc(x,x,82-Double(j)*1.5,0,360,color(0x252525),0.7)}
    disc(x,x,58,color(0x50514d));disc(x,x,57,color(0x0c0f0f))
    result.unlockFocus();return result
}()
func dial(_ x:Double,_ y:Double,_ v:Double,_ c:C){
    for j in -5...5 {
        let a=Double(j)*pi*0.15
        line(x+18*sin(a),y-18*cos(a),x+21*sin(a),y-21*cos(a),j==0 ? white:muted,j==0 ? 2:1)
    }
    disc(x,y+2,16,bg)
    disc(x,y,16,color(0x0b0b0b))
    surface(R(x:x-14,y:y-14,width:28,height:28),color(0x828383),color(0x303233),14)
    disc(x,y,12,color(0x292a2b))
    let a=v*pi*0.75
    line(x+3*sin(a),y-3*cos(a),x+15*sin(a),y-15*cos(a),abs(v)<0.01 ? white:c,2.6)
}

// A two-ink label with offset wavy rules and a clear band for the time readout.
func recordLabel(_ x:Double,_ y:Double,_ i:Int,_ position:Double,_ duration:Double,_ playing:Bool) {
    let stock=color(RelaySkin.stock),ink=color(RelaySkin.ink),toner=color(RelaySkin.toner[i])
    disc(x,y,57,stock)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(ovalIn:R(x:x-56,y:y-56,width:112,height:112)).addClip()
    for k in 0..<19 {
        let path=NSBezierPath()
        for n in 0...60 {
            let u=Double(n)*2-60
            let a=(i==0 ? u:-u)
            let v=Double(k)*4-72+9*sin(a/19+Double(k)*0.13)
            let point=NSPoint(x:x+u,y:y+v)
            if n==0 {path.move(to:point)} else {path.line(to:point)}
        }
        toner.setStroke();path.lineWidth=2.2;path.stroke()
    }
    box(R(x:x-57,y:y-21,width:114,height:78),stock)
    box(R(x:x-57,y:y+20,width:114,height:39),toner)
    text(timeString(position),x-56,y-21,32,ink,112,.center,true)
    text("−"+timeString(duration-position),x-55,y+22,16,white,110,.center,true)
    disc(x,y-32,11,ink)
    text(i==0 ? "A":"B",x-14,y-41,15,stock,28,.center,true)
    NSGraphicsContext.restoreGraphicsState()
}
