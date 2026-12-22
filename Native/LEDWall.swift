import AppKit
import CoreText
import Metal

/// One projector can keep the film while a separate screen follows the
/// lead vocal. Short phrases are lettered as a unit, so the next word
/// lighting up never reflows the previous one.
struct LEDPhrase: Equatable {
    let words:[String], split:Int, ordinal:Int
    let active:Int, attack:Float, progress:Float
    var opacity:Float

    static func read(_ rows:[Caption], at t:Double, tunak:Bool) -> Self? {
        guard let timing=Caption.current(rows,at:t) else{return nil}
        let lo=timing.index+1,words=rows[timing.index].words,end=timing.end
        var start=0, next=0
        // Hooks land on three syllables. Keep a short final word with the
        // previous syllable, and give slow lines space to breathe.
        while start<words.count {
            next=start+1
            var span=words[start].word.count
            while next<words.count {
                let length=words[next].word.count
                let prior=words[next-1]
                let breath=words[next].start-prior.end>0.32
                let join=next+1==words.count && length<=4 && !tunak
                if next-start>=4 || (next-start>=3 && !join) ||
                    (!join && span+length>15) || breath ||
                    (prior.word.hasSuffix(",") && next-start>=2) {break}
                next+=1;span+=length+1
            }
            if next==words.count || words[next].start>t {break}
            start=next
        }
        let group=words[start..<next]
        let stop=next<words.count ? words[next].start:end
        let i=group.lastIndex(where:{$0.start<=t}) ?? start
        let clean=group.map { w -> String in
            let text=w.word.trimmingCharacters(in:CharacterSet(charactersIn:",;:.，()[]{}"))
            return tunak && w.token=="toon" ? "tun":(text.isEmpty ? w.word:text)
        }
        let count=clean.reduce(0){$0+$1.count+1}
        var split=0
        if clean.count>1 && (count>=12 || (count>=8 && lo%3 != 0) || tunak) {
            var total=0,score=Int.max
            for j in 1..<clean.count {
                total+=clean[j-1].count+1
                let loss=abs(2*total-count)
                if loss<score {score=loss;split=j}
            }
        }
        let attack=clamp((t-words[i].start)/0.105)
        let endWord=min(stop,i+1<words.count ? words[i+1].start:stop)
        let width=clamp((endWord-words[i].start)*0.87,0.06,0.48)
        let progress=clamp((t-words[i].start)/width)
        // Never dip to black between consecutive syllables or groups.
        let breath=next==words.count && stop-words[next-1].end>0.12
        let opacity=breath ? clamp((stop-t)/0.095):1
        return Self(words:clean,split:split,ordinal:lo*3+start,active:i-start,
                    attack:Float(attack),progress:Float(progress),opacity:Float(opacity))
    }
}

/// Blend periodic movement in sine/cosine coordinates. Linear interpolation
/// of beat counters can turn a four-beat splice into a hundred-beat spin.
struct LEDFeed {
    let bands:Spectrum,seconds:Double,swing:SIMD4<Float>
    init(bands:Spectrum,seconds:Double,beat:Double,seed:Double) {
        self.bands=bands
        self.seconds=seconds
        let phase=beat*0.090+seed*5.62
        swing=SIMD4(Float(sin(phase)),Float(cos(phase)),Float(sin(2*phase)),Float(cos(2*phase)))
    }
    func sample(_ j:Int)->SIMD3<Double> {bands.at(max(0,seconds-Double(j)*0.067))}
}

private struct LEDExposure: Equatable {
    let width,height,track:Int
    let phrase:LEDPhrase?
    let clock,levels,show:SIMD4<Float>
    let bars:[SIMD4<Float>]
    let design,swing:SIMD4<Float>
    let lamps:FilmLamps
    let automatic:Bool
    let opening:Float
    let handoff:Double?
}

