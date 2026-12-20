// swiftc -O -D TITLE_CHECK -module-cache-path .build Native/KineticType.swift Tools/check-titles.swift -o .build/check-titles
import AppKit
import CoreGraphics

typealias C=NSColor
let pi=Double.pi
func clamp(_ x:Double,_ a:Double=0,_ b:Double=1)->Double { min(b,max(a,x)) }
func color(_ hex:Int)->C {
    C(srgbRed:Double(hex>>16)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255,alpha:1)
}
struct Word {let word:String,start:Double,end:Double}
struct Caption {
    let words:[Word]
    var start:Double {words.first!.start}
    var end:Double {words.last!.end}
}
struct VJFrame {
    let g:CGContext,width:Double,height:Double,low:Double
}

@main
struct TitleCheck {
    static func main()throws {
        ProjectorFonts.register()
        for name in ProjectorFonts.names {precondition(NSFont(name:name,size:100)?.fontName==name)}
        let text=["Late train home","Catch me in the blue","I hear it twice","We stayed till morning","Two stops from home","Somewhere west"]
        let ids=[32,36,34,37,38,35]
        let output=URL(fileURLWithPath:".build/titles")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        var counts=[Double]()
        let w=1280,h=720,flags=CGImageAlphaInfo.premultipliedLast.rawValue
        for (k,title) in text.enumerated(){
            let words=title.split(separator:" ").enumerated().map{(j,str) in
                Word(word:String(str),start:Double(j)*0.43,end:Double(j+1)*0.43)}
            let lines=[Caption(words:words)]
            let g=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:flags)!
            g.translateBy(x:640,y:360)
            let frame=VJFrame(g:g,width:1280,height:720,low:0.75)
            let bounds=CGRect(x:-640,y:-360,width:w,height:h)
            for n in 0...12 {
                g.clear(bounds)
                let time=n==12 ? Double(words.count-1)*0.43+0.23:Double(n)/11*lines[0].end
                let now=ProcessInfo.processInfo.systemUptime
                frame.captions(lines,at:time,reduced:false,accent:true,style:k+1,beat:time*2,scene:ids[k])
                counts.append(ProcessInfo.processInfo.systemUptime-now)
                let bytes=g.data!.assumingMemoryBound(to:UInt8.self)
                var visible=0
                for j in stride(from:0,to:h,by:3) {
                    for i in stride(from:0,to:w,by:3) {
                        let p=(j*w+i)*4
                        if bytes[p+1]>70 {
                            visible+=1
                            precondition(i>10 && i<w-10 && j>10 && j<h-10,"Clipped "+title)
                        }
                    }
                }
                precondition(visible>60,"Blank print "+title)
            }
            let url=URL(fileURLWithPath:".build/film/final/\(ids[k]-31).png")
            if let data=try? Data(contentsOf:url),let image=NSBitmapImageRep(data:data)?.cgImage {
                g.setBlendMode(.destinationOver);g.draw(image,in:bounds);g.setBlendMode(.normal)
            }
            let outputImage=NSBitmapImageRep(cgImage:g.makeImage()!)
            try outputImage.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("Type\(k+1).png"))
        }
        print("Checked 78 frames, 6 title styles. Median ms",counts.sorted()[counts.count/2]*1000)
    }
}
