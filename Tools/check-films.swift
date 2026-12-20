import AppKit
import Foundation

private extension PreviewRange {
    /// Capture the real accessory and alert without opening a window on stage.
    func saveExample(title:String,at destination:URL)throws {
        let buttons=subviews.compactMap{$0 as? ShotButton}
        guard verifyChoices(),buttons.count==PreviewShots.count,let action=buttons[5].action,
              NSApp.sendAction(action,to:buttons[5].target,from:buttons[5]) else{throw BuildFailure("Cannot select the example frame")}
        let prompt=alert(title:title,printed:false)
        prompt.window.appearance=NSAppearance(named:.darkAqua)
        prompt.layout()
        guard let surface=prompt.window.contentView else{throw BuildFailure("Preview panel unavailable")}
        surface.layoutSubtreeIfNeeded()
        let area=surface.bounds
        guard area.width>=bounds.width,area.height>=bounds.height,
              let image=surface.bitmapImageRepForCachingDisplay(in:area) else{throw BuildFailure("Panel constraints")}
        surface.cacheDisplay(in:area,to:image)
        guard let png=image.representation(using:.png,properties:[:]) else{throw BuildFailure("Preview panel capture")}
        try png.write(to:destination,options:.atomic)
    }
}

extension Booth {
    /// Offline-only contact prints. The selected instant is always an
    /// album time, including when the publisher cut a verse from the film.
    func checkPreviewShots()throws {
        struct Entry:Decodable {
            let fileKey,source:String
            let duration:Double
            let edition:Int64
        }
        let args=CommandLine.arguments,onlyCheck=args.contains("--verify-shots")
        let folder=LibraryFilm.root,marker=dataRoot.appendingPathComponent("on-air")
        var keys=Set<String>()
        if let i=args.firstIndex(of:"--shot-keys") {
            guard args.indices.contains(i+1) else{throw BuildFailure("Specify recording keys")}
            keys=Set(args[i+1].split(separator:",").map(String.init))
            guard !keys.isEmpty else{throw BuildFailure("No recordings selected")}
        }
        let entries=try JSONDecoder().decode([Entry].self,from:Data(contentsOf:folder.appendingPathComponent("gallery.json")))
            .filter{keys.isEmpty || keys.contains($0.fileKey)}
        let picture=args.contains("--shot-picture"),refresh=args.contains("--refresh-shots")
        guard !entries.isEmpty,keys.isEmpty || keys.count==entries.count,
              !picture || (onlyCheck && entries.count==1),!refresh || (!onlyCheck && !keys.isEmpty)
        else{throw BuildFailure("Select a recording for the requested preview check")}
        var tracks=[String:Track]()
        for t in availableTracks {if let path=t.file?.path {tracks[TrackAnalysis.hash(path)]=t}}
        try FileManager.default.createDirectory(at:PreviewShots.directory,withIntermediateDirectories:true,
            attributes:[.posixPermissions:0o700])
        engine.mainMixerNode.outputVolume=0
        FilmLibrary.shared.refresh(wait:true)
        let view=Stage(frame:R(x:0,y:0,width:320,height:180))
        view.booth=self
        let layout=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let g=CGContext(data:nil,width:320,height:180,bitsPerComponent:8,bytesPerRow:1280,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:layout) else{throw BuildFailure("No shot buffer")}
        let imageContext=NSGraphicsContext(cgContext:g,flipped:false)
        var made=0,valid=0,checkedButtons=0
        func idle()throws {
            if let time=try? marker.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
               time.timeIntervalSinceNow > -6 {throw BuildFailure("Stopped for live playback")}
        }
        for row in entries {
            try idle()
            try autoreleasepool {
                guard let record=tracks[row.fileKey],row.duration.isFinite,(12...1800).contains(row.duration)
                else{throw BuildFailure("Recording unavailable")}
                let wall=row.source=="LED"
                let scene=VideoCue.resolve(record,duration:row.duration).film
                guard wall || FilmLamp.at(scene,0)?.name==row.source else{throw BuildFailure("Refresh film sample first")}
                if !refresh,let saved=PreviewShots.read(row.fileKey,source:row.source,edition:row.edition,duration:row.duration) {
                    if onlyCheck {
                        let form=PreviewRange(start:0,lightOnly:wall,wall:.score,duration:row.duration,
                            breaks:FilmLibrary.shared.previewBreaks(fileKey:row.fileKey,source:row.source),shots:saved)
                        guard form.verifyShots(saved) else{throw BuildFailure("Wrong shot selection")}
                        if picture {try form.saveExample(title:record.title,at:folder.appendingPathComponent("preview-shots.png"))}
                        checkedButtons+=saved.frames.count
                    }
                    valid+=1
                    return
                }
                guard !onlyCheck else{throw BuildFailure("Shot sheet missing for "+String(row.fileKey.prefix(7)))}
                guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else{throw BuildFailure("Check motion preference")}
                load(record,0);pumpFor(16){!self.loading.isEmpty}
                try idle()
                guard decks[0].track.index==record.index,abs(decks[0].duration-row.duration)<0.3
                else{throw BuildFailure("Changed recording during shot preparation")}
                stageScene=0;stageGroup = .musicVideo;stageWords=false;stageMix=true;stageTypography=0
                projectionMode=wall ? .led:.follow;wallProgram = .score;cross=0;levels()
                view.resetProjection()
                let points=shotTimes(duration:row.duration,scene:wall ? nil:scene)
                guard points.count==PreviewShots.count else{throw BuildFailure("Not enough shot positions")}
                var frames=[PreviewShots.Frame]()
                for group in points {
                    try idle()
                    var best:PreviewShots.Frame?,quality = -1.0
                    for time in group.prefix(6) {
                        autoreleasepool {
                            view.previewTime=Double(time)
                            let before=wall ? view.ledFrames:view.filmProofFrames
                            NSGraphicsContext.saveGraphicsState()
                            NSGraphicsContext.current=imageContext
                            g.saveGState();view.draw(view.bounds);g.restoreGState();g.flush()
                            NSGraphicsContext.restoreGraphicsState()
                            guard (wall ? view.ledFrames:view.filmProofFrames)==before+1,
                                  let image=g.makeImage() else{return}
                            let q=Self.shotVisibility(g)
                            guard q>quality,
                                  let jpeg=NSBitmapImageRep(cgImage:image).representation(using:.jpeg,properties:[.compressionFactor:0.87])
                            else{return}
                            best = .init(time:time,jpeg:jpeg);quality=q
                        }
                        if quality>=1 {break}
                    }
                    guard let best else{throw BuildFailure("Missing shot for "+String(row.fileKey.prefix(7)))}
                    frames.append(best)
                }
                let sheet=PreviewShots(fileKey:row.fileKey,source:row.source,edition:row.edition,frames:frames)
                try sheet.publish()
                made+=1
                if made%10==0 || !keys.isEmpty {print("Prepared shot sheets",made,"last",record.index);fflush(stdout)}
            }
        }
        print("Shot sheets",made+valid,"of",entries.count,"new",made,"checked selections",checkedButtons)
    }

