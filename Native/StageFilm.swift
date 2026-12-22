import CoreGraphics
import Foundation
import Metal

/// Real-time projection supplies an already-completed frame to the existing
/// compositor. No audio thread, draw callback or display timer waits for Metal.
/// Export and visual checks can explicitly ask for the exact requested frame.
enum StageFilm {
    // Only used by the synchronous offline renderer. The bilingual artwork
    // has its own word clock on the film worker, separate from other titles.
    final class InkProof:Equatable {
        var visible=false
        static func ==(a:InkProof,b:InkProof)->Bool {a===b}
    }
    // Only the native film worker can receive an optional local lyric plate.
    struct Look: Equatable {
        var lens=SIMD4<Float>.zero
        var key=SIMD4<Float>.zero
        var fill=SIMD4<Float>.zero
        var air=SIMD4<Float>.zero
        var lettering:DakitiLettering?=nil
        var lyricReference:String?=nil
        var bilingualProof:InkProof?=nil
        var softness:Float=0
    }
    struct Splice:Equatable {
        let scene:Int
        let transport,levels,control,pad,bandMix:SIMD4<Float>
        let look:Look
        init(_ layer:VJFrame,scene:Int,beat:Double,hit:Double,shot:VJShot,look:Look) {
            self.scene=scene;self.look=look
            transport = .init(Float(layer.t),Float(beat),Float(hit),Float(layer.cross))
            levels = .init(Float(layer.low),Float(layer.mid),Float(layer.high),Float(layer.pulse))
            control = .init(Float(shot.position),Float(shot.kind),Float(shot.seed),Float(shot.beats))
            pad=shot.pad;bandMix=shot.bandMix
        }
    }
    // Scene numbers 29–31, 40–41 and 43 are hosted by the WebGPU projector.
    fileprivate static let programs:[Int:(name:String,source:String)] = [
        25:("sodiumHall",sodium),26:("helix",helix),27:("caldera",caldera),28:("sounding",sounding),
        32:("arrayHall",arrayHall),33:("breakwater",breakwater),34:("nightRun",nightRun),
        35:("sirocco",sirocco),36:("cloudNine",cloudNine),37:("oldGrowth",oldGrowth),
        38:("deepCut",deepCut),39:("kiln",kiln),
        44:("encore",encore),45:("cove",cove),46:("marigold",marigold),
        lyricID:("lyricExposure",lyricExposure),
        -3:("lyricExposure",""),-4:("lyricExposure","")
    ]
    private static let screen = FilmScreen()
    static func warm() { FilmLibrary.shared.refresh(); screen.warm() }
    static func prepare(_ scene:Int,at seconds:Double) {screen.prepare(scene,at:seconds)}

    /// Overbank uses ride = (night, light hue, extra bank, lap offset).
    /// Bank is signed. Set the other three controls between zero and one.
    @discardableResult
    static func draw(_ frame:VJFrame,_ scene:Int,_ beat:Double,_ hit:Double,
                     offline:Bool=false,pressure:Bool=false,ride:SIMD4<Float> = .zero,look:Look = Look(),splice:Splice?=nil) -> Bool {
        guard let still=image(frame,scene,beat,hit,offline:offline,pressure:pressure,ride:ride,look:look,splice:splice) else{return false}
        present(still,in:frame)
        return true
    }

    static func present(_ still:CGImage,in frame:VJFrame,opacity:Double=1) {
        let g=frame.g
        g.saveGState()
        g.setBlendMode(.normal)
        if opacity<1 {g.setAlpha(opacity)}
        g.interpolationQuality = .low
        g.draw(still,in:CGRect(x:-frame.width/2,y:-frame.height/2,width:frame.width,height:frame.height))
        g.restoreGState()
    }