/// The LED screen has its own one-request queue and small luminance plate.
/// Sharing the movie renderer would make the two windows evict each other's
/// surfaces on every paint whenever their dimensions differ.
final class LEDWall: @unchecked Sendable {
    private let worker=DispatchQueue(label:"relay.projector.led",qos:.userInitiated)
    private let lock=NSLock()
    private var busy=false
    private var previous:(LEDExposure,CGImage,UInt64)?
    private lazy var camera=LEDProjector()
    private var lastScore:(song:Int,segment:Int,anchor:Double,period:Double,design:SIMD4<Float>)?
    // Plan a look for sixteen bars using the deck's already-decoded band
    // envelope. Changes take two beats, never a flash at a boundary.
    private func score(_ track:Int,_ seed:Double,_ t:Double,_ beat:Double,_ period:Double,
                       _ bands:Spectrum,_ program:WallProgram,_ quiet:Bool)->SIMD4<Float> {
        if program != .score || quiet {
            let id=Float(max(1,program.rawValue))
            return .init(id,id,0,Float(seed))
        }
        let segment=Int(floor(max(0,beat)/64))
        let anchor=t-beat*period
        if let saved=lastScore,saved.song==track,saved.segment==segment,
           abs(saved.anchor-anchor)<0.09,abs(saved.period-period)<0.001 {return saved.design}
        func part(_ n:Int)->(Int,Double) {
            let start=anchor+Double(n)*64*period
            var totals=SIMD3<Double>.zero,peaks=0.0,prior=0.0,features=0.0
            // Compare beat and offbeat energy so dense hi-hats, sustained
            // voices and broken bass patterns light different instruments.
            for i in 0..<128 {
                let raw=bands.at(max(0,start+Double(i)*period*0.5))
                let energy=raw*SIMD3(16.0,6.2,5.8)
                totals+=energy
                peaks+=max(0,energy.z-prior);prior=energy.z
                features+=Double(1+i%7)*(energy.x+energy.y*0.47+energy.z*0.8)
            }
            let air=totals.x/128,voice=totals.y/128,bass=totals.z/128
            let hue=(seed*0.71+features*0.002+peaks*0.025).truncatingRemainder(dividingBy:1)
            let base=Int(floor(seed*11))%4
            let choice=air>0.39 && bass>0.38 ? 3 : voice>bass*1.14 ? 2 : peaks>9.0 ? 1:4
            // Alternate the song's primary phrase with a complementary rig.
            let alternate=1+(choice+base%4)%6
            return (n%2==0 ? choice:alternate,hue)
        }
        let now=part(segment)
        let old=segment>0 ? part(segment-1):now
        let take=SIMD4<Float>(Float(now.0),Float(old.0),Float(old.1),Float(now.1))
        lastScore=(track,segment,anchor,period,take)
        return take
    }

    func warm() {worker.async {_ = self.camera}}

    @discardableResult
    func draw(_ frame:VJFrame,track:Int,seed:Double,clock:Double,beat:Double,phrase:LEDPhrase?,
              bands:Spectrum,beatLength:Double,program:WallProgram,transition:VJShot?,lamps:FilmLamps,
              feeds:(LEDFeed,LEDFeed)?,
              reduced:Bool,offline:Bool,pressure:Bool,opacity:Double=1)->Bool {
        guard opacity>0 else{return false}
        let aspect=frame.width/frame.height
        guard (0.2...6).contains(aspect) else{return false}
        let h=Int(sqrt((offline ? 921600.0:pressure ? 147456.0:518400.0)/aspect))
        let w=max(16,Int((Double(h)*aspect/16).rounded())*16)
        let p=clamp(transition?.position ?? 0),f=p*p*(3-2*p)
        let mix=transition?.bandMix ?? .zero
        // Spectrum stores treble, mids, bass, the inverse of the mixer.
        let weights=mix.w>0 && !reduced ? SIMD3<Double>(Double(mix.z),Double(mix.y),Double(mix.x)):SIMD3<Double>(repeating:f)
        let motion=reduced ? 0:beat
        let a=feeds?.0 ?? LEDFeed(bands:bands,seconds:clock,beat:motion,seed:seed)
        let swing=feeds.map {a.swing+($0.1.swing-a.swing)*Float(f)} ?? a.swing
        let history=(0..<32).map { j -> SIMD4<Float> in
            var s=a.sample(j)
            if let b=feeds?.1 {s+=(b.sample(j)-s)*weights}
            return .init(Float(clamp(s.z*6.2)),Float(clamp(s.y*7.5)),Float(clamp(s.x*17)),0)
        }
        let design=score(track,seed,clock,motion,beatLength,bands,program,reduced)
        // The reveal is baked into the LED surface. Leave an opaque handle at
        // the end so a live worker has two frames to catch up as the film ends.
        let opening:Float = reduced ? 1:Float(clamp(opacity/0.90))
        let exposure=LEDExposure(width:w,height:h,track:track,phrase:phrase,
            clock:.init(Float(motion),Float(clock),Float(seed),reduced ? 1:0),
            levels:.init(Float(frame.low),Float(frame.mid),Float(frame.high),Float(frame.cross)),
            show:.init(Float(transition?.position ?? 0),Float(transition?.seed ?? seed),
                Float(transition?.kind ?? 0),Float(transition?.to ?? 0)),bars:history,design:design,
            swing:swing,lamps:lamps,automatic:program == .score && !reduced,opening:opening,handoff:transition?.id)
        let image:CGImage?
        var coverage=opening
        if offline {
            image=worker.sync {autoreleasepool{camera?.image(exposure)}}
        } else {
            lock.lock()
            let cached=previous
            let submit = !busy && exposure != cached?.0
            if submit {busy=true}
            lock.unlock()
            if submit {
                worker.async { [self] in
                    let picture=autoreleasepool{camera?.image(exposure)}
                    lock.lock()
                    if let picture {previous=(exposure,picture,DispatchTime.now().uptimeNanoseconds)}
                    busy=false
                    lock.unlock()
                }
            }
            guard let cached else{return false}
            // Both the vocal pivot and release of a loop can jump the deck
            // clock before the worker finishes the next surface. Bridge at
            // most two frames, only during this handoff or on its last deck.
            let pivot=exposure.handoff != nil && cached.0.handoff==exposure.handoff
            let landing=exposure.handoff==nil && cached.0.handoff != nil && cached.0.show.x>=0.95 &&
                cached.0.track==track
            let bridge=(pivot || landing) && cached.0.width==w && cached.0.height==h &&
                DispatchTime.now().uptimeNanoseconds < cached.2+83_000_000
            let dt=abs(cached.0.clock.y-exposure.clock.y)
            guard bridge || (cached.0.track==track && dt<0.25 &&
                  (cached.0.phrase?.words==phrase?.words || dt<0.08)) else{return false}
            // A half-open wall always needs the film beneath it. Never use
            // the cached transparency alone after a seek to full screen.
            if opacity>=1 && cached.0.opening<1 {return false}
            coverage=cached.0.opening
            image=cached.1
        }
        guard let image else{return false}
        // Let a fading wall reach zero even if the last worker frame is late.
        let alpha=reduced ? opacity:min(1,Double(opening)/max(0.00001,Double(coverage)))
        StageFilm.present(image,in:frame,opacity:alpha)
        return true
    }
}