    // A perfectly good music-video cut can have a fade to black on the
    // chosen second. Only the still selector tries a nearby moment. Keep
    // the actual timed shot and all fades intact during the performance.
    private static func shotVisibility(_ g:CGContext)->Double {
        guard let data=g.data?.assumingMemoryBound(to:UInt8.self) else{return 0}
        var luma=[Int]()
        for y in stride(from:20,to:160,by:6) {
            for x in stride(from:20,to:300,by:6) {
                let p=data+y*g.bytesPerRow+4*x
                luma.append((Int(p[2])*54+Int(p[1])*183+Int(p[0])*19)>>8)
            }
        }
        luma.sort()
        let low=luma[luma.count/50],high=luma[luma.count*49/50]
        return min(1,Double(high-low)/34,Double(high)/49,Double(255-low)/50)
    }

    private func shotTimes(duration:Double,scene:Int?)->[[Int]] {
        let film=scene.flatMap{FilmLibrary.shared.scene($0)}
        let marks=FilmLamp.at(scene,0).flatMap { point in
            FocusSheet(LibraryFilm.root.appendingPathComponent("camera/"+point.name+".bin"),count:point.frames)
        }
        let skips=scene.flatMap{LibraryFilm.authoredBreaks($0)} ?? film?.interludes ?? []
        let trim=min(10,max(2,Int(duration/12)))
        let options=(1...Int(duration)-trim).filter{ seconds in
            let t=Double(seconds)
            guard (film?.exposure(t).veil ?? 0)<0.05 else{return false}
            return !skips.contains{$0.count>=2 && $0[0]-0.4<=t && t<=$0[1]+0.4}
        }
        let candidates=options.count>=PreviewShots.count ? options:Array(1...Int(duration)-2)
        return (0..<PreviewShots.count).map { k in
            let lo=k*candidates.count/PreviewShots.count,hi=(k+1)*candidates.count/PreviewShots.count
            var ranked=[(time:Int,score:Double)]()
            for i in lo..<hi {
                let second=candidates[i],time=Double(second)
                let band=spectra[0].at(time)
                let music=min(1,band.x*4+band.y*2+band.z*2)
                let center=abs(2*Double(i-lo)+1-Double(hi-lo))/Double(hi-lo)
                var value=0.28*music-0.48*center
                if let at=FilmLamp.at(scene,time),let point=marks?.at(at.seconds) {
                    let light=Double(point.light.x+point.light.y+point.light.z)/3
                    let face=Double(max(point.first.w,point.second.w))
                    let interior=min(at.seconds-Double(point.timing.y),Double(point.timing.z)-at.seconds)
                    value+=min(0.43,max(0,interior))+0.27*face+0.16*Double(point.motion.z)
                    value-=0.8*max(0,abs(light-0.44)-0.21)
                }
                ranked.append((second,value))
            }
            return ranked.sorted{$0.score>$1.score}.map(\.time)
        }
    }

