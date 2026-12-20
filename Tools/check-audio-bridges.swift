import AVFoundation

// Test the real source callback on a private, disconnected rack.
// --local uses the private stem cache. No deck, device or GUI is opened.
@main
enum CheckAudioBridges {
    // Exercise the zero/partial pre-roll and fractional release cases.
    // The first attack is deliberately non-zero and different on each side.
    private static func loops()throws {
        let n=Int(8*rate)
        let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(n))!
        pcm.frameLength=pcm.frameCapacity
        for j in 0..<n {
            pcm.floatChannelData![0][j]=Float(0.70*cos(2*pi*497*Double(j)/rate))
            pcm.floatChannelData![1][j]=Float(-0.43*cos(2*pi*1109*Double(j)/rate))
        }
        for bpm in [87.31,110.0,127.63,150.049] {
            let side=SongSide(pcm,bpm,0,0,nil)
            for frame in [0.0,1.25,17.36,221.73,309,1293.35] {
                let hit=frame/rate+2*side.beat
                guard let edit=Edit(prepared:side,next:side,style:16,exit:8*side.beat,hit:hit),
                      let banks=LoopSignal(edit) else{throw BuildFailure("Missing loop bank")}
                for c in 0...1 {
                    let src=pcm.floatChannelData![c],out=banks.right.floatChannelData![c]
                    let offset=Int(frame.rounded()),landing=Int((hit*rate).rounded())
                    for i in 1...3 {
                        let at=Int((Double(2*i)*side.beat*rate).rounded())
                        guard abs(out[at-1]-src[max(0,offset-1)])<0.00001,out[at]==src[offset] else{
                            throw BuildFailure("Loop seam at cue frame \(frame)")
                        }
                    }
                    guard abs(out[Int(banks.right.frameLength)-1]-src[landing-1])<0.00001 else{
                        throw BuildFailure("Loop release lost the absolute landing")
                    }
                }
            }
        }
        print("24 fractional loop captures, frame-zero joins and exact stereo releases passed")
    }

    // Quadrature bass tones guarantee one channel is far from a zero
    // crossing at bypass. A normal sample step is about .004. The prior
    // bypass switch produced .375 here on the Mac's offline EQ node.
    private static func sweepFilter()throws {
        var description=AudioComponentDescription(componentType:kAudioUnitType_Effect,
            componentSubType:kAudioUnitSubType_NBandEQ,componentManufacturer:kAudioUnitManufacturer_Apple,
            componentFlags:0,componentFlagsMask:0)
        guard AudioComponentFindNext(nil,&description) != nil else {
            if CommandLine.arguments.contains("--filter") {throw BuildFailure("System EQ component unavailable")}
            print("System EQ component unavailable, skipping offline sweep")
            return
        }
        let block=224,count=block*640
        let engine=AVAudioEngine(),eq=AVAudioUnitEQ(numberOfBands:4),source=AVAudioPlayerNode()
        engine.attach(source);engine.attach(eq)
        engine.connect(source,to:eq,format:stereo)
        engine.connect(eq,to:engine.mainMixerNode,format:stereo)
        MixerEQ.setup(eq)
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:AVAudioFrameCount(block))
        try engine.start()
        defer{engine.stop()}
        let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count))!
        pcm.frameLength=pcm.frameCapacity
        let bus=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(block))!
        let omega=2*pi*53/rate
        for i in 0..<count {
            pcm.floatChannelData![0][i]=Float(0.55*cos(omega*Double(i)))
            pcm.floatChannelData![1][i]=Float(0.55*sin(omega*Double(i)))
        }
        source.scheduleBuffer(pcm);source.play()
        var maxStep:Float=0,last=[Float](repeating:0,count:2)
        for k in 0..<(count/block) {
            let t=clamp(Double(k)/560)
            let travel=0.36*(1-t*t*(3-2*t))
            MixerEQ.sweep(eq.bands[3],travel)
            let result=try engine.renderOffline(AVAudioFrameCount(block),to:bus)
            guard result == .success,bus.frameLength==block else{throw BuildFailure("Offline filter sweep")}
            for c in 0...1 {
                let x=bus.floatChannelData![c]
                for i in 0..<block {
                    if k>24 {maxStep=max(maxStep,abs(x[i]-last[c]))}
                    last[c]=x[i]
                }
            }
        }
        print("Offline EQ sweep max sample step",maxStep)
        guard (0.003...0.016).contains(maxStep) else{throw BuildFailure("Automated sweep made a discontinuity")}
    }

    private static func source(_ token:String,_ seconds:Double?=nil)throws->SongSide {
        try record(token,seconds).1
    }

    private static func record(_ token:String,_ seconds:Double?=nil,index:Int=0)throws->(Track,SongSide) {
        let dir=dataRoot.appendingPathComponent("stems-audio")
        let entries=try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
        func key(_ name:String)->String {
            name.folding(options:[.diacriticInsensitive],locale:nil).lowercased().filter{$0.isLetter || $0.isNumber}
        }
        let needle=key(token)
        for item in entries.sorted(by:{$0.path<$1.path}) where item.pathExtension=="json" && key(item.lastPathComponent).contains(needle) {
            guard let tag=decodeLocal(VocalStem.self,at:item) else{continue}
            let url=URL(fileURLWithPath:tag.path)
            guard let info=TrackAnalysis.read(url,under:dataRoot),info.bpm>0,
                  seconds.map({abs(info.seconds-$0)<0.15}) ?? true,
                  let stem=VocalStem.find(url,in:dataRoot),let bass=BassMap.read(url,in:dataRoot),bass.stereoReady else{continue}
            var track=Track(title:token,genre:"",bpm:info.bpm,file:url,index:index)
            track.analysis=info;track.stem=stem;track.bassMap=bass
            var side=SongSide(try track.decode(),info.bpm,info.grid,info.opening,info.phrases)
            side.bassMap=bass;side.stem=stem
            side.musicalKey=info.key
            return (track,side)
        }
        throw BuildFailure("Missing matching track and prepared stems for "+token)
    }

    // Exercise an older manifest by removing both optional fields from a
    // private fixture. The original manifests and CAFs must remain intact.
    private static func legacy(_ a:Track,_ b:Track,_ edit:Edit)throws {
        guard SavedSet.root.standardizedFileURL==dataRoot.appendingPathComponent("show-tests").standardizedFileURL
        else{throw BuildFailure("Saved set QA requires --check --isolated")}
        var old=edit
        old.loopVocalMask = .unmasked
        guard let raw=LoopSignal(old) else{throw BuildFailure("Legacy bank")}
        let cue=old.start-8*old.a.beat
        var first=SetRow(track:a,at:0,cue:cue,grid:old.a.grid,length:old.a.length)
        first.style=16;first.span=(old.beats+8)*old.a.beat;first.blendBars=old.bars
        first.bassMatch=old.bassMatch;first.banks=raw;first.clip=try old.renderExchange(banks:raw)
        var second=SetRow(track:b,at:first.end,cue:old.hit,grid:old.b.grid,length:old.b.length)
        second.tempo=old.b.speed;second.shift=old.b.shift;second.locked=true;second.span=12
        let rows=[first,second]
        let original=try SavedSet(rows,minutes:1,genres:[],pace:0,party:true,title:"Audio check")
        try original.write(rows,cancelled:{false})
        let fm=FileManager.default,dir=SavedSet.root.appendingPathComponent(original.id)
        defer {try? fm.removeItem(at:dir)}
        let manifest=dir.appendingPathComponent("set.json")
        let audio=dir.appendingPathComponent("0-0.caf")
        let body=try Data(contentsOf:audio)
        var info=try JSONSerialization.jsonObject(with:Data(contentsOf:manifest)) as! [String:Any]
        var entries=info["entries"] as! [[String:Any]]
        for i in entries.indices {entries[i]["mixVersion"]=nil;entries[i]["loopVocalMask"]=nil}
        info["entries"]=entries
        let archived=try JSONSerialization.data(withJSONObject:info)
        try archived.write(to:manifest,options:.atomic)
        let legacy=try JSONDecoder().decode(SavedSet.self,from:archived)
        let opened=try legacy.read([a,b],cancelled:{false})
        guard opened[0].legacyMix,opened[0].banks?.vocalMask == .unmasked else{throw BuildFailure("Older vocal routing changed")}
        do {
            _=try legacy.refreshedCopy(opened,cancelled:{true},progress:{_,_ in})
            throw BuildFailure("Cancelled refresh saved")
        } catch is CancellationError {}
        let (copy,updated,n)=try legacy.refreshedCopy(opened,cancelled:{false},progress:{_,_ in})
        let fresh=SavedSet.root.appendingPathComponent(copy.id)
        defer {try? fm.removeItem(at:fresh)}
        let next=try JSONDecoder().decode(SavedSet.self,from:Data(contentsOf:fresh.appendingPathComponent("set.json")))
        let read=try next.read([a,b],cancelled:{false})
        guard n==1,copy.id != legacy.id,read[0].legacyMix==false,read[1].cue==opened[1].cue,
              read[0].span==opened[0].span,read[0].banks?.vocalMask==updated[0].banks?.vocalMask,
              read[0].banks?.vocalMask != .unmasked,read[0].clipFits(read[1]),
              try Data(contentsOf:manifest)==archived,try Data(contentsOf:audio)==body else {
            throw BuildFailure("Refresh moved a cue, lost a vocal gate, or changed the original")
        }
        print("Legacy manifest, original audio, cancellation and refreshed loop gates passed")
    }

    private static func words(_ t:Track)->[Word] {
        guard let url=t.file else{return []}
        let path=dataRoot.appendingPathComponent("refined-lyrics/"+TrackAnalysis.hash(url.path)+".json")
        guard let lyrics=decodeLocal(RefinedLyrics.self,at:path),lyrics.approved else{return []}
        return lyrics.unshifted
    }

    // Replay the exact two observed breakdowns independently of current
    // saved hot cues. Compare with an explicitly pinned original mix.
    private static func bassGaps()throws {
        for (x,first,y,pivot) in [("Dakiti",151,"Players",128),("Give Me Everything",201,"On The Floor",272)] {
            try autoreleasepool {
                let (left,a)=try record(x)
                let (right,second)=try record(y,index:1)
                let sync=DeckMatch(left,speed:a.speed,shift:a.shift,locked:a.locked,to:right)
                var b=second
                b.speed=sync.rate;b.locked=true;b.shift=sync.shift
                let end=a.grid+Double(first+32)*a.beat
                let hit=b.grid+Double(pivot+16)*b.beat
                guard sync.synced,let raw=Edit(prepared:a,next:b,style:3,exit:end,hit:hit,bars:8)
                else{throw BuildFailure("Wrong album masters for bass test")}
                let out=VocalPhrases(a,words(left)),into=VocalPhrases(b,words(right))
                let window=end...end
                let fixed=raw.phrased(out,into,manual:true,window:window)
                let adjusted=raw.phrased(out,into,window:window)
                let peak=ExchangeCurve(adjusted).frame(8/adjusted.beats)
                guard fixed.hit==hit,raw.phrased(out,into,window:window,saved:[raw.voiceEntry]).hit==hit,
                      raw.phrased(out,into,window:window,limit:hit+0.5).hit==hit,
                      adjusted.voiceRelease==fixed.voiceRelease,!into.seam(adjusted.voiceEntry).midLine,
                      abs(adjusted.hit-hit-8*b.beat)<0.001,
                      peak.out.z < -0.9,peak.into.z>0,peak.into.w < -0.75 else{
                    throw BuildFailure("Bass pickup moved a protected cue or lost its low-only answer")
                }
                func measure(_ e:Edit,_ mode:String)throws->(MixInspection,Double) {
                    let audio=try e.renderExchange()
                    guard let result=MixInspection(audio,style:3,beats:32,tail:4*b.beat/b.speed),
                          result.peak<1,result.quietFor<0.25 else{throw BuildFailure("Clipping or silence")}
                    if CommandLine.arguments.contains("--export-pickups") {
                        let folder=dataRoot.appendingPathComponent("quality")
                        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                        let name="Bass-"+(first==151 ? "Players":"Floor")+"-"+mode+".wav"
                        let url=folder.appendingPathComponent(name)
                        let settings:[String:Any]=[AVFormatIDKey:kAudioFormatLinearPCM,
                            AVSampleRateKey:audio.format.sampleRate,
                            AVNumberOfChannelsKey:Int(audio.format.channelCount),
                            AVLinearPCMBitDepthKey:24]
                        try AVAudioFile(forWriting:url,settings:settings).write(from:audio)
                    }
                    return (result,bass(audio,a.beat*rate,from:8,until:9))
                }
                let (before,lowBefore)=try measure(fixed,"pinned"),(after,lowAfter)=try measure(adjusted,"auto")
                print(String(format:"%@ → %@  voice %.3f → %.3f  low %.1f → %.1f  weakest %.1f → %.1f dBFS",
                             x,y,fixed.voiceEntry,adjusted.voiceEntry,lowBefore,lowAfter,before.weakest,after.weakest))
                guard lowAfter>lowBefore+6,after.weakest>before.weakest+0.5 else{
                    throw BuildFailure("The incoming kick did not strengthen the measured break")
                }
            }
        }
    }

    // Rehearse the same sync, cue, phrasing, stem and mixer paths as the
    // live controls on a disconnected, offline graph. Missing media and
    // unusable loop matches are reported separately from audio regressions.
    private static func grooves()throws {
        let pairs=[("Dakiti","Players"),("Efecto","FA9LA"),("Moscow Mule","Yo Perreo Sola"),
                   ("Poker Face","Just Dance"),("Bad Romance","One Kiss"),("Lutt Le Gaya","Disco Song"),
                   ("I Gotta Feeling","We Found Love"),("Titanium","Only Girl"),("Abhi Toh Party","Gangnam"),
                   ("Sadi Gali","Party Rock Anthem"),("Feel So Close","Summer"),("Give Me Everything","On The Floor")]
        var total=0,missing=0,skipped=0,needsLegacy=CommandLine.arguments.contains("--saved")
        let desks=CommandLine.arguments.contains("--desks")
        var deskCount=0
        for (index,pair) in pairs.enumerated() {
            let (x,y)=pair
            try autoreleasepool {
                guard let (left,first)=try? record(x),let (right,second)=try? record(y,index:1) else{
                    missing+=1;return
                }
                var a=first,b=second
                let hints=CueLibrary.shared.hints(right)
                a.position=a.length*0.34
                b.position=hints.drop ?? b.position
                let sync=DeckMatch(left,speed:a.speed,shift:a.shift,locked:a.locked,to:right)
                guard sync.synced else{skipped+=3;return}
                b.speed=sync.rate;b.locked=true;b.shift=sync.shift
                let linesA=words(left),linesB=words(right)
                print(x,"→",y)
                if desks,[0,1,3,6,8,11].contains(index) {
                    let spectra=[Spectrum(a.pcm),Spectrum(b.pcm)]
                    for style in 10...15 {
                        try autoreleasepool {
                            let request=EditRequest(source:a,incoming:b,style:style,match:sync,
                                                    entries:hints,wordsA:linesA,wordsB:linesB)
                            let desk=try DeskPreview(request,spectra:spectra,intent:0,echo:[0,0])
                            let audio=try desk.render()
                            let beats=Int(((desk.lead+desk.duration)*a.speed/a.beat).rounded())
                            guard let result=MixInspection(audio,style:style,beats:beats,tail:4*b.beat/b.speed),
                                  result.peak<1,result.quietFor<0.25 else{throw BuildFailure("Desk sweep • "+desk.label)}
                            deskCount+=1
                        }
                    }
                }
                for style in [3,16,PitchArrange.style] {
                    let begin=ProcessInfo.processInfo.systemUptime
                    var request=EditRequest(source:a,incoming:b,style:style,match:sync,
                                            entries:hints,wordsA:linesA,wordsB:linesB)
                    guard let e=request.plan(),e.kind==style else{
                        print("  Skipped",moveNames[style],request.message)
                        skipped+=1;continue
                    }
                    let planned=ProcessInfo.processInfo.systemUptime
                    let loops=LoopSignal(e)
                    if e.isLoopExchange {
                        guard let bank=loops,
                              e.loopVocalSeconds(atBeat:0,incoming:false)==e.start,
                              e.loopVocalSeconds(atBeat:e.beats,incoming:true)==e.hit,
                              e.loopVocalSeconds(atBeat:e.beats,incoming:false)==nil else{
                            throw BuildFailure("Loop vocal clock or capture")
                        }
                        let j=Int((e.hit*rate).rounded())-1
                        for c in 0...1 {
                            let last=bank.right.floatChannelData![c][Int(bank.right.frameLength)-1]
                            guard abs(last-b.pcm.floatChannelData![c][j])<0.00001 else{
                                throw BuildFailure("Non-contiguous loop release")
                            }
                        }
                    }
                    let clip=try e.onDeck ? e.renderExchange(banks:loops):e.render()
                    let ready=ProcessInfo.processInfo.systemUptime
                    if needsLegacy,let bank=loops,bank.vocalMask != .unmasked {
                        try legacy(left,right,e)
                        needsLegacy=false
                    }
                    if style==PitchArrange.style,PitchPerformance.read(clip)?.valid != true {
                        throw BuildFailure("Missing recorded pad performance")
                    }
                    let tail=4*b.beat/(e.onDeck ? b.speed:1)
                    guard let report=MixInspection(clip,style:style,beats:Int(e.beats),tail:tail),
                          report.peak<1,report.quietFor<0.25 else{throw BuildFailure("Clipping or silence in \(e.label)")}
                    let drop=min(report.opening,report.arrival)-report.weakest
                    print(String(format:"  %@  plan %.2f ms  offline %.1f ms  drop %.1f dB  peak %.3f",
                                 e.label,1000*(planned-begin),1000*(ready-planned),drop,report.peak))
                    total+=1
                }
            }
        }
        print("Offline mixes",total,"unavailable moves",skipped,"missing pairs",missing)
        if desks {
            guard deskCount>0 else{throw BuildFailure("No desk pairs")}
            print("Offline desk gestures",deskCount)
        }
        guard !needsLegacy else{throw BuildFailure("No prepared vocal loops")}
        guard total>0 else{throw BuildFailure("No prepared groove pairs")}
    }

    private static func save(_ clip:AVAudioPCMBuffer,_ edit:Edit)throws {
        let dir=dataRoot.appendingPathComponent("quality")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let url=dir.appendingPathComponent(edit.tunak ? "tunak.wav":"style-\(edit.kind).wav")
        let count=Int(35*rate),lead=Int(12*rate),n=Int(clip.frameLength)
        let from=Int((edit.start*rate).rounded())-lead
        guard from>=0,count>lead+n,edit.resumeFrame+count-lead-n<=Int(edit.b.pcm.frameLength),
              let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)) else{throw BuildFailure("Export range")}
        out.frameLength=out.frameCapacity
        for c in 0...1 {
            let dst=out.floatChannelData![c]
            dst.update(from:edit.a.pcm.floatChannelData![c]+from,count:lead)
            (dst+lead).update(from:clip.floatChannelData![c],count:n)
            (dst+lead+n).update(from:edit.b.pcm.floatChannelData![c]+edit.resumeFrame,count:count-lead-n)
            for j in 0..<2205 {
                let g=Float(j)/2205
                dst[j]*=g;dst[count-1-j]*=g
            }
        }
        let settings:[String:Any]=[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:rate,
                                   AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:24]
        try AVAudioFile(forWriting:url,settings:settings).write(from:out)
    }

    // The old Tunak render dropped the low end several beats before the
    // incoming bass existed. Check those beats independently of overall RMS.
    private static func bass(_ clip:AVAudioPCMBuffer,_ width:Double,from:Double=11,until:Double=13)->Double {
        let x=clip.floatChannelData!,first=Int(from*width),end=Int(until*width)
        let k=1-exp(-2*pi*120/rate)
        var low=0.0,body=0.0,sum=0.0
        for i in Int((from-1)*width)..<end {
            low+=k*(Double(x[0][i]+x[1][i])*0.5-low)
            body+=k*(low-body)
            if i>=first {sum+=body*body}
        }
        return 10*log10(max(1e-12,sum/Double(end-first)))
    }

    private static func check(_ edit:Edit,export:Bool=false,strict:Bool=true)throws {
        let start=ProcessInfo.processInfo.systemUptime
        let clip=try edit.render()
        let ms=1000*(ProcessInfo.processInfo.systemUptime-start)
        let count=Int(clip.frameLength),tail=Int((4*edit.b.beat*rate).rounded())
        guard let inspect=MixInspection(clip,style:edit.kind,beats:Int(edit.beats),tail:4*edit.b.beat),
              let source=DrumSource.read(clip) else {throw BuildFailure("Invalid drum bridge")}
        let low=bass(clip,edit.unit*rate)
        print(String(format:"%@ %.3f s  %.2f ms  RMS %.1f / %.1f / %.1f  peak %.3f  low %.1f",
                     edit.label,edit.start,ms,inspect.opening,inspect.weakest,inspect.arrival,inspect.peak,low),source)
        for c in 0...1 {
            let x=clip.floatChannelData![c],b=edit.b.pcm.floatChannelData![c]
            let at=edit.resumeFrame-tail
            guard abs(x[count-tail-1]-b[at-1])<0.0002,
                  abs(x[count-1]-b[edit.resumeFrame-1])<0.00001 else{throw BuildFailure("Discontinuous landing")}
        }
        guard inspect.peak<1,inspect.quietFor<0.22 else{throw BuildFailure("Clipping or silence in \(edit.label)")}
        if strict {
            guard inspect.weakest>min(inspect.opening,inspect.arrival)-4 else{throw BuildFailure("Weak pickup")}
            if edit.tunak {
                guard source == .pickup,low > -30,
                      edit.voiceRelease<edit.start+4*edit.unit,edit.voiceEntry>31,edit.voiceEntry<31.4 else{
                    throw BuildFailure("Tunak pickup lost its kick or entered mid-line")
                }
            }
        }
        if export {try save(clip,edit)}
    }

    private static func sweep()throws {
        let songs=[("Taki Taki","We Found Love"),("Millionaire","I Gotta Feeling"),
                   ("Chor Bazari","Tunak Tunak Tun"),("Brown Rang","On The Floor"),
                   ("One Dance","Party Rock Anthem"),("Mi Gente","Titanium"),
                   ("Players","GANGNAM STYLE"),("Yeah","London Thumakda"),
                   ("Brown Rang","Tumhi Ho Bandhu"),("Mi Gente","Temperature"),
                   ("Morni Banke","Chammak Challo"),("Just Dance","Bom Diggy Diggy")]
        var total=0
        for (l,r) in songs {
            try autoreleasepool {
                guard let a=try? source(l),let b=try? source(r) else{return}
                for (left,right) in [(a,b),(b,a)] {
                    var playing=left
                    playing.position=playing.length*0.34
                    for style in [19,25] {
                        guard let edit=Edit(playing,right,kind:style),DrumBridge(edit) != nil else{continue}
                        print(l,r,left.grid==a.grid ? "→":"←",terminator:" ")
                        try check(edit,strict:false)
                        total+=1
                    }
                }
            }
        }
        print("Additional isolated drum bridges tested",total)
        guard total>0 else{throw BuildFailure("No prepared additional pairs")}
    }

    static func main() {
        do {try run()} catch {
            fputs("Bridge check failed: \(error.localizedDescription)\n",stderr)
            exit(1)
        }
    }
    private static func run()throws {
        try StemRack.verifyHotCue()
        try loops()
        try sweepFilter()
        let args=CommandLine.arguments
        if args.contains("--saved"),!args.contains("--check") || !args.contains("--isolated") {
            throw BuildFailure("Saved set QA requires --check --isolated")
        }
        if args.contains("--bass-gaps") {try bassGaps()}
        if args.contains("--grooves") || args.contains("--saved") || args.contains("--desks") {try grooves()}
        let save=args.contains("--export")
        guard args.contains("--local") || save || args.contains("--sweep") else{return}
        let a=try source("dakiti",205.09),b=try source("tunak",303.13)
        let hit=1.1121349504825166+88*b.beat
        for cut in [96,168,176,184,188,284] {
            guard var edit=Edit(prepared:a,next:b,style:19,exit:0.3522727272727273+Double(cut+12)*a.beat,hit:hit,bars:4) else{throw BuildFailure("Test range")}
            edit.tunak=true;edit.drumSource = .pickup
            try check(edit,export:save && cut==96)
        }
        for style in [19,25] {
            guard let edit=Edit(prepared:a,next:b,style:style,exit:a.grid+172*a.beat,hit:hit,bars:4) else{throw BuildFailure("Test range")}
            try check(edit,export:save)
        }
        if args.contains("--sweep") {try sweep()}
    }
}