private final class LEDProjector {
    private let lighting=FilmLighting()
    private let panels=FilmPanels()
    private let device:MTLDevice,queue:MTLCommandQueue,pipeline:MTLComputePipelineState
    private let space=CGColorSpaceCreateDeviceRGB()
    private let ink:MTLTexture,plate:CGContext
    private let faces=["Arial-Black","HelveticaNeue-CondensedBlack","DINCondensed-Bold","AvenirNextCondensed-Heavy","InstrumentSerif-Italic"].map {
        CTFontCreateWithName($0 as CFString,228,nil)
    }
    private var lastFace = -1
    private var wordBounds=[SIMD4<Float>](repeating:.zero,count:4)
    private var lineKey=[String](),lastSplit=0
    private let width=1280,height=720
    init?() {
        guard let d=MTLCreateSystemDefaultDevice(),let q=d.makeCommandQueue(),
              let url=Bundle.main.url(forResource:"diode",withExtension:"metal",subdirectory:"Projector"),
              let text=try? String(contentsOf:url,encoding:.utf8) else{return nil}
        device=d;queue=q
        do {
            let lib=try d.makeLibrary(source:text,options:nil)
            guard let function=lib.makeFunction(name:"diode") else{return nil}
            pipeline=try d.makeComputePipelineState(function:function)
        } catch {NSLog("LED pass unavailable. %@",String(describing:error));return nil}
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r8Unorm,width:width,height:height,mipmapped:false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let texture=d.makeTexture(descriptor:desc),
              let layer=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                 space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return nil}
        ink=texture;plate=layer
        plate.textMatrix = .identity
    }

    private func letters(_ title:LEDPhrase,face:Int) {
        if lineKey==title.words && lastSplit==title.split && lastFace==face {return}
        lastFace=face
        let typeface=faces[face]
        guard let bytes=plate.data else{return}
        lineKey=title.words;lastSplit=title.split
        plate.setFillColor(gray:0,alpha:1)
        plate.fill(CGRect(x:0,y:0,width:width,height:height))
        let attrs=[NSAttributedString.Key(kCTFontAttributeName as String):typeface as Any,
                   NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true as Any]
        let brush=face==4
        let runs=title.words.map { w -> (CTLine,Double) in
            let text=brush ? w:w.uppercased()
            let line=CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:attrs))
            return (line,CTLineGetTypographicBounds(line,nil,nil,nil))
        }
        let top=title.split>0 ? title.split:runs.count
        let gap=brush ? 46.0:60.0
        func length(_ range:Range<Int>)->Double {range.reduce(-gap){$0+runs[$1].1+gap}}
        let longest=max(length(0..<top),length(top..<runs.count))
        let scale=min(title.split>0 ? (brush ? 1.04:1.17):(brush ? 1.5:1.68),
                      (brush ? 1024:1106)/max(1,longest))
        func row(_ range:Range<Int>,_ y:Double){
            if range.isEmpty {return}
            var x = -length(range)/2
            plate.saveGState();defer{plate.restoreGState()}
            plate.translateBy(x:640,y:y)
            plate.scaleBy(x:scale,y:scale)
            for i in range {
                // Encode a stable word number into the mask. Changing the
                // active syllable only updates uniforms, never the plate.
                let (line,w)=runs[i]
                plate.setFillColor(gray:brush ? 1:Double(i+1)/4,alpha:1)
                let bounds=CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
                let baseline=brush ? -CTFontGetCapHeight(typeface)*0.42 : -bounds.midY
                plate.textPosition=CGPoint(x:x,y:baseline)
                CTLineDraw(line,plate)
                if brush && i<wordBounds.count {
                    let sx=Float(scale/Double(width)),sy=Float(scale/Double(height))
                    let left=Float(0.5)+Float(x)*sx,base=1-Float(y)/Float(height)-Float(baseline)*sy
                    wordBounds[i] = SIMD4<Float>(left+Float(bounds.minX)*sx,left+Float(bounds.maxX)*sx,
                                                base-Float(bounds.maxY)*sy,base-Float(bounds.minY)*sy)
                }
                x+=w+gap
            }
        }
        let step=title.split>0 ? min(137,120*scale):0
        row(0..<top,360+step)
        row(top..<runs.count,360-step)
        ink.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:bytes,bytesPerRow:width)
    }

    func image(_ e:LEDExposure)->CGImage? {
        let w=e.width,h=e.height
        guard let output=device.makeBuffer(length:w*h*4,options:.storageModeShared),
              let commands=queue.makeCommandBuffer(),let encoder=commands.makeComputeCommandEncoder()
        else{return nil}
        // Both deck clocks run during an exchange. A common view at the
        // midpoint hides changes of vocalist, rig and phrase number.
        let move=Int(e.show.z)
        let position=min(e.show.x,1-e.show.x)
        let progress:Float=e.automatic ? min(1,max(0,(position-0.055)/0.29)):0
        let amount=progress*progress*(3-2*progress)
        let bridge:Float
        switch move {
        case 1,7,8,9,11,13,15,18,22,26,28,30,31,33:bridge=5
        default:bridge=6
        }
        // A visual bridge must not change the typeface mid-word.
        let face=min(4,max(0,Int(e.design.x)-1))
        var title=SIMD4<Float>.zero,sweep=SIMD4<Float>.zero
        if let phrase=e.phrase {
            letters(phrase,face:face)
            title = .init(Float(phrase.active+1),face==4 ? phrase.progress:phrase.attack,phrase.opacity,Float(phrase.ordinal))
            if face==4 && wordBounds.indices.contains(phrase.active) {sweep=wordBounds[phrase.active]}
        }
        let light=lighting.light(e.lamps)
        let glass=e.design.x==6 || e.design.y==6 || (amount>0 && bridge==6)
        let cells=glass ? panels.read(e.lamps,kind:move,reverse:e.show.w<0.5):FilmPanels.dark
        cells.withUnsafeBytes{encoder.setBytes($0.baseAddress!,length:$0.count,index:2)}
        let size=SIMD4<Float>(Float(w),Float(h),e.automatic ? 1:0,e.opening)
        let relay=SIMD4<Float>(bridge,amount,Float(face),0)
        let inputs=[size,e.clock,e.levels,e.show,title,e.design,light.color,light.focus,sweep,e.swing,relay]+e.bars
        inputs.withUnsafeBytes{encoder.setBytes($0.baseAddress!,length:$0.count,index:0)}
        encoder.setTexture(ink,index:0)
        encoder.setBuffer(output,offset:0,index:1)
        encoder.setComputePipelineState(pipeline)
        encoder.dispatchThreads(.init(width:w,height:h,depth:1),threadsPerThreadgroup:.init(width:16,height:8,depth:1))
        encoder.endEncoding()
        commands.commit();commands.waitUntilCompleted()
        guard commands.status == .completed else{return nil}
        let owner=Unmanaged.passRetained(output as AnyObject)
        guard let provider=CGDataProvider(dataInfo:owner.toOpaque(),data:output.contents(),size:w*h*4,
            releaseData:{ p,_,_ in if let p { Unmanaged<AnyObject>.fromOpaque(p).release() } })
        else {owner.release();return nil}
        let alpha:CGImageAlphaInfo=e.opening<1 ? .premultipliedFirst:.noneSkipFirst
        return CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:space,
            bitmapInfo:[.byteOrder32Little,CGBitmapInfo(rawValue:alpha.rawValue)],
            provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}