    static func image(_ frame:VJFrame,_ scene:Int,_ beat:Double,_ hit:Double,
                      offline:Bool,pressure:Bool,ride:SIMD4<Float> = .zero,look:Look,splice:Splice?=nil)->CGImage? {
        guard scene <= -100 || scene == -7 || scene == -6 || scene == -5 || programs[scene] != nil || scene==StageFilmCoaster.scene,frame.width>0,frame.height>0 else{return nil}
        let g=frame.g,aspect=frame.width/frame.height
        guard aspect.isFinite,(0.15...8).contains(aspect) else{return nil}
        let pixels=frame.height*hypot(g.ctm.c,g.ctm.d)
        guard pixels>0 else{return nil}
        let budget=offline ? 1280.0*720.0:(pressure ? 512.0*288.0:768.0*432.0)
        let cap=sqrt(budget/aspect)
        // A moving wipe or the lens breathing on the beat must not cause
        // per-frame texture allocations. Use stable tiers for tiny previews.
        let h=min(cap,pixels<220 ? 192:(pixels<425 ? 360:cap))
        let w=max(16,Int((h*aspect/16).rounded())*16),height=max(8,Int(h.rounded()))
        let request=FilmRequest(scene:scene,width:w,height:height,
          transport:.init(Float(frame.t),Float(beat),Float(hit),Float(frame.cross)),
          levels:.init(Float(frame.low),Float(frame.mid),Float(frame.high),Float(frame.pulse)),
          ride:scene==StageFilmCoaster.scene ? ride:.zero,look:look,splice:splice)
        return screen.picture(request,offline:offline,pressure:pressure)
    }
}

private struct FilmRequest: Equatable {
    let scene,width,height:Int
    var transport,levels:SIMD4<Float>
    let ride:SIMD4<Float>
    let look:StageFilm.Look
    var splice:StageFilm.Splice?=nil
}

private final class FilmScreen: @unchecked Sendable {
    private let worker=DispatchQueue(label:"relay.projector.film",qos:.userInitiated)
    // Only the worker creates or touches the Metal resources.
    private lazy var camera=FilmCamera()
    private let lock=NSLock()
    private var started=false
    private var pending=Set<Int>()
    private var deadlines=[Int:UInt64]()
    private var images=[Int:(FilmRequest,CGImage)]()
    private var recentFilms=[Int]()
    private var priming=Set<Int>()
    private var lastSplice:(scene:Int,at:UInt64)?
    private var loopLanding:(scene:Int,at:UInt64)?

    func warm() {
        lock.lock()
        defer {lock.unlock()}
        if started {return}
        started=true
        worker.async {_ = self.camera}
    }

    func prepare(_ scene:Int,at seconds:Double) {
        guard scene <= -5,seconds.isFinite,seconds>=0 else{return}
        lock.lock()
        let prime=priming.count<2 && priming.insert(scene).inserted
        lock.unlock()
        if prime {
            worker.async { [self] in
                autoreleasepool {camera?.prime(scene,at:seconds)}
                lock.lock();priming.remove(scene);lock.unlock()
            }
        }
    }

    // Called with the image lock held. Retain at most two library plates.
    private func publish(_ request:FilmRequest,_ image:CGImage) {
        let id=request.scene
        images[id]=(request,image)
        if id <= -100 {
            recentFilms.removeAll{$0==id}
            recentFilms.append(id)
            while recentFilms.count>2 {
                let expired=recentFilms.removeFirst()
                images.removeValue(forKey:expired)
                deadlines.removeValue(forKey:expired)
            }
        }
    }