    // Derive each rehearsal's identity from its actual projector cues. A
    // change to another song in a shared dictionary must leave this clip alone.
    func printFilmStamps() {
        let originalScript=romanScript,originalSpeech=allowStageSpeech
        defer{romanScript=originalScript;allowStageSpeech=originalSpeech}
        romanScript=true;allowStageSpeech=false
        refreshWords()
        for track in availableTracks {
            guard let file=track.file else{continue}
            let key=TrackAnalysis.hash(file.path)
            let rows=projectorLines(track.index) ?? []
            var ink=""
            for row in rows {
                ink+="|\(row.words.count):"
                for word in row.words {
                    ink+="\(word.start.bitPattern)/\(word.end.bitPattern)/\(word.line ?? -1)/\(word.word.utf8.count):\(word.word)"
                }
            }
            print("Caption clock",key,TrackAnalysis.hash(ink))
        }
    }

    func checkFilmPassages()throws {
        func usesPen(_ s:String)->Bool {
            DakitiLettering(words:[.init(text:s,progress:1)],split:0,x:0,y:0,width:720,angle:0,fade:1).canWriteByHand
        }
        guard usesPen("0123456789"),usesPen("¿qué? ¡sí! “año” 1:45…"),usesPen("e\u{301} àçã ü ó"),
              !usesPen("नमस्ते"), !usesPen("ਪੰਜਾਬੀ"), !usesPen("abc字")
        else{throw BuildFailure("Incorrect script routing for projector lettering")}
        print("Handwritten numerals, punctuation, accents and shaped scripts passed")
        let originalScript=romanScript,originalSpeech=allowStageSpeech
        defer{romanScript=originalScript;allowStageSpeech=originalSpeech}
        refreshWords()
        var lines=0,words=0,changes=0
        for (i,rows) in stagePassages {
            allowStageSpeech=false;romanScript=false
            let deck=displayLines(i)?.flatMap(\.words) ?? []
            let shown=projectorLines(i)?.flatMap(\.words) ?? []
            guard !rows.isEmpty,shown.count==rows.reduce(0,{$0+$1.words.count}),
                  !["SYNC","LRC","VDJ"].contains(lyricSources[i] ?? ""),
                  shown.allSatisfy({$0.confidence<0.75 && $0.end>$0.start}),
                  zip(shown,shown.dropFirst()).allSatisfy({$0.end<=$1.start})
            else{throw BuildFailure("Partial words leaked into the recording clock")}
            romanScript=true
            let reading=projectorLines(i)?.flatMap(\.words) ?? []
            guard reading.count==shown.count,
                  zip(shown,reading).allSatisfy({$0.start==$1.start && $0.end==$1.end})
            else{throw BuildFailure("Transliteration changed the projector clock")}
            if zip(shown,reading).contains(where:{$0.word != $1.word}) {changes+=1}
            romanScript=false;allowStageSpeech=true
            let spoken=projectorLines(i)?.flatMap(\.words) ?? []
            guard spoken.count==deck.count,
                  zip(spoken,deck).allSatisfy({$0.start==$1.start && $0.word==$1.word})
            else{throw BuildFailure("Speech choice changed the deck")}
            lines+=rows.count;words+=shown.count
        }
        guard !stagePassages.isEmpty else{throw BuildFailure("No local verified passages")}
        print("Projector-only passages",stagePassages.count,"recordings",lines,"display rows",words,"words",changes,"romanized")
    }

