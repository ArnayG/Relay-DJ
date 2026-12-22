import AVFoundation
import Metal
import CoreVideo

/// One reader per local video edit, each mapped to its own album clock.
/// AVAssetReader never opens an audio output. The film worker owns the reader,
/// its pixel-buffer views and the short history used by the exposure pass.
final class DakitiFootage {
    static let source = Bundle.main.bundleURL.deletingLastPathComponent()
        .appendingPathComponent(".build/dakiti-cut/Original.mp4")
    static let installed = (try? source.resourceValues(forKeys:[.fileSizeKey]).fileSize)==27_036_965
    static let tunakURL=Bundle.main.bundleURL.deletingLastPathComponent()
        .appendingPathComponent(".build/tunak/Original.mp4")
    static let tunakInstalled = (try? tunakURL.resourceValues(forKeys:[.fileSizeKey]).fileSize)==12_666_936
    static let holiURL=dataRoot.appendingPathComponent("balam/Original.mp4")
    static let holiInstalled = (try? holiURL.resourceValues(forKeys:[.fileSizeKey]).fileSize)==59_369_598
    private let tunak,holi:Bool
    private let library:LibraryFilm?
    private let asset:AVURLAsset
    private let track:AVAssetTrack
    private let cache:CVMetalTextureCache
    private var reader:AVAssetReader?
    private var output:AVAssetReaderTrackOutput?
    private struct Exposure {
        let time:Double
        let sample:CMSampleBuffer
        let surface:CVMetalTexture
        let texture:MTLTexture
        let tones:[Int]
    }
    private var ring=[Exposure]()
    // Use the presentation time of the actual decoded image. A hold or a
    // shortened edit can move quite differently from the deck's counter.
    var decodedTime:Double? {ring.last?.time}
    private let frame:Double
    private var last = -1.0

