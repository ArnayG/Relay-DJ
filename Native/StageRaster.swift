import AppKit

// These layers live only for the current frame. They never address the window
// or encoder's pixels. Each has a hard pixel budget even on a Retina projector.
private func stageBitmap(_ width:Int,_ height:Int,_ clear:UInt32) -> (CGContext, UnsafeMutableBufferPointer<UInt32>)? {
    guard width>0,height>0,width*height<=1_500_000 else{return nil}
    let info=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard let layer=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,
                              bytesPerRow:4*width,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info),
          layer.bytesPerRow==4*width,let data=layer.data else{return nil}
    let pixels=UnsafeMutableBufferPointer(start:data.assumingMemoryBound(to:UInt32.self),count:width*height)
    pixels.initialize(repeating:clear)
    return (layer,pixels)
}

// An additive line pass. Rasterize each stroke in device space and composite
// the light once, instead of blending every line through the projector mask.
final class StageBeams {
    private let layer:CGContext
    private let pixels:UnsafeMutableBufferPointer<UInt32>
    private let width,height:Int
    private let bounds:CGRect
    private let matrix:CGAffineTransform
    private let scale:Double
    private var ink=(r:0.0,g:0.0,b:0.0)
    private var weight=1.0

    init?(_ g:CGContext) {
        let transform=g.ctm
        let clip=g.boundingBoxOfClipPath
        // Rounding an empty clip to whole pixels can produce a 1×1 box.
        guard !clip.isEmpty else{return nil}
        let extent=clip.applying(transform).integral
        guard extent.width>0,extent.height>0,extent.width<65536,extent.height<65536,
              abs(transform.a*transform.d-transform.b*transform.c)>0.000001 else{return nil}
        let sample=min(1.0,sqrt(1280*720/(extent.width*extent.height)))
        let w=max(1,Int((extent.width*sample).rounded())),h=max(1,Int((extent.height*sample).rounded()))
        guard let (image,buffer)=stageBitmap(w,h,0) else{return nil}
        layer=image;pixels=buffer
        width=w;height=h;bounds=extent
        let sx=Double(w)/extent.width,sy=Double(h)/extent.height
        matrix=CGAffineTransform(a:transform.a*sx,b:-transform.b*sy,c:transform.c*sx,d:-transform.d*sy,
                                 tx:(transform.tx-extent.minX)*sx,ty:(extent.maxY-transform.ty)*sy)
        scale=hypot(matrix.a,matrix.b)
    }

    func pen(_ color:C,_ alpha:Double,_ size:Double) {
        let a=255*clamp(alpha)
        ink=(a*clamp(color.redComponent),a*clamp(color.greenComponent),a*clamp(color.blueComponent))
        weight=size*scale
    }

    @inline(__always) private func add(_ location:Int,_ coverage:Double) {
        let value=pixels[location]
        let b=min(255,Int(value&255)+Int(ink.b*coverage+0.5))
        let g=min(255,Int((value>>8)&255)+Int(ink.g*coverage+0.5))
        let r=min(255,Int((value>>16)&255)+Int(ink.r*coverage+0.5))
        pixels[location]=0xff000000 | UInt32((r<<16) | (g<<8) | b)
    }

    // Walk the longer axis. The fractional length and width at each pixel
    // keep seams smooth when a moving line rotates through the diagonal.
    @inline(__always) private func scan(_ a:Double,_ b:Double,_ u:Double,_ v:Double,
                                      _ n:Int,_ m:Int,_ di:Int,_ dj:Int) {
        guard b>a+0.000001,a<Double(n),b>0 else{return}
        let left=Int(floor(max(0,a))),right=Int(ceil(min(Double(n),b)))
        let slope=(v-u)/(b-a)
        let half=weight*sqrt(1+slope*slope)*0.5
        for i in left..<right {
            let z=Double(i)
            let along=min(z+1,b)-max(z,a)
            let h=u+(z+0.5-a)*slope
            let lo=max(0,h-half),hi=min(Double(m),h+half)
            if hi<=lo {continue}
            for j in Int(lo)..<Int(ceil(hi)) {
                let at=Double(j)
                let coverage=along*(min(at+1,hi)-max(at,lo))
                add(i*di+j*dj,coverage)
            }
        }
    }

    func trace(_ start:CGPoint,_ end:CGPoint) {
        let a=start.applying(matrix),b=end.applying(matrix)
        if abs(b.x-a.x)>=abs(b.y-a.y) {
            if b.x>a.x {scan(a.x,b.x,a.y,b.y,width,height,1,width)}
            else {scan(b.x,a.x,b.y,a.y,width,height,1,width)}
        } else {
            if b.y>a.y {scan(a.y,b.y,a.x,b.x,height,width,width,1)}
            else {scan(b.y,a.y,b.x,a.x,height,width,width,1)}
        }
    }