    func checkFilmLights()throws {
        var source=0.0,samplesInBreak=Set<Int>()
        for frame in 0...7275 {
            let t=Double(frame)/24
            let next=DakitiFootage.tunakClock(t)
            guard next>=source,next-source<0.042,next<254.1 else{throw BuildFailure("Tunak film sought during playback")}
            if (173...216.4).contains(t) {samplesInBreak.insert(Int((next*25).rounded()))}
            source=next
        }
        guard (45...48).contains(samplesInBreak.count) else{throw BuildFailure("Tunak interlude decoder drift")}
        print("Tunak continuous edit, interlude source frames",samplesInBreak.count)
        var previousHoli=0.0
        for frame in 0...6933 {
            let t=Double(frame)/24,clock=DakitiFootage.holiClock(t)
            guard clock>=previousHoli,clock-previousHoli<0.055,clock<259.55 else{
                throw BuildFailure("Balam camera discontinuity at \(t)")
            }
            previousHoli=clock
        }
        print("Balam camera advances through both missing phrases")
        FilmLibrary.shared.refresh(wait:true)
        let meter=FilmLighting(),panels=FilmPanels()
        var panelCosts=[Double](),panelCount=0
        let requirePanels=CommandLine.arguments.contains("--all-glass")
        guard panels.read(.init())==FilmPanels.dark else{throw BuildFailure("Missing video should leave the lamps free")}
        var seen=Set<Int>(),measures=0,previous:FilmLamp?
        var samples=[Double]()
        guard meter.light(FilmLamps()).color.w==0,FilmLamp.at(nil,1)==nil,
              FilmLamp.at(-5,.infinity)==nil else{throw BuildFailure("Invalid light fallback")}
        for track in availableTracks where FilmLibrary.shared.contains(track) {
            guard let duration=track.analysis?.seconds ?? lengths[track.index],
                  let scene=VideoCue.resolve(track,duration:duration).film,seen.insert(scene).inserted
            else{throw BuildFailure("Missing or duplicate film light")}
            for n in [0,1,3,6,9,8,4,10,12] {
                guard let moment=FilmLamp.at(scene,duration*Double(n)/12) else{throw BuildFailure("Unmapped light")}
                let t=ProcessInfo.processInfo.systemUptime
                let alone=meter.light(FilmLamps(first:moment))
                samples.append(ProcessInfo.processInfo.systemUptime-t)
                guard alone.color.w==1,alone.color.min()>=0,alone.color.max()<=1.001,
                      alone.focus.min()>=0,alone.focus.max()<=1.001 else{throw BuildFailure("Invalid lamp at \(scene) / \(n)")}
                if let a=previous {
                    let start=meter.light(FilmLamps(first:a))
                    let double=meter.light(FilmLamps(first:a,second:moment,position:0.5))
                    let stop=meter.light(FilmLamps(first:a,second:moment,position:1))
                    let delta=double.color-(start.color+alone.color)*0.5
                    guard delta.min() > -0.0001,delta.max()<0.0001,stop.color==alone.color,
                          stop.focus==alone.focus else{throw BuildFailure("Inconsistent light after seek")}
                }
                if n==6 {
                    let start=ProcessInfo.processInfo.systemUptime
                    let current=panels.read(.init(first:moment))
                    panelCosts.append(ProcessInfo.processInfo.systemUptime-start)
                    guard current.count==128,current.allSatisfy({ row in
                        (0..<4).allSatisfy{(0...1.001).contains(row[$0])}
                    }) else{throw BuildFailure("Invalid glass readings at \(scene)")}
                    if current[0].w>0.999 {
                        panelCount+=1
                        let prior=panels.read(.init(first:previous))
                        let both=panels.read(.init(first:previous,second:moment,position:0.5))
                        guard current==panels.read(.init(first:moment)),current.indices.allSatisfy({ i in
                            let diff=both[i]-(prior[i]+current[i])*0.5
                            return diff.min() > -0.0001 && diff.max()<0.0001
                        }) else{throw BuildFailure("Glass blend or seek at \(scene)")}
                    } else if requirePanels {throw BuildFailure("No glass readings at \(scene)")}
                    previous=moment
                }
                measures+=1
            }
        }
        guard let sample=previous,measures>0 else{throw BuildFailure("Install a video first")}
        let a=meter.light(FilmLamps(first:sample,position:0.5))
        let b=meter.light(FilmLamps(second:sample,position:0.5))
        guard abs(a.color.w-0.5)<0.001,abs(b.color.w-a.color.w)<0.001 else{throw BuildFailure("Light fade")}
        print("Light maps",seen.count,"films",measures,"checks, p95 lookup ms",samples.sorted()[samples.count*95/100]*1000)
        print("Glass maps",panelCount,"of",seen.count,"p95 cold lookup ms",panelCosts.sorted()[panelCosts.count*95/100]*1000)
        try checkPanelMoves()
        try checkLightReveals(sample)
    }