    init?(_ device:MTLDevice,tunak:Bool=false,holi:Bool=false,library:LibraryFilm?=nil) {
        guard library != nil || (holi ? Self.holiInstalled:tunak ? Self.tunakInstalled:Self.installed) else{return nil}
        self.library=library
        self.tunak=tunak;self.holi=holi
        frame=library.map{1/$0.fps} ?? (holi || tunak ? 0.04:1001.0/24000)
        let asset=AVURLAsset(url:library?.url ?? (holi ? Self.holiURL:tunak ? Self.tunakURL:Self.source))
        guard let video=asset.tracks(withMediaType:.video).first else{return nil}
        if let film=library {
            guard film.valid,video.naturalSize==CGSize(width:film.width,height:film.height),
                  abs(video.timeRange.duration.seconds-film.length)<0.35 else{return nil}
        } else {
            guard abs(video.nominalFrameRate-Float(1/frame))<0.02,
                  video.naturalSize==(tunak ? CGSize(width:480,height:360):CGSize(width:1280,height:720)),
                  abs(asset.duration.seconds-(holi ? 259.669:tunak ? 256.46:213.97))<0.2 else{return nil}
        }
        var tex:CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil,nil,device,nil,&tex)==kCVReturnSuccess,let tex else{return nil}
        self.asset=asset;track=video;cache=tex
    }

    private func restart(_ seconds:Double)->Bool {
        reader?.cancelReading()
        ring.removeAll(keepingCapacity:true)
        last = -1
        guard let reader=try? AVAssetReader(asset:asset) else{return false}
        let output=AVAssetReaderTrackOutput(track:track,outputSettings:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String:true,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]])
        output.alwaysCopiesSampleData=false
        guard reader.canAdd(output) else{return false}
        reader.add(output)
        let start=CMTime(seconds:max(0,seconds-6.5*frame),preferredTimescale:24000)
        reader.timeRange=CMTimeRange(start:start,end:asset.duration)
        guard reader.startReading() else{return false}
        self.reader=reader;self.output=output
        return true
    }

    private func advance()->Bool {
        guard let sample=output?.copyNextSampleBuffer(),let pixels=CMSampleBufferGetImageBuffer(sample) else{return false}
        let w=CVPixelBufferGetWidth(pixels),h=CVPixelBufferGetHeight(pixels)
        var surface:CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil,cache,pixels,nil,.bgra8Unorm,w,h,0,&surface)==kCVReturnSuccess,
              let surface,let texture=CVMetalTextureGetTexture(surface) else{return false}
        // Discard trails at an edit. Sample a sparse grid on the decode queue
        // so no readback from Metal or full-resolution image comparison is needed.
        guard CVPixelBufferLockBaseAddress(pixels,.readOnly)==kCVReturnSuccess else{return false}
        defer{CVPixelBufferUnlockBaseAddress(pixels,.readOnly)}
        guard let base=CVPixelBufferGetBaseAddress(pixels) else{return false}
        let stride=CVPixelBufferGetBytesPerRow(pixels)
        var tones=[Int]();tones.reserveCapacity(144)
        for y in 0..<9 {
            let row=base.advanced(by:((2*y+1)*h/18)*stride).assumingMemoryBound(to:UInt8.self)
            for x in 0..<16 {
                let i=4*((2*x+1)*w/32)
                tones.append((Int(row[i])+2*Int(row[i+1])+Int(row[i+2]))/4)
            }
        }
        if let prev=ring.last {
            let change=zip(tones,prev.tones).reduce(0){$0+abs($1.0-$1.1)}
            if change>tones.count*32 {ring.removeAll(keepingCapacity:true)}
        }
        if ring.count>=7 {ring.removeFirst()}
        ring.append(Exposure(time:CMSampleBufferGetPresentationTimeStamp(sample).seconds,
                             sample:sample,surface:surface,texture:texture,tones:tones))
        return true
    }

    // Preserve both acoustic matches. During the lighting-only measures,
    // advance the decoder through just the 46 intervening source frames.
    // The return is already primed without a seek or a replay of the intro.
    static func tunakClock(_ time:Double)->Double {
        if time<2.706 {return 0}
        if time<173 {return max(0,time-2.706-0.000026*time)}
        if time<216.4 {
            let first=173-2.706-0.000026*173,last=216.4-44.271-0.00002*0.4
            return first+(last-first)*(time-173)/43.4
        }
        let clock=time-44.271-0.00002*(time-216)
        // The single fades earlier. Let the final tableau settle once.
        return clock<250.5 ? clock:min(254.05,250.5+(clock-250.5)*0.425)
    }

    // The 25 fps single runs 25/24 as fast as the album. The second
    // refrain is shortened, and the drum break loses another eight seconds.
    // Keep a single forward camera move through the two missing phrases.
    // Develop the cut into airborne pigment rather than repeating the dance.
    static func holiClock(_ t:Double)->Double {
        let source:Double
        switch t {
        case ..<21.28:source=t*(21.28+6.124)/21.28
        case ..<160.78:source=t+6.124
        case ..<177.78:source=166.904+(t-160.78)/17
        case ..<181.28:source=t-9.876
        case ..<189.28:source=171.404+(t-181.28)*(1.99/8)
        case ..<283.28:source=t-15.886
        default:source=267.394+(t-283.28)*0.515
        }
        return clamp(source*0.96,0,259.50)
    }

    func frames(at time:Double)->[MTLTexture]? {
        // Cross-correlation of 17 separate windows gave the same offset.
        let target=library != nil ? time:(holi ? Self.holiClock(time):tunak ? Self.tunakClock(time):time+0.256625)
        if ring.isEmpty || target<last-0.001 || target-last>min(0.32,12*frame) {
            guard restart(target) else{return nil}
        }
        last=target
        for _ in 0..<20 {
            if let current=ring.last, current.time>=target-frame*0.5 {break}
            if !advance(){ring.removeAll();return nil}
        }
        guard let now=ring.last,abs(now.time-target)<frame*1.1 else{return nil}
        let back=library == nil ? [0,2,5]:[0,Int((0.08/frame).rounded()),min(6,Int((0.20/frame).rounded()))]
        return back.map{ring[max(0,ring.count-1-$0)].texture}
    }
}