    func picture(_ request:FilmRequest,offline:Bool,pressure:Bool)->CGImage? {
        if offline {
            return worker.sync {autoreleasepool{camera?.shoot(request)}}
        }
        let id=request.scene
        lock.lock()
        let cached=images[id]
        // At most one request per scene can be on deck. A slow display
        // drops work instead of queuing a trail of late beats.
        // Retain cadence across vsync jitter. Testing each interval against
        // the last actual submission would skip many 33.3 ms display ticks.
        let now=DispatchTime.now().uptimeNanoseconds
        let freshSplice=lastSplice.map{$0.scene==id && now < $0.at+160_000_000} ?? false
        let landedOnLoop=loopLanding.map{$0.scene==id && now < $0.at+95_000_000} ?? false
        let deadline=deadlines[id] ?? now
        let due=now+1_500_000>=deadline
        let submit=due && cached?.0 != request && pending.insert(id).inserted
        if submit {
            let period:UInt64=pressure ? 66_666_667:33_333_334
            deadlines[id]=(now>deadline+period ? now:deadline)+period
        }
        lock.unlock()
        if submit {
            worker.async { [self] in
                let image=autoreleasepool {camera?.shoot(request)}
                lock.lock()
                if let image {
                    if loopLanding?.scene==id {loopLanding=nil}
                    publish(request,image)
                    if let peer=request.splice {
                        lastSplice=(id,DispatchTime.now().uptimeNanoseconds)
                        // A completed dissolve is also a valid first frame of B.
                        // Carry it through the one display tick before the new
                        // owner's first solo exposure, including a cold B deck.
                        if peer.control.x>=0.96 {
                            let handoff=FilmRequest(scene:peer.scene,width:request.width,height:request.height,
                                transport:peer.transport,levels:peer.levels,ride:.zero,look:peer.look)
                            publish(handoff,image)
                            if peer.control.y==16 {loopLanding=(peer.scene,DispatchTime.now().uptimeNanoseconds)}
                        }
                    }
                }else if id <= -100 { deadlines.removeValue(forKey:id) }
                pending.remove(id)
                lock.unlock()
            }
        }
        // A different hook or a seek must never display the last exposure
        // left in the lyric camera. The normal scene stays up until ready.
        if id > -5,id<StageFilm.lyricID,let old=cached?.0,old.look.air.y != request.look.air.y {return nil}
        if id <= -5,let old=cached?.0,abs(old.look.air.z-request.look.air.z)>0.42 {
            // Both video clocks wrap on a Loop Swap. Keep the previous
            // composite through the decoder seek, never a generic scene.
            if landedOnLoop,request.splice==nil {return cached?.1}
            guard freshSplice,let before=old.splice,let after=request.splice,
                  before.scene==after.scene,before.control.y==16,after.control.y==16,
                  before.control.z==after.control.z,
                  abs(before.control.x-after.control.x)<0.05 else{return nil}
        }
        if let old=cached?.0,let prior=old.splice {
            if let peer=request.splice {
                guard peer.scene==prior.scene,abs(peer.control.x-prior.control.x)<0.32 else{return nil}
            } else if prior.control.x>0.15 {return nil}
        }
        if id==StageFilm.lyricID,let old=cached?.0 {
            guard old.look.air.x==request.look.air.x,old.look.air.y==request.look.air.y,
                  old.look.key==request.look.key,abs(old.look.air.z-request.look.air.z)<0.21 else{return nil}
        }
        return cached?.1
    }
}

private final class FilmCamera {
    private let device:MTLDevice,queue:MTLCommandQueue
    private let world:[Int:MTLComputePipelineState],bloom,printFilm:MTLComputePipelineState
    private let noise:MTLTexture
    private let space=CGColorSpaceCreateDeviceRGB()
    private var light,halo,glare:MTLTexture?
    private var harbor:MTLTexture?
    private var plateA,plateB:MTLTexture?
    private var splicePass:MTLComputePipelineState?
    private lazy var pen=DakitiPen(device)
    private lazy var recording=DakitiFootage(device)
    private lazy var holiFilm=DakitiFootage(device,holi:true)
    // The film worker only looks up precomputed focus marks. A seek or
    // an album-only reprise always resolves the original shot's coordinates.
    private lazy var holiFocus:[SIMD8<Float>] = {
        let url=dataRoot.appendingPathComponent("balam/focus-v1.json")
        guard let rows=decodeLocal([[Float]].self,at:url),(6470...6510).contains(rows.count),
              rows.allSatisfy({$0.count==8}) else{return []}
        return rows.map{SIMD8<Float>($0)}
    }()
    private lazy var holiPen=HoliPen(device)
    private lazy var tunakFilm=DakitiFootage(device,tunak:true)
    private lazy var tunakFocus=FocusSheet(LibraryFilm.root.appendingPathComponent("camera/tunak.bin"),count:6409)
    private lazy var brush=GestureInk(device)
    private lazy var tide=GestureSheet("dakiti",source:DakitiFootage.source)
    private lazy var petals=GestureSheet("holi",source:DakitiFootage.holiURL)
    private lazy var silk=GestureSheet("tunak",source:DakitiFootage.tunakURL)
    private struct Cut {
        let film:LibraryFilm,reader:DakitiFootage,sheet:FocusSheet
        let gesture:GestureSheet?
    }
    // Keep just the two visible cuts. A changed catalog never hands frames
    // from the previous edition of the same recording to a replacement.
    private var cuts=[Cut]()
    private func cut(_ id:Int) -> Cut? {
        guard let item=FilmLibrary.shared.scene(id) else{return nil}
        if let i=cuts.firstIndex(where:{$0.film.scene==id}) {
            let prior=cuts.remove(at:i)
            if prior.film.videoID==item.videoID,prior.film.videoTime==item.videoTime,
               prior.film.screening==item.screening {
                cuts.append(prior);return prior
            }
        }
        if cuts.count>=2 {cuts.removeFirst()}
        guard let reader=DakitiFootage(device,library:item),
              let sheet=FocusSheet(item.cameraURL,count:item.frameCount) else{return nil}
        let gesture=item.printedWords ? nil:GestureSheet(item.videoID,source:item.url)
        let next=Cut(film:item,reader:reader,sheet:sheet,gesture:gesture)
        cuts.append(next)
        return next
    }
    private var exposure:MTLComputePipelineState?
    private lazy var coaster=StageFilmCoaster(device)