    private func checkPanelMoves()throws {
        var profiles=Set<[Int]>()
        for kind in moveNames.indices {
            var trace=[Int]()
            for cell in 0..<FilmPanels.cells {
                var last:Float=0
                for step in 0...32 {
                    let p=Float(step)/32
                    let a=FilmPanels.blend(p,cell:cell,kind:kind,reverse:false)
                    let b=FilmPanels.blend(p,cell:cell^15,kind:kind,reverse:true)
                    guard a==b,a>=last,a<=1,step>0 || a==0,step<32 || a==1
                    else{throw BuildFailure("Lamp reversal or jump on "+moveNames[kind])}
                    if step==14 {trace.append(Int(a*100))}
                    last=a
                }
            }
            profiles.insert(trace)
        }
        guard profiles.count>=6,
              FilmPanels.blend(0.34,cell:0,kind:3,reverse:false)>0.5,
              FilmPanels.blend(0.34,cell:127,kind:3,reverse:false)==0
        else{throw BuildFailure("No fixture movement before bass exchange")}
        print("Glass transitions",moveNames.count,"moves,",profiles.count,"patterns, both directions")
    }

    // Measure the opacity of the rendered surface on transparent paper.
    // This exercises Metal, the pixel format and the final Core Graphics draw.
    private func checkLightReveals(_ lamp:FilmLamp)throws {
        let w=320,h=180,wall=LEDWall()
        let layout=CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let g=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:layout),let data=g.data else{throw BuildFailure("Test surface")}
        let bytes=data.assumingMemoryBound(to:UInt8.self)
        g.translateBy(x:160,y:90)
        let frame=VJFrame(g:g,width:320,height:180,t:0,pulse:0,low:0.4,mid:0.33,high:0.1,cross:0)
        func sample(_ mode:WallProgram,_ opacity:Double,_ reduced:Bool=false)throws->[Int] {
            g.clear(CGRect(x:-160,y:-90,width:320,height:180))
            guard wall.draw(frame,track:0,seed:0.36,clock:20,beat:40,phrase:nil,
                            bands:spectra[0],beatLength:0.5,program:mode,transition:nil,
                            lamps:FilmLamps(first:lamp),feeds:nil,reduced:reduced,offline:true,pressure:false,opacity:opacity)
            else{throw BuildFailure("No wall surface")}
            g.flush()
            return stride(from:3,to:w*h*4,by:4).map{Int(bytes[$0])}
        }
        var patterns=Set<[Int]>()
        for rig in WallProgram.allCases where rig != .score {
            let first=try sample(rig,0.18),mid=try sample(rig,0.45),late=try sample(rig,0.74)
            let full=try sample(rig,1)
            guard mid.min()!<80,mid.max()!>175,full.min()==255,
                  mid.indices.allSatisfy({first[$0]<=mid[$0] && mid[$0]<=late[$0]})
            else{throw BuildFailure("Unsteady film to light reveal " + rig.name)}
            patterns.insert(mid)
        }
        let still=try sample(.curtain,0.5,true)
        guard patterns.count==6,still.allSatisfy({abs($0-128)<=1}) else{throw BuildFailure("Reveal variation or reduced motion")}
        print("Six light reveals passed. Reduced motion uses a smooth dissolve.")
    }

    /// Local-only manifest. Never read the user's streaming library, or
    /// publish a title, path or cache as part of the app bundle.
    func checkFilmInventory()throws {
        let records=availableTracks.compactMap {videoRecord($0)}
        let root=LibraryFilm.root
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let json=try JSONSerialization.data(withJSONObject:records,options:[.sortedKeys])
        try json.write(to:root.appendingPathComponent("library.json"),options:.atomic)
        print("Private film inventory",records.count,"playable recordings")
    }

    /// Use the live native worker, including its exact cut validation,
    /// binding, shader and seek behavior. No sound is sent to the speakers.
    func checkFilmBatch()throws {
        struct Result:Encodable {
            let fileKey,videoID:String
            let screening:[[Double]]
            let rendered,tests,distinct:Int
            let elapsed:Double
            let passed:Bool
        }
        try checkFilmInventory()
        FilmLibrary.shared.refresh(wait:true)
        engine.mainMixerNode.outputVolume=0
        let w=448,h=252
        guard let g=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
        else{throw BuildFailure("Missing projector buffer")}
        var results=[Result](), ids=Set<Int>()
        let marks=CommandLine.arguments.contains("--film-deep")
        var costs=[Double]()
        for track in availableTracks where track.file != nil {
            let duration=track.analysis?.seconds ?? lengths[track.index]
            guard let film=FilmLibrary.shared.film(track,duration:duration) else{continue}
            let choice=VideoCue.resolve(track,duration:duration)
            guard choice.film==film.scene,ids.insert(film.scene).inserted,
                !film.matches("0-0",duration),
                !film.matches(track.analysis?.stamp ?? "",film.duration+1)
            else{throw BuildFailure("Mismatch in cut selection")}
            let starts=film.screening.sorted{ $0[1]-$0[0] > $1[1]-$1[0] }
            if marks {
                var ticks=Array(stride(from:0.0,through:film.duration,by:0.125))
                for cut in starts {
                    for edge in cut.prefix(2) { ticks += [edge-0.0001,edge,edge+0.0001] }
                }
                var position=0.0
                for t in ticks.sorted() {
                    let next=film.exposure(t).seconds
                    guard next+1e-6>=position else{throw BuildFailure("Film rewind at \(t) for \(film.videoID)")}
                    position=next
                }
            }
            var times=[0.0,film.duration-0.085]
            for cut in starts.prefix(marks ? 220:2) {
                let a=cut[0],b=cut[1]
                times += [a+(b-a)*0.29,a+(b-a)*0.72,b-0.031,a+0.031]
                if marks {
                    times += [a-0.056,a,a+0.28,b-0.23,b,b+0.12].filter{$0>=0 && $0<film.duration}
                }
            }
            for row in (film.interludes ?? []).prefix(marks ? 10:1) where row.count==3 {
                times.append((row[0]+row[1])*0.5)
            }
            var prints=Set<UInt64>(),rendered=0
            let start=ProcessInfo.processInfo.systemUptime
            for time in times {
                try autoreleasepool {
                    let x=film.exposure(time)
                    guard x.seconds>=0,x.seconds<film.length,x.veil>=0,x.veil<=1 else{
                        throw BuildFailure("Film address outside edit")
                    }
                    let t=ProcessInfo.processInfo.systemUptime
                    let frame=VJFrame(g:g,width:Double(w),height:Double(h),t:time,pulse:0,
                        low:0.35,mid:0.31,high:0.37,cross:0)
                    let look=StageFilm.Look(lens:.init(Float(choice.rig),0,Float(choice.take),0),
                                             fill:.init(Float(choice.printStock ?? 0),Float(choice.air),Float(choice.seed & 255)/255,0),
                                             air:.init(0,0,Float(time),0))
                    guard let image=StageFilm.image(frame,film.scene,time*2,0,offline:true,pressure:false,look:look),
                          image.width>0,image.height>0,
                          let bytes=image.dataProvider?.data,let pixels=CFDataGetBytePtr(bytes) else{
                        print("Film seek missed",film.videoID,time,x.seconds)
                        return
                    }
                    // Sample the actual exposure, avoiding a full image diff.
                    var value:UInt64=14695981039346656037
                    for i in stride(from:0,to:CFDataGetLength(bytes)-3,by:4012){
                        value = (value ^ UInt64(pixels[i])) &* 1099511628211
                    }
                    prints.insert(value)
                    rendered+=1
                    costs.append(ProcessInfo.processInfo.systemUptime-t)
                }
            }
            let elapsed=ProcessInfo.processInfo.systemUptime-start
            let ok=rendered==times.count && prints.count>=3
            results.append(Result(fileKey:film.fileKey,videoID:film.videoID,screening:film.screening,rendered:rendered,
                            tests:times.count,distinct:prints.count,elapsed:elapsed,passed:ok))
            if !ok {print("Film check failed",film.videoID,rendered,times.count,prints.count)}
            if results.count%20==0 {print("Checked",results.count,"cuts")}
        }
        let failed=results.filter{!$0.passed}.count
        try JSONEncoder().encode(results).write(to:LibraryFilm.root.appendingPathComponent("tested.json"),options:.atomic)
        print("Runtime routing",videoCoverage(),"tested",results.count,"failures",failed)
        if !costs.isEmpty {
            costs.sort()
            print("Offline frame seeks",costs.count,"median ms",costs[costs.count/2]*1000,
                  "p95 ms",costs[Int(Double(costs.count)*0.95)]*1000)
        }
        guard !results.isEmpty,failed==0 else {throw BuildFailure("Review failed shots")}
    }
}