    func oval(_ r:Double,_ h:Double) {
        var p=CGPoint(x:r,y:0)
        for i in 1...150 {
            let a=Double(i)*pi/75
            let q=CGPoint(x:cos(a)*r,y:sin(a)*h)
            trace(p,q)
            p=q
        }
    }

    func finish(_ g:CGContext){
        guard let image=layer.makeImage() else{return}
        g.saveGState()
        g.concatenate(g.ctm.inverted())
        g.interpolationQuality = .low
        g.setBlendMode(.plusLighter)
        g.draw(image,in:bounds)
        g.restoreGState()
    }
}

// The two wave scenes draw from back to front. At each column the surface
// can only darken or cover the strokes that have already reached it. Recording
// that horizon avoids repainting the entire bottom half for every wave.
final class StageContours {
    private let layer:CGContext,bounds:CGRect
    private let pixels:UnsafeMutableBufferPointer<UInt32>
    private let width,height:Int
    private let sx,sy:Double
    private var depth:[Int]
    private let background:UInt32

    private static func rgb(_ color:C)->UInt32 {
        let c=color.usingColorSpace(.sRGB) ?? color
        let r=UInt32(clamp(c.redComponent)*255+0.5)
        let g=UInt32(clamp(c.greenComponent)*255+0.5)
        let b=UInt32(clamp(c.blueComponent)*255+0.5)
        return 0xff000000 | r<<16 | g<<8 | b
    }

    init?(_ g:CGContext,_ ground:C) {
        let box=g.boundingBoxOfClipPath
        guard box.width>0,box.height>0,box.width<30000,box.height<30000 else{return nil}
        let sample=min(hypot(g.ctm.a,g.ctm.b),sqrt(1500*870/(box.width*box.height)))
        let w=max(1,Int((box.width*sample).rounded())),h=max(1,Int((box.height*sample).rounded()))
        background=Self.rgb(ground)
        guard let (image,buffer)=stageBitmap(w,h,background) else{return nil}
        layer=image;pixels=buffer;bounds=box
        width=w;height=h
        sx=Double(w)/box.width;sy=Double(h)/box.height
        depth=[Int](repeating:0,count:w)
    }

    // Packed integer interpolation with eight fractional bits per channel.
    @inline(__always) private func blend(_ i:Int,_ a:UInt32,_ ink:UInt32) {
        let v=pixels[i]
        let rb=((v&0xff00ff)*(256-a)+(ink&0xff00ff)*a+0x00800080)>>8
        let g=((v&0xff00)*(256-a)+(ink&0xff00)*a+0x8000)>>8
        pixels[i]=0xff000000 | (rb&0xff00ff) | (g&0xff00)
    }

    func strip(_ ys:[Double],reach:Double,tint:C,alpha:Double,stroke:Double,translucent:Bool) {
        let n=ys.count-1,ink=Self.rgb(tint)
        let stride=Double(n)/(2*reach*sx),dx=Double(n)/(2*reach)
        let offset=(bounds.minX+reach)*dx
        let opacity=clamp(alpha)
        // 97/256 is the original 38% ocean fill. Opaque rows can discard
        // hidden pixels completely. Only the tide preserves earlier echoes.
        for x in 0..<width {
            let u=(Double(x)+0.5)*stride+offset
            guard u>=0,u<Double(n) else{continue}
            let k=Int(u),dy=ys[k+1]-ys[k],slope=dx*dy
            let half=0.5*stroke*sy*sqrt(1+slope*slope)
            let y=(bounds.maxY-ys[k]-dy*(u-Double(k)))*sy
            let end=depth[x]
            if y<Double(end) {
                let outside=max(0,Int(ceil(y)))
                if outside>0 {
                    let amount=(Double(outside)-y)*(translucent ? 97:256)
                    blend((outside-1)*width+x,UInt32(amount),background)
                }
                for row in outside..<end {
                    let i=row*width+x
                    if translucent {blend(i,97,background)}
                    else {pixels[i]=background}
                }
            }
            let lo=max(0,y-half),hi=min(Double(height),y+half)
            let last=max(0,Int(ceil(hi)))
            depth[x]=translucent ? max(last,end):last
            if hi<=lo {continue}
            for row in Int(lo)..<last {
                let yy=Double(row)
                let z=opacity*(min(yy+1,hi)-max(yy,lo))
                blend(row*width+x,UInt32(256*z+0.5),ink)
            }
        }
    }

    func finish(_ g:CGContext) {
        guard let image=layer.makeImage() else{return}
        g.saveGState()
        g.interpolationQuality = .low
        g.draw(image,in:bounds)
        g.restoreGState()
    }
}
