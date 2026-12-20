// Compile with -D WALL_CHECK and Native/{StageFilm*,WallScenes,WallLights,StagePrints,SpatialLights,VJTransition,WallPreview}.swift.
// The isolated harness has no dependency on Booth, music files, audio devices or windows.
#if WALL_CHECK
import AppKit
import CoreText

typealias R = NSRect
let pi = Double.pi
func clamp(_ x:Double,_ lo:Double=0,_ hi:Double=1)->Double {min(hi,max(lo,x))}
func color(_ hex:Int)->NSColor {
    NSColor(srgbRed:CGFloat(hex>>16)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)
}
struct VJFrame {
    let g:CGContext
    let width,height,t,pulse,low,mid,high,cross:Double
}
@main
struct CheckWall {
    // Optional one-pass timing. No frame timers or graphics contexts
    // remain active after the samples, and nothing is drawn on screen.
    static func profile() {
        let hd=CommandLine.arguments.contains("--1080")
        let w=hd ? 1920:1280,h=hd ? 1080:720
        let info=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let g=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info) else {exit(1)}
        let area=CGRect(x:0,y:0,width:w,height:h)
        for (n,id) in WallScenes.wall.enumerated() {
            var single=[Double](),dual=[Double]()
            for i in 0..<(hd ? 4:8) {
                let at=Double(n*4)+0.63*Double(i)
                for j in 0...1 {
                    let start=DispatchTime.now().uptimeNanoseconds
                    autoreleasepool {
                        WallPreview.render(g,area,n,at,j==0 ? 0:0.4+0.055*Double(i))
                    }
                    let elapsed=Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
                    if j==0 {single.append(elapsed)} else {dual.append(elapsed)}
                }
            }
            print(WallScenes.names[id],String(format:"single / handoff ms  %.2f / %.2f  peak %.2f",
                single.sorted()[single.count/2],dual.sorted()[dual.count/2],(single+dual).max()!))
        }
    }
    static func main() {
        let font=URL(fileURLWithPath:"Fonts/BarlowCondensed-Regular.ttf")
        CTFontManagerRegisterFontsForURL(font as CFURL,.process,nil)
        do {
            try WallPreview.write(to:URL(fileURLWithPath:".build/special-stage",isDirectory:true),
                                  includeMovie:!CommandLine.arguments.contains("--still"))
            if CommandLine.arguments.contains("--profile") {profile()}
        } catch {print("Projection preview failed",error);exit(1)}
    }
}
#endif