extension Booth {
    func checkRehearsals() throws {
        let timeline=PreviewRange(start:38,lightOnly:false,wall:.score,duration:120,breaks:[[50,75,1]])
        guard timeline.verifyStrip() else{throw BuildFailure("Bad light strip or album time selection")}
        let film=PreviewRange(start:63.4,lightOnly:false,wall:.curtain)
        let led=PreviewRange(start:63,lightOnly:true,wall:.orbit)
        guard film.seconds==63,film.mode=="directed",film.wall==5,led.wall==4,
              film.verifyChoices(),led.verifyChoices(),PreviewRange.parse(" 2:03.5 ")==123.5,
              PreviewRange.parse("30")==30,PreviewRange.parse("1:60")==nil,
              PreviewRange.parse("-0:73")==nil,PreviewRange.parse("nan")==nil,
              PreviewRange.parse("0:30:00")==nil else {throw BuildFailure("Bad audition controls")}
        print("Range controls passed, full song, timestamps, split, lighting-only and wall selection")
        let primary=decks.map{$0.track.key}
        let panel=RehearsalGallery()
        gallery=panel
        defer {panel.close()}
        func pump(_ timeout:Double,until done:()->Bool) {
            let until=Date().addingTimeInterval(timeout)
            while Date()<until && !done() {RunLoop.current.run(until:Date().addingTimeInterval(.init(0.035)))}
        }
        let candidates=availableTracks.filter { FilmLibrary.shared.contains($0) }
        guard candidates.count>1 else{throw BuildFailure("Need two prepared tracks for a preview")}
        panel.show(self)
        pump(9){panel.ready && panel.clipCount>0}
        guard panel.isOpen,panel.silent,panel.ready,panel.clipCount>1 else{throw BuildFailure("Gallery needs sound-off playback")}
        guard panel.coverageTitle.contains("with video"),panel.coverageTitle.contains("lights only")
        else{throw BuildFailure("Missing video coverage in the gallery")}
        print(panel.coverageTitle)
        let first=panel.playingKey
        guard let target=candidates.first(where:{$0.song.record=="badbunny|dakiti" && $0.file.map{TrackAnalysis.hash($0.path)} != first})
              ?? candidates.first(where:{$0.file.map{TrackAnalysis.hash($0.path)} != first}),
              let file=target.file else{throw BuildFailure("No other preview")}
        let key=TrackAnalysis.hash(file.path)
        panel.show(self,track:target)
        pump(9){panel.playingKey==key && panel.ready}
        guard panel.playingKey==key,panel.ready,panel.silent,primary==decks.map({$0.track.key}),
              !decks.contains(where:{$0.running}) else{throw BuildFailure("Gallery selection affected transport")}
        print("Native gallery",panel.clipCount,"previews, muted playback and exact track selection passed, decks unchanged")
        panel.showLatest()
        pump(8){panel.newestSelected && panel.ready}
        guard panel.newestSelected,panel.silent,let next=panel.auditionNext() else{
            throw BuildFailure("Cannot start a muted preview sequence")
        }
        pump(8){panel.playingKey==next && panel.ready}
        guard panel.playingKey==next,panel.ready,panel.silent,let end=panel.auditionNext(last:true)
        else{throw BuildFailure("Gallery did not advance to the next recording")}
        pump(8){panel.endedSequence && panel.ready}
        guard panel.endedSequence,panel.playingKey==end,panel.silent,
              primary==decks.map({$0.track.key}),!decks.contains(where:{$0.running})
        else{throw BuildFailure("Preview sequence wrapped or touched a deck")}
        print("Newest-first gallery advanced once, stopped at the end and left decks unchanged")
        if panel.lyricCount>0 {
            panel.selectLyrics()
            pump(8){panel.clipCount==panel.lyricCount && panel.ready}
            guard panel.onlyLyricClips,panel.clipCount==panel.lyricCount,panel.silent,panel.ready
            else{throw BuildFailure("Lyric preview filter showed an unlettered take")}
            print("Timed lyrics filter",panel.clipCount,"rendered clips")
        }
        if panel.mixCount>0 {
            panel.show(self,mix:true)
            pump(8){panel.clipCount==panel.mixCount && panel.ready && panel.playingKey != key}
            guard panel.clipCount==panel.mixCount,panel.ready,panel.silent else{throw BuildFailure("Mix gallery unavailable")}
            panel.pauseAndSeek(to:0.72)
            pump(4){abs(panel.currentTime-0.72)<0.085}
            guard panel.paused,panel.silent,abs(panel.currentTime-0.72)<0.085,
                  primary==decks.map({$0.track.key}) else{throw BuildFailure("Preview seek failed")}
            print("Mix gallery",panel.mixCount,"muted mix playback, pause and scrub passed")
        }
    }
}