    func prime(_ scene:Int,at seconds:Double) {
        switch scene {
        case ...(-100):
            if let item=cut(scene) {_ = item.reader.frames(at:item.film.exposure(seconds).seconds)}
        case -5:_ = recording?.frames(at:seconds)
        case -6:_ = tunakFilm?.frames(at:seconds)
        case -7:_ = holiFilm?.frames(at:seconds)
        default:break
        }
    }

    init?() {
        guard let device=MTLCreateSystemDefaultDevice(),let queue=device.makeCommandQueue() else{return nil}
        self.device=device
        self.queue=queue
        do {
            let programs=StageFilm.programs.sorted { $0.key < $1.key }
            let code=([StageFilm.optics,StageFilm.laserRig]+programs.map { $0.value.source }).joined(separator:"\n")
            let library=try device.makeLibrary(source:code,options:nil)
            func pass(_ name:String)throws->MTLComputePipelineState {
                guard let f=library.makeFunction(name:name) else {
                    throw NSError(domain:"StageFilm",code:1,userInfo:[NSLocalizedDescriptionKey:name])
                }
                return try device.makeComputePipelineState(function:f)
            }
            var compiled=[String:MTLComputePipelineState]()
            var pipelines=try StageFilm.programs.mapValues { source in
                if let known=compiled[source.name] {return known}
                let pipeline=try pass(source.name)
                compiled[source.name]=pipeline
                return pipeline
            }
            // Compile the song separately so a bad film cannot take the wall down.
            if let path=Bundle.main.url(forResource:"dakiti",withExtension:"metal",subdirectory:"Projector") {
                do {
                    let text=try String(contentsOf:path,encoding:.utf8)
                    let film=try device.makeLibrary(source:StageFilm.optics+"\n"+text,options:nil)
                    if let kernel=film.makeFunction(name:"dakiti") {
                        pipelines[-5]=try device.makeComputePipelineState(function:kernel)
                    }
                }catch{NSLog("DÁKITI camera unavailable. %@",String(describing:error))}
            }
            if DakitiFootage.tunakInstalled,let url=Bundle.main.url(forResource:"tunak",withExtension:"metal",subdirectory:"Projector"){
                do {
                    let src=try String(contentsOf:url,encoding:.utf8)
                    let shader=try device.makeLibrary(source:StageFilm.optics+"\n"+src,options:nil)
                    if let fn=shader.makeFunction(name:"tunakPrint") {
                        pipelines[-6]=try device.makeComputePipelineState(function:fn)
                    }
                }catch{NSLog("Tunak print unavailable. %@",String(describing:error))}
            }
            if DakitiFootage.holiInstalled,let url=Bundle.main.url(forResource:"holi",withExtension:"metal",subdirectory:"Projector") {
                do {
                    let src=try String(contentsOf:url,encoding:.utf8)
                    let shader=try device.makeLibrary(source:StageFilm.optics+"\n"+src,options:nil)
                    if let fn=shader.makeFunction(name:"gulal") {
                        pipelines[-7]=try device.makeComputePipelineState(function:fn)
                    }
                }catch{NSLog("Gulal print unavailable. %@",String(describing:error))}
            }
            if let url=Bundle.main.url(forResource:"negative",withExtension:"metal",subdirectory:"Projector") {
                do {
                    let src=try String(contentsOf:url,encoding:.utf8)
                    let shader=try device.makeLibrary(source:StageFilm.optics+"\n"+src,options:nil)
                    if let fn=shader.makeFunction(name:"relaySplice") {
                        splicePass=try device.makeComputePipelineState(function:fn)
                    }
                    if let fn=shader.makeFunction(name:"negativePrint") {
                        pipelines[LibraryFilm.shader]=try device.makeComputePipelineState(function:fn)
                    }
                }catch{NSLog("Library exposure unavailable. %@",String(describing:error))}
            }
            world=pipelines
            if DakitiFootage.installed,
               let url=Bundle.main.url(forResource:"dakiti-exposure",withExtension:"metal",subdirectory:"Projector") {
                do {
                    let source=try String(contentsOf:url,encoding:.utf8)
                    let lib=try device.makeLibrary(source:StageFilm.optics+"\n"+source,options:nil)
                    if let fx=lib.makeFunction(name:"dakitiExposure") {
                        exposure=try device.makeComputePipelineState(function:fx)
                    }
                }catch{NSLog("DÁKITI exposure unavailable. %@",String(describing:error))}
            }
            bloom=try pass("bloom")
            printFilm=try pass("printFilm")
        } catch {
            NSLog("Projector shaders unavailable. %@",String(describing:error))
            return nil
        }
        // Repeatable filtered noise, shared by weather, cast surfaces and
        // mineral detail. Its generation never touches a playback callback.
        let size=512
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:size,height:size,mipmapped:false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let source=device.makeTexture(descriptor:desc) else{return nil}
        var grain=[UInt32](repeating:0,count:size*size)
        var s:UInt32=0xbe71_9e13
        for i in grain.indices {
            s ^= s << 13
            s ^= s >> 17
            s ^= s << 5
            grain[i]=s
        }
        grain.withUnsafeBytes {p in
            source.replace(region:MTLRegionMake2D(0,0,size,size),mipmapLevel:0,
                           withBytes:p.baseAddress!,bytesPerRow:4*size)
        }
        noise=source
    }

