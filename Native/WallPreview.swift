import AppKit
import CoreText
import AVFoundation

// A deterministic 120 BPM rehearsal. No microphone, music library, audio
// engine or display is required to exercise the live paths and their masks.
enum WallPreview {
    private static let rgb = CGColorSpaceCreateDeviceRGB()
    private static let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    private static let moves = [2,3,15,20,34,22,5,27,9,11,33,32,3,29,5,27,36,16,34,7,22,18,11,9,36,10,22,32]
    private static let scenes = Array(WallScenes.wall)
    private static func error(_ text:String)->NSError {
        NSError(domain:"Projection",code:1,userInfo:[NSLocalizedDescriptionKey:text])
    }
    private static func context(_ w:Int,_ h:Int) throws -> CGContext {
        guard let g=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                              space:rgb,bitmapInfo:format) else {throw error("No bitmap context")}
        return g
    }
    static func render(_ g:CGContext,_ rect:CGRect,_ n:Int,_ beat:Double,_ mix:Double=0,_ drive:Double=1) {
        g.saveGState();defer{g.restoreGState()}
        g.clip(to:rect)
        g.setFillColor(CGColor(gray:0,alpha:1))
        g.fill(rect)
        g.translateBy(x:rect.midX,y:rect.midY)
        g.scaleBy(x:rect.width/1280,y:rect.height/720)
        let kick=exp(-6*(beat-floor(beat)))*drive
        let low=(0.47+0.19*sin(beat*pi/4))*drive+0.28*kick
        let mid=(0.45+0.35*cos(beat*pi/3))*drive
        let high=(0.27+0.44*abs(sin(beat*pi)))*drive
        let t=beat*0.87+1.9
        let cross=0.5+0.43*sin(beat*pi/8)
        func frame(_ target:CGContext,_ dt:Double)->VJFrame {
            VJFrame(g:target,width:1280,height:720,t:t+dt,pulse:0.07+kick*0.13,
                    low:low,mid:mid,high:high,cross:cross)
        }
        func paint(_ g:CGContext,_ id:Int,_ offset:Double) {
            g.saveGState();defer{g.restoreGState()}
            let zoom=1+abs(offset)+kick*(id==13 || id>=22 ? 0.015:0.078)
            g.scaleBy(x:zoom,y:zoom)
            let layer=frame(g,offset*1.6)
            if id>=25 {StageFilm.draw(layer,id,beat,kick,offline:true)}
            else {layer.wall(id,beat,kick,headline:"RUSH")}
        }
        if mix>0 {
            let cue=VJShot(id:1,kind:moves[n],to:n%2,outgoing:scenes[n],
                           incoming:scenes[(n+1)%scenes.count],seed:0.15+Double(n)*0.086,
                           beats:1.25,end:1,position:mix,tail:0)
            frame(g,0).composite(cue,false,SIMD3(high/16,mid/6,low/6),mix,paint)
        } else {
            frame(g,0).single(scenes[n],paint)
        }
    }

    // Exercise each real mask independently of scene brightness. Several
    // moves deliberately pull back or hold, so do not require monotonicity.
    private static func verifyHandoffs() throws {
        let w=96,h=54
        let g=try context(w,h)
        g.translateBy(x:Double(w)/2,y:Double(h)/2)
        g.scaleBy(x:Double(w)/1280,y:Double(h)/720)
        let frame=VJFrame(g:g,width:1280,height:720,t:3,pulse:0.12,low:0.7,mid:0.5,high:0.5,cross:0.4)
        let transform=g.ctm
        guard let bytes=g.data?.assumingMemoryBound(to:UInt8.self) else {throw error("No handoff pixels")}
        let light=CGColor(gray:1,alpha:1),dark=CGColor(gray:0,alpha:1)
        for kind in 0..<37 {
            var shot=VJShot(id:4,kind:kind,to:kind%2,outgoing:14,incoming:21,seed:0.64,
                            beats:8,end:1,position:0,tail:0)
            func sample(_ p:Double, reduced:Bool=false, pin:Int?=nil) throws -> Double {
                shot.position=p
                var ids=[Int]()
                frame.reveal(shot,reduced,SIMD3(0.035,0.08,0.11),p,pinned:pin) { id,offset in
                    ids.append(id)
                    g.setFillColor(id==shot.incoming ? light:dark)
                    g.fill(CGRect(x:-1500,y:-1500,width:3000,height:3000))
                }
                guard !ids.isEmpty && ids.count<=2 && transform==g.ctm else {
                    throw error("Bad handoff geometry for move "+String(kind))
                }
                var sum=0
                for i in stride(from:0,to:w*h*4,by:16) {sum+=Int(bytes[i])}
                return Double(sum)/Double(255*w*h/4)
            }
            let start=try sample(0),stop=try sample(1)
            let mid=try sample(0.5,reduced:true)
            let stages=try [0.21,0.39,0.53,0.68,0.88,0.97].map{try sample($0)}
            _ = try sample(0.53,pin:17)
            guard start<0.01,stop>0.99,abs(mid-0.5)<0.04,
                  stages.contains(where:{$0>0.015 && $0<0.985})
            else {throw error("Handoff does not reveal both sides for move "+String(kind))}
        }
    }

    private static func verifyProjection() throws {
        // A non-square test pattern catches flipped or clipped render targets.
        let w=1440,h=810,g=try context(w,h)
        guard let bytes=g.data?.assumingMemoryBound(to:UInt8.self) else {throw error("No projector pixels")}
        g.translateBy(x:720,y:405)
        g.scaleBy(x:1.125,y:1.125)
        let frame=VJFrame(g:g,width:1280,height:720,t:0,pulse:0,low:0,mid:0,high:0,cross:0.5)
        func paint(_ g:CGContext,_ scene:Int,_ offset:Double) {
            for n in 0...3 {
                g.setFillColor(CGColor(gray:Double(n)/3,alpha:1))
                g.fill(CGRect(x:n%2==0 ? -640:0,y:n<2 ? -360:0,width:640,height:360))
            }
        }
        func samples()->[UInt8] {
            [w/4,3*w/4,w/4+w*h/2,3*w/4+w*h/2].map {bytes[4*($0+w*h/4)]/32}
        }
        frame.single(13,paint)
        let direct=samples()
        g.clear(CGRect(x:-640,y:-360,width:1280,height:720))
        frame.single(19,paint)
        guard Set(direct).count==4,samples()==direct else {throw error("Single projection geometry")}
        g.clear(CGRect(x:-640,y:-360,width:1280,height:720))
        let shot=VJShot(id:7,kind:0,to:0,outgoing:17,incoming:19,seed:0.28,beats:8,end:1,position:0.5,tail:0)
        frame.composite(shot,true,.zero,0.5,paint)
        guard samples()==direct else {throw error("Mixed projection geometry")}
    }

    private static func verify() throws {
        try verifyHandoffs()
        try verifyProjection()
        guard Set(WallScenes.manualOrder)==Set(WallScenes.names.indices),
              WallScenes.manualOrder.count==WallScenes.names.count,scenes.count==moves.count,
              scenes.count==WallScenes.tints.count else {throw error("Invalid scene menu")}
        var seen=Set<Int>()
        for band in [SIMD3(0.01,0.02,0.01), SIMD3(0,0.12,0.01), SIMD3(0.09,0,0), SIMD3(0,0,0.16)] {
            for i in 0..<96 {
                let old=1+i%(WallScenes.names.count-1)
                for kind in [nil, i%37] {
                    let id=WallScenes.select(band,previousBass:i%2==0 ? 0:0.16,seed:Double(i)/96,
                                             excluding:old,move:kind)
                    guard id != old && (1..<WallScenes.names.count).contains(id) else {throw error("Invalid automatic handoff")}
                    seen.insert(id)
                }
            }
        }
        guard seen==Set(1..<WallScenes.names.count) else {throw error("An automatic scene is unreachable")}
        for group in SceneGroup.allCases where group != .all {
            var last=group.range[0],choices=Set<Int>()
            for i in 0..<900 {
                let id=WallScenes.select(SIMD3(0.10,0.08,0.12),previousBass:Double(i%4)*0.05,
                    seed:Double(i)*0.6180339,excluding:last,move:i%37,group:group)
                guard id != last,group.range.contains(id) else{throw error("Invalid automatic group")}
                last=id;choices.insert(id)
            }
            guard choices==Set(group.range) else{throw error("Unreachable scene in "+group.name)}
        }
        let test=try context(160,90)
        func sample(_ i:Int,_ beat:Double,_ drive:Double)->[UInt8] {
            test.clear(CGRect(x:0,y:0,width:160,height:90))
            render(test,CGRect(x:0,y:0,width:160,height:90),i,beat,0,drive)
            return Array(UnsafeBufferPointer(start:test.data!.assumingMemoryBound(to:UInt8.self),count:160*90*4))
        }
        // CoreGraphics dithers gradient ramps. Compare mean channel distance
        // so a sub-level shift in a ramp isn't mistaken for moving geometry.
        func distance(_ a:[UInt8],_ b:[UInt8])->Double {
            var sum=0
            for n in a.indices {sum+=abs(Int(a[n])-Int(b[n]))}
            return Double(sum)/Double(a.count)
        }
        var unique=[[UInt8]]()
        for i in scenes.indices {
            let base=sample(i,6.2,0.8)
            let name=WallScenes.names[scenes[i]]
            let audio=distance(base,sample(i,6.2,0.2))
            let time=distance(base,sample(i,8.45,0.8))
            let noise=distance(base,sample(i,6.2,0.8))
            guard noise<1 else {throw error("Unstable repeat in "+name)}
            guard audio>noise+0.5 else {throw error("Unresponsive audio bands in "+name)}
            guard time>noise+2 else {throw error("Unresponsive transport in "+name)}
            guard unique.allSatisfy({distance($0,base)>3}) else {throw error("Duplicate picture in "+name)}
            unique.append(base)
        }
    }

    private static func sheet(_ url:URL) throws {
        let rows=(scenes.count+2)/3
        let g=try context(1376,rows*286+8)
        g.setFillColor(color(0x101113).cgColor)
        g.fill(CGRect(x:0,y:0,width:1376,height:rows*286+8))
        let font=CTFontCreateWithName("Menlo" as CFString,13,nil)
        let positions:[Double]=[0.22,6.15,9.27,12.21,17.1,20.20,25.25,28.11,32.4,36.10,41.16,45.42,8.15,9.20,6.12,24.28,8.1,31.3,19.7,42.6,17.3,6.3,22.2,7.2,11.4,8.34,9.13,20.14]
        for (n,id) in scenes.enumerated() {
            let x=Double(n%3)*456+8,y=Double(rows-1-n/3)*286+34
            render(g,CGRect(x:x,y:y,width:448,height:252),n,positions[n])
            let name=String(format:"%02d   ",id)+WallScenes.names[id].uppercased()
            let attributes:[NSAttributedString.Key:Any]=[
                .font:font,.kern:0.5,NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true
            ]
            let label=CTLineCreateWithAttributedString(NSAttributedString(string:name,attributes:attributes))
            g.textMatrix = .identity; g.textPosition=CGPoint(x:x+5,y:y-18)
            g.setFillColor(color(0xe7e7df).cgColor)
            CTLineDraw(label,g)
        }
        guard let image=g.makeImage(),
              let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
        else {throw error("Cannot encode the scene sheet")}
        try png.write(to:url,options:.atomic)
    }

    private static let width=768,height=432,fps=20

    private static func drawFrame(_ g:CGContext,_ n:Int) {
        let beat=Double(n)*2/Double(fps)
        let mix=clamp((beat.truncatingRemainder(dividingBy:4)-2.75)/1.25)
        render(g,CGRect(x:0,y:0,width:width,height:height),n/(2*fps),beat,mix)
    }

    // The isolated checker can run in a sandbox without a VideoToolbox session.
    // Stream pixels directly to a local software encoder when one is available.
    private static func softwareMovie(_ ffmpeg:URL,_ temp:URL) throws {
        let g=try context(width,height)
        let count=height*g.bytesPerRow
        guard let pixels=g.data else {throw error("Missing movie surface")}
        let process=Process(),pipe=Pipe()
        process.executableURL=ffmpeg
        process.standardInput=pipe
        process.arguments=["-loglevel","error","-nostdin","-f","rawvideo","-pixel_format","bgra",
            "-video_size","\(width)x\(height)","-framerate",String(fps),"-i","pipe:0","-an",
            "-filter_threads","1","-c:v","libx264","-threads","1","-preset","veryfast",
            "-crf","18","-pix_fmt","yuv420p","-movflags","+faststart","-n",temp.path]
        let file=pipe.fileHandleForWriting
        _ = fcntl(file.fileDescriptor,F_SETNOSIGPIPE,1)
        try process.run()
        do {
            for n in 0..<(scenes.count*fps*2) {
                try autoreleasepool {
                    drawFrame(g,n)
                    try file.write(contentsOf:Data(bytesNoCopy:pixels,count:count,deallocator:.none))
                }
            }
            try file.close()
        } catch {
            try? file.close()
            if process.isRunning {process.terminate()}
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus==0 else {throw error("Software movie encoding failed")}
    }

    private static func nativeMovie(_ temp:URL) throws {
        let writer=try AVAssetWriter(outputURL:temp,fileType:.mp4)
        let settings:[String:Any]=[AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:width,
            AVVideoHeightKey:height, AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:4_000_000]]
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        let attrs:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String:true]
        let adapter=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:attrs)
        guard writer.canAdd(input) else {throw error("H.264 encoder unavailable")}
        writer.add(input)
        guard writer.startWriting() else {throw writer.error ?? error("Cannot open the movie")}
        writer.startSession(atSourceTime:.zero)
        guard let pool=adapter.pixelBufferPool else {throw error("No frame pool")}
        for n in 0..<(scenes.count*fps*2) {
            let limit=Date().addingTimeInterval(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing && Date()<limit else {
                    writer.cancelWriting()
                    throw writer.error ?? error("Movie encoder stopped")
                }
                Thread.sleep(forTimeInterval:0.002)
            }
            try autoreleasepool {
                var frame:CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&frame)==kCVReturnSuccess,let frame
                else {throw error("Cannot allocate a movie frame")}
                guard CVPixelBufferLockBaseAddress(frame,[])==kCVReturnSuccess else {throw error("Frame unavailable")}
                do {
                    defer {CVPixelBufferUnlockBaseAddress(frame,[])}
                    guard let g=CGContext(data:CVPixelBufferGetBaseAddress(frame),width:width,height:height,
                        bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(frame),
                        space:rgb,bitmapInfo:format) else {throw error("Cannot draw the movie frame")}
                    drawFrame(g,n)
                }
                guard adapter.append(frame,withPresentationTime:CMTime(value:Int64(n),timescale:Int32(fps)))
                else {throw writer.error ?? error("Cannot write the movie frame")}
            }
        }
        input.markAsFinished()
        let ready=DispatchSemaphore(value:0)
        writer.finishWriting {ready.signal()}
        guard ready.wait(timeout:.now()+12) == .success,writer.status == .completed
        else {throw writer.error ?? error("Incomplete projection movie")}
    }
    private static func movie(_ url:URL) throws {
        let temp=url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".mp4")
        defer {try? FileManager.default.removeItem(at:temp)}
        let fm=FileManager.default
        let bins=["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg"]
        if let bin=bins.first(where:{fm.isExecutableFile(atPath:$0)}) {
            try softwareMovie(URL(fileURLWithPath:bin),temp)
        } else {
            try nativeMovie(temp)
        }
        if fm.fileExists(atPath:url.path) {_ = try fm.replaceItemAt(url,withItemAt:temp)}
        else {try fm.moveItem(at:temp,to:url)}
    }

    static func write(to folder:URL,includeMovie:Bool=true) throws {
        try verify()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try sheet(folder.appendingPathComponent("Wall.png"))
        if includeMovie {try movie(folder.appendingPathComponent("Wall.mp4"))}
        print("\(WallScenes.names.count-1) automatic scenes, 37 handoff styles and \(scenes.count) reactive wall scenes verified")
    }
}