extension Booth {
    /// Exercise the asynchronous display path in real time, including a cold
    /// decoder, simultaneous backward seeks and a switch of display owner.
    /// The artist videos stay in the local library and no speaker is opened.
    func checkFilmClock() throws {
        engine.mainMixerNode.outputVolume=0
        let films=availableTracks.compactMap{t in FilmLibrary.shared.film(t,duration:t.analysis?.seconds)}
            .filter{$0.duration>120 && $0.coverage>0.95 && $0.fps<45}
        guard let left=films.first,let right=films.last,left.scene != right.scene,
              let g=CGContext(data:nil,width:768,height:432,bitsPerComponent:8,bytesPerRow:768*4,
                       space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
        else{throw BuildFailure("Need two matched films")}
        StageFilm.warm()
        let wall=CommandLine.arguments.contains("--dual") ? LEDWall():nil
        let testGlass=CommandLine.arguments.contains("--glass")
        wall?.warm()
        func now()->Double {ProcessInfo.processInfo.systemUptime}
        func run(_ a:Int,_ b:Int,pressure:Bool,loop:Bool)throws {
            let speed=loop ? 1.08:1.0
            let duration=loop ? 8.0:4.0
            let frameCount=Int((duration+1.8)*30)
            let marker=now()
            var images=0,missing=0,held=0,maxHeld=0,flips=0,old:CGImage?
            var lampMisses=0,stall=0,longest=0,releaseMisses=0
            var costs=[Double]()
            for i in 0..<frameCount {
                let t=Double(i)/30-1.2
                let remaining=marker+Double(i)/30-now()
                if remaining>0 {Thread.sleep(forTimeInterval:remaining)}
                let p=clamp(t/duration)
                let transition=t>0 && p<1
                let time=t*speed
                let first=34+(loop && t>0 ? time.truncatingRemainder(dividingBy:1):time)
                let next=65+(loop && transition ? time.truncatingRemainder(dividingBy:1):p==1 && loop ? time-duration*speed:time)
                if i==14 {StageFilm.prepare(b,at:65)}
                let got:CGImage?=autoreleasepool {
                    let scene=p<1 ? a:b
                    let display=VJFrame(g:g,width:768,height:432,t:t,pulse:0,low:.init(0.42),mid:.init(0.33),high:.init(0.1),cross:p)
                    let shot=VJShot(id:19,kind:loop ? 16:3,to:1,outgoing:a,incoming:b,seed:0.36,beats:2*duration,end:0,position:p,tail:0)
                    if let wall {
                        let feeds=(LEDFeed(bands:spectra[0],seconds:first,beat:first*2,seed:0.8),
                                   LEDFeed(bands:spectra[1],seconds:next,beat:next*2,seed:0.2))
                        let lamps=FilmLamps(first:FilmLamp.at(a,first),second:FilmLamp.at(b,next),position:Float(p))
                        let turn=p<0.25 ? 0:1
                        let x=turn==0 ? first:next
                        let title=LEDPhrase(words:["Relay","live"],split:1,ordinal:0,active:turn,
                                            attack:1,progress:Float(p),opacity:1)
                        let ok=wall.draw(display,track:turn,seed:0.36,clock:x,beat:x*2,phrase:title,
                            bands:spectra[turn],beatLength:0.5,program:testGlass ? .glass:(pressure ? .score:.curtain),
                            transition:transition ? shot:nil,lamps:lamps,feeds:transition ? feeds:nil,
                            reduced:false,offline:false,pressure:pressure)
                        if t >= -0.15 {
                            if ok {stall=0} else {lampMisses+=1;stall+=1;longest=max(longest,stall)}
                            if loop,t>=duration,t<duration+0.08,!ok {releaseMisses+=1}
                        }
                    }
                    func look(_ seconds:Double,_ incoming:Bool)->StageFilm.Look {
                        .init(lens:.init(0,0,0.39,0),key:.init(Float(p),incoming ? 1:0,Float(shot.kind),Float(shot.seed)),
                            fill:.init(incoming ? 4:3,0,0.5,0),air:.init(0,0,Float(seconds),0))
                    }
                    let mix=transition ? StageFilm.Splice(display,scene:b,beat:max(0,time*2),hit:0,shot:shot,look:look(next,true)):nil
                    let begin=now()
                    let image=StageFilm.image(display,scene,max(0,time*2),0,offline:false,pressure:pressure,
                                              look:p<1 ? look(first,false):look(next,true),splice:mix)
                    costs.append(now()-begin)
                    return image
                }
                if t >= -0.15 {
                    if let image=got {
                        images+=1
                        if image === old {held+=1}else{flips+=1;held=0}
                        old=image
                    } else {missing+=1;held+=1}
                    maxHeld=max(held,maxHeld)
                }
            }
            let p99=costs.sorted()[costs.count*99/100]*1000
            print(pressure ? "Reduced budget":"Normal budget",images,"available",flips,"new frames",missing,
                  "fallback ticks, longest hold",maxHeld,"ticks, p99 submission",p99,"ms")
            guard missing<=1,maxHeld<10,p99<10,flips>Int(duration*(pressure ? 8:14))
            else {throw BuildFailure("Projector stalled on the live path")}
            if wall != nil {
                print("Separate wall",lampMisses,"fallback ticks, longest",longest,"at loop release",releaseMisses)
                guard releaseMisses==0,lampMisses<=2,longest<2 else{throw BuildFailure("Separate wall stalled on the live path")}
            }
        }
        try run(left.scene,right.scene,pressure:false,loop:true)
        try run(right.scene,left.scene,pressure:true,loop:false)
    }
}