    private func surface(_ w:Int,_ h:Int)->MTLTexture? {
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:w,height:h,mipmapped:false)
        desc.usage=[.shaderRead,.shaderWrite]
        desc.storageMode = .private
        return device.makeTexture(descriptor:desc)
    }

    private func expose(_ frame:FilmRequest,into light:MTLTexture,on commands:MTLCommandBuffer)->Bool {
        let library=frame.scene <= -100
        let kernelID=library ? LibraryFilm.shader:frame.scene
        guard frame.scene==StageFilmCoaster.scene || world[kernelID] != nil else{return false}
        let w=frame.width,h=frame.height
        let fromFile=frame.scene == -5 && DakitiFootage.installed
        let paired=frame.scene == -6 || frame.scene == -7
        let reel=library ? cut(frame.scene):nil
        let time=Double(frame.look.air.z)
        let source=reel?.film.exposure(time)
        let reader=library ? reel?.reader:(frame.scene == -7 ? holiFilm:paired ? tunakFilm:(fromFile ? recording:nil))
        let history=reader?.frames(at:source?.seconds ?? time)
        if (paired || library) && history==nil {return false}
        if fromFile && (exposure==nil || history==nil) {return false}
        if fromFile && (harbor?.width != w || harbor?.height != h) {
            harbor=surface(w,h)
        }
        let parameters=SIMD8<Float>(lowHalf:frame.transport,highHalf:frame.levels)
        if frame.scene==StageFilmCoaster.scene {
            guard coaster?.encode(commands,light,noise,parameters,frame.ride)==true else{return false}
        }
        guard let encoder=commands.makeComputeCommandEncoder() else{return false}
        var look=frame.look
        if let source {look.lens.w=source.veil}
        // This label edition includes a second, burned-in caption track.
        // Keep the frame above its baseline so the handwritten line stands alone.
        if reel?.film.videoID=="9SDhd0fXudA" {look.fill.w=0.795}
        if reel?.film.videoID=="wMMXhSaFesk" {look.fill.w=0.813}
        if reel?.film.printedWords==true {look.fill.w = -1;look.lettering=nil}
        if let text=look.lettering,let anchor=text.anchor {
            let samples=[0.0,0.45,0.94].compactMap { d -> FilmFocus? in
                if let reel {return reel.sheet.at(reel.film.exposure(anchor+d).seconds)}
                return tunakFocus?.at(DakitiFootage.tunakClock(anchor+d))
            }
            let aspect=reel.map{Double($0.film.width)/Double($0.film.height)} ?? (4.0/3.0)
            let placed=text.placed(samples,aspect:aspect)
            look.lettering=frame.scene == -6 ? TunakInk.placed(placed):placed
            look.air.w=Float((look.lettering?.y ?? 560)/720)
        }
        let uniforms=[frame.transport,frame.levels,look.lens,look.key,look.fill,look.air]
        encoder.setBytes(&look.softness,length:MemoryLayout<Float>.size,index:3)
        uniforms.withUnsafeBytes {encoder.setBytes($0.baseAddress!,length:$0.count,index:0)}
        func launch(_ kernel:MTLComputePipelineState,_ width:Int,_ height:Int){
            encoder.setComputePipelineState(kernel)
            let group=MTLSize(width:16,height:8,depth:1)
            encoder.dispatchThreads(MTLSize(width:width,height:height,depth:1),threadsPerThreadgroup:group)
        }
        func addBrush(){
            var plate:(MTLTexture,SIMD4<Float>)?
            if look.lens.y<=0,let t=reader?.decodedTime {
                let sheet=library ? reel?.gesture:frame.scene == -7 ? petals:frame.scene == -6 ? silk:tide
                if let sheet {
                    plate=brush?.draw(sheet,at:t,scene:frame.scene,
                                      beat:Double(frame.transport.y),treble:Double(frame.levels.z))
                }
            }
            var subject=plate?.1 ?? .zero
            encoder.setTexture(plate?.0 ?? noise,index:7)
            encoder.setBytes(&subject,length:MemoryLayout<SIMD4<Float>>.stride,index:4)
        }
        if paired || library,let history,let shader=world[kernelID] {
            let old=paired && look.air.x<0.69 ? recording?.frames(at:Double(look.air.y))?.first:nil
            encoder.setTexture(noise,index:0)
            encoder.setTexture(light,index:1)
            encoder.setTexture(history[0],index:2)
            encoder.setTexture(old ?? history[0],index:3)
            // History belongs to the current edit. Never mix adjacent shots.
            let freeze=look.lens.y>0
            encoder.setTexture(history[freeze ? 0:1],index:5)
            encoder.setTexture(history[freeze ? 0:2],index:6)
            let ink:MTLTexture?
            if frame.scene == -7 {
                let index=Int((25*DakitiFootage.holiClock(time)).rounded())
                var focus=holiFocus.indices.contains(index) ? holiFocus[index]:SIMD8<Float>.zero
                encoder.setBytes(&focus,length:MemoryLayout<SIMD8<Float>>.stride,index:2)
                ink=holiPen?.draw(look)
            } else {
                var focus=reel?.sheet.at(source?.seconds ?? 0) ?? tunakFocus?.at(DakitiFootage.tunakClock(time)) ?? .neutral
                encoder.setBytes(&focus,length:MemoryLayout<FilmFocus>.stride,index:2)
                ink=pen?.project(look,tunak:!library)
            }
            encoder.setTexture(ink ?? noise,index:4)
            var flags=SIMD2<Float>(ink==nil ? 0:1,old==nil ? 0:1)
            encoder.setBytes(&flags,length:MemoryLayout<SIMD2<Float>>.size,index:1)
            addBrush()
            launch(shader,w,h)
        } else if fromFile,let history,let exposure,let harbor,let night=world[33] {
            encoder.setTexture(noise,index:0)
            if look.air.x>0 {
                // Breakwater is the existing receiving camera, on its own
                // deck clock. Both passes use the same command buffer.
                let other=[look.fill,look.key,SIMD4<Float>.zero,.zero,.zero,.zero]
                other.withUnsafeBytes {encoder.setBytes($0.baseAddress!,length:$0.count,index:0)}
                encoder.setTexture(harbor,index:1)
                launch(night,w,h)
                uniforms.withUnsafeBytes {encoder.setBytes($0.baseAddress!,length:$0.count,index:0)}
            }
            encoder.setTexture(light,index:1)
            for (index,texture) in history.enumerated(){encoder.setTexture(texture,index:index+2)}
            encoder.setTexture(harbor,index:5)
            let strokes=pen?.draw(look)
            encoder.setTexture(strokes ?? noise,index:6)
            var ink:Float=strokes == nil ? 0:1
            encoder.setBytes(&ink,length:MemoryLayout<Float>.size,index:1)
            addBrush()
            launch(exposure,w,h)
        } else if let kernel=world[frame.scene] {
            encoder.setTexture(noise,index:0)
            encoder.setTexture(light,index:1)
            launch(kernel,w,h)
        }
        encoder.endEncoding()
        return true
    }

    // Both films are developed in linear light. One optical pass combines
    // them before bloom and grain, with no CPU image readbacks between shots.
    func shoot(_ frame:FilmRequest)->CGImage? {
        let w=frame.width,h=frame.height
        if light?.width != w || light?.height != h {
            light=surface(w,h)
            halo=surface(max(w/4,1),max(h/4,1))
            glare=surface(max(w/16,1),max(h/16,1))
        }
        guard let light,let halo,let glare,
              let result=device.makeBuffer(length:w*h*4,options:.storageModeShared),
              let commands=queue.makeCommandBuffer() else{return nil}
        if let splice=frame.splice,let pass=splicePass {
            if plateA?.width != w || plateA?.height != h {
                plateA=surface(w,h);plateB=surface(w,h)
            }
            let incoming=FilmRequest(scene:splice.scene,width:w,height:h,transport:splice.transport,
                levels:splice.levels,ride:.zero,look:splice.look)
            guard let plateA,let plateB,
                  expose(frame,into:plateA,on:commands),expose(incoming,into:plateB,on:commands),
                  let mix=commands.makeComputeCommandEncoder() else{return nil}
            let settings=[splice.control,frame.levels,splice.levels,
                SIMD4<Float>(frame.look.lettering==nil ? 0:1,splice.look.lettering==nil ? 0:1,
                            frame.transport.y,splice.transport.y),splice.pad,splice.bandMix]
            settings.withUnsafeBytes {mix.setBytes($0.baseAddress!,length:$0.count,index:0)}
            mix.setTexture(plateA,index:0);mix.setTexture(plateB,index:1)
            mix.setTexture(light,index:2);mix.setTexture(noise,index:3)
            mix.setComputePipelineState(pass)
            mix.dispatchThreads(.init(width:w,height:h,depth:1),threadsPerThreadgroup:.init(width:16,height:8,depth:1))
            mix.endEncoding()
        } else {
            guard frame.splice==nil,expose(frame,into:light,on:commands) else{return nil}
        }
        guard let encoder=commands.makeComputeCommandEncoder() else{return nil}
        let look=frame.look
        // Footage reuses the generic lighting slots for edit, timecode and stock.
        // Those values have already been consumed when exposing each plate.
        // Sending e.g. 174 seconds into directedLight as gain clips the print.
        let printSettings = frame.scene <= -5
            ? [frame.transport,frame.levels,look.lens,.zero,.zero,.zero]
            : [frame.transport,frame.levels,look.lens,look.key,look.fill,look.air]
        printSettings.withUnsafeBytes {encoder.setBytes($0.baseAddress!,length:$0.count,index:0)}
        func launch(_ kernel:MTLComputePipelineState,_ w:Int,_ h:Int) {
            encoder.setComputePipelineState(kernel)
            encoder.dispatchThreads(.init(width:w,height:h,depth:1),threadsPerThreadgroup:.init(width:16,height:8,depth:1))
        }
        encoder.setTexture(light,index:0)
        encoder.setTexture(halo,index:1)
        launch(bloom,halo.width,halo.height)
        encoder.setTexture(halo,index:0)
        encoder.setTexture(glare,index:1)
        launch(bloom,glare.width,glare.height)
        encoder.setTexture(light,index:0)
        encoder.setTexture(halo,index:1)
        encoder.setTexture(glare,index:2)
        encoder.setBuffer(result,offset:0,index:1)
        launch(printFilm,w,h)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else{return nil}
        // The image provider owns its finished shared buffer. Core Graphics
        // can draw the last frame while the next one renders into fresh memory.
        let owner=Unmanaged.passRetained(result as AnyObject)
        guard let provider=CGDataProvider(dataInfo:owner.toOpaque(),data:result.contents(),size:w*h*4,
            releaseData:{ ptr,_,_ in if let ptr {Unmanaged<AnyObject>.fromOpaque(ptr).release()} })
        else {owner.release();return nil}
        return CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:space,
               bitmapInfo:[.byteOrder32Little,CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipFirst.rawValue)],
               provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}
