// Run from the project root. No app, window, music, encoder or network required.
// mkdir -p .build
// swiftc -O -module-cache-path "$PWD/.build" -D STAGE_RASTER_CHECK -D WALL_CHECK Native/{StageRaster,StageLight,VJFrame,VectorStage,WallScenes,VJTransition}.swift Tools/check-stage-raster.swift -o .build/check-stage-raster
// .build/check-stage-raster
#if STAGE_RASTER_CHECK
import AppKit

typealias R=NSRect
typealias C=NSColor
let pi=Double.pi,white=C.white,blue=C.blue
func clamp(_ x:Double,_ low:Double=0,_ high:Double=1)->Double {min(high,max(low,x))}
func color(_ hex:Int)->C {
    C(srgbRed:Double(hex>>16)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255,alpha:1)
}
func box(_ rect:R,_ c:C) {c.setFill();NSBezierPath(rect:rect).fill()}
func disc(_ x:Double,_ y:Double,_ r:Double,_ c:C) {
    c.setFill()
    NSBezierPath(ovalIn:R(x:x-r,y:y-r,width:2*r,height:2*r)).fill()
}
enum ProjectorFonts {
    static func face(_ index:Int,size:CGFloat)->NSFont {NSFont.systemFont(ofSize:size)}
}

@main
struct StageRasterCheck {
    static func context(_ w:Int,_ h:Int)->CGContext {
        let flags=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                         space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:flags)!
    }

    static func sample(_ g:CGContext,_ x:Int,_ y:Int)->UInt32 {
        // Sample in Cartesian coordinates in a BGRA bitmap.
        g.data!.assumingMemoryBound(to:UInt32.self)[(g.height-1-y)*g.width+x]
    }

    static func primitives(_ flipped:Bool) {
        let g=context(320,180)
        if flipped {g.translateBy(x:0,y:180);g.scaleBy(x:1,y:-1)}
        let at=flipped ? 180-42:42
        let layer=StageBeams(g)!
        layer.pen(color(0xfb1100),0.6,6)
        let a=CGPoint(x:-60,y:42),b=CGPoint(x:420,y:42)
        layer.trace(a,b);layer.trace(b,a)
        layer.pen(color(0x009000),0.98,6)
        layer.trace(CGPoint(x:67,y:223),CGPoint(x:67,y:-75))
        layer.trace(.zero,.zero)
        layer.finish(g)
        precondition(sample(g,112,at)&0xff0000==0xff0000,"Reversed line or additive saturation")
        precondition(sample(g,67,at)&0xff00>0x8000,"Vertical stroke")
        precondition(sample(g,113,180-at)&0xff0000==0,"Incorrectly flipped overlay")

        g.translateBy(x:160,y:90)
        let panel=StageContours(g,.black)!
        panel.strip([24,24,24],reach:270,tint:.white,alpha:1,stroke:10,translucent:false)
        panel.strip([45,45,45],reach:270,tint:.white,alpha:1,stroke:10,translucent:true)
        panel.strip([-25,-25,-25],reach:270,tint:color(0x00ff00),alpha:1,stroke:10,translucent:false)
        panel.finish(g)
        let dim=sample(g,160,flipped ? 66:114)&0xff
        precondition((144...172).contains(dim),"Expected a translucent blue channel")
        precondition(sample(g,160,flipped ? 115:65)&0xff00>0xe000,"New crest")
        precondition(sample(g,160,flipped ? 160:20)&0xffffff==0,"Unpainted ground")
    }

    static func projection(_ w:Int,_ h:Int) {
        let g=context(w,h)
        NSGraphicsContext.saveGraphicsState()
        defer {NSGraphicsContext.restoreGraphicsState()}
        let screen=NSGraphicsContext(cgContext:g,flipped:false)
        NSGraphicsContext.current=screen
        g.translateBy(x:Double(w)*0.5,y:Double(h)*0.5)
        g.scaleBy(x:Double(w)/1280,y:Double(h)/720)
        let original=g.ctm
        func frame(_ g:CGContext,_ t:Double)->VJFrame {
            VJFrame(g:g,width:1280,height:720,t:t,pulse:0.1,low:0.74,mid:0.65,high:0.52,cross:0.52)
        }
        let renderer=frame(g,6)
        func paint(_ layer:CGContext,_ scene:Int,_ offset:Double) {
            layer.saveGState()
            defer {layer.restoreGState()}
            precondition(NSGraphicsContext.current?.cgContext===layer,"AppKit escaped the mask")
            layer.rotate(by:offset*0.12)
            let f=frame(layer,6+offset)
            if scene==3 {f.tidal([Double](repeating:0.58,count:40))}
            else {f.plot(scene,8.4,0.6)}
        }
        for pair in [(3,7),(5,3),(7,5)] {
            for progress in [0.00001,0.46,0.99999] {
                let shot=VJShot(id:1,kind:pair.0==5 ? 1:32,to:1,outgoing:pair.0,incoming:pair.1,
                                seed:0.52,beats:16,end:10,position:progress,tail:0)
                renderer.composite(shot,false,SIMD3(0.04,0.08,0.1),progress,paint)
                renderer.lighting(scene:pair.0,count:progress*64,kick:0.6)
                precondition(g.ctm==original && NSGraphicsContext.current===screen,"Leaked graphics state")
            }
        }
        g.saveGState()
        g.clip(to:R(x:0,y:0,width:0.05,height:38))
        paint(g,3,0.12);paint(g,5,-0.16);paint(g,7,0.06)
        g.restoreGState()
        g.clip(to:.zero)
        precondition(StageBeams(g)==nil && StageContours(g,.black)==nil,"Empty clip")
    }

    static func main(){
        primitives(true);primitives(false)
        for size in [(1,1),(157,93),(503,701),(1280,720),(2260,860)] {projection(size.0,size.1)}
        print("Projector raster checks passed • additive light, horizons, flips, 45 handoffs and narrow clips")
    }
}
#endif
