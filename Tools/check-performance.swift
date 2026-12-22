import AppKit
import AVFoundation
import Synchronization

// A finite-duration tap used only for the muted end-to-end program test.
// Stream using the recorder's preallocated writer instead of retaining an
// hour of floats. The left/right clocks cover the whole show including tails.
private final class LongProgramCapture {
    let mixer:AVAudioMixerNode,writer:MasterWAV
    private let decks:[Deck],baseline:[Int]
    private var end:AVAudioFramePosition?
    private var gaps:Int64=0
    // The device resamples to the master tap. A few parts per thousand
    // accumulate seconds of error over an hour. Keep the two clock stamps
    // from the same buffers and measure their ratio after removing the tap.
    private var initialSample:AVAudioFramePosition=0,lastSample:AVAudioFramePosition=0
    private var lastHost:UInt64=0
    private let origin=Atomic<UInt64>(0)
    private var zero:UInt64=0
    private var started=false
    init(_ booth:Booth,_ label:String)throws{
        booth.engine.mainMixerNode.outputVolume=0
        mixer=booth.program.safetyTrim
        decks=booth.decks
        baseline=booth.decks.map{$0.stems.missed}
        let path=URL(fileURLWithPath:"Previews/"+label+"Master.wav")
        writer=try MasterWAV(url:path,format:stereo)
        mixer.installTap(onBus:0,bufferSize:2048,format:stereo){[weak self] block,stamp in
            guard let self else{return}
            if stamp.isHostTimeValid && stamp.isSampleTimeValid {
                if self.origin.load(ordering:.relaxed)==0 {
                    self.initialSample=stamp.sampleTime
                    self.origin.store(stamp.hostTime,ordering:.releasing)
                }
                self.lastHost=stamp.hostTime
                self.lastSample=stamp.sampleTime
            }
            if stamp.isSampleTimeValid {
                if let end=self.end {self.gaps+=abs(stamp.sampleTime-end)}
                self.end=stamp.sampleTime+Int64(block.frameLength)
            }
            self.writer.enqueue(block)
        }
        started=true
    }
    private func close()->OSStatus{
        guard started else{return noErr}
        started=false
        mixer.removeTap(onBus:0)
        return writer.close()
    }
    func markStart(){zero=mach_absolute_time()}
    func finish(_ minLength:Double)throws {
        let status=close()
        let errors=decks.indices.map{decks[$0].stems.missed-baseline[$0]}
        let seconds=Double(writer.frames.load(ordering:.relaxed))/writer.sampleRate
        let host=origin.load(ordering:.acquiring)
        if host>0 && zero>0 {
            let offset=zero>=host ? AVAudioTime.seconds(forHostTime:zero-host) : -AVAudioTime.seconds(forHostTime:host-zero)
            let span=lastHost>host ? AVAudioTime.seconds(forHostTime:lastHost-host):0
            let secondsPerWallSecond=span>0 ? Double(lastSample-initialSample)/writer.sampleRate/span:1
            guard (0.94...1.06).contains(secondsPerWallSecond),span>0 else{
                throw BuildFailure("Master sample and host clocks disagree. Inspect the device sample rate.")
            }
            print("Program capture --record-t0",offset*secondsPerWallSecond,"--record-scale",secondsPerWallSecond)
        }
        print("Full program tap seconds",seconds,"lost samples",gaps,"source misses",errors,"writer",status)
        guard status==noErr,gaps==0,errors.allSatisfy({$0==0}),seconds>minLength-2,!writer.atLimit.load(ordering:.relaxed) else{
            throw BuildFailure("A complete master recording could not be confirmed.")
        }
    }
    deinit{_ = close()}
}



// The check exercises the real projector view and the master recorder on
// the same live clocks as a show. It never opens a window or waits for an
// encoder from the audio callback. A long rehearsal need not store video.
private final class LiveStageProbe {
    private static let dual=CommandLine.arguments.contains("--dual")
    private static let showPads=CommandLine.arguments.contains("--show-pads")
    private var pitchPanel:Booth.PrintedPitch?
    private static let panel=1280,height=720
    private static let width=dual ? panel*2:panel
    var letteredFrames:Int {side?.letteredFrames ?? view.letteredFrames}
    private let view=Stage(frame:R(x:0,y:0,width:panel,height:height))
    private var side:Stage?
    private let space=CGColorSpaceCreateDeviceRGB()
    private let flags=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    private var flat:CGContext?
    private var video:AVAssetWriter?
    private var channel:AVAssetWriterInput?
    private var adaptor:AVAssetWriterInputPixelBufferAdaptor?
    private var url:URL?
    private var output:URL?
    private var next=0.0,last = -1.0,wallGap=0.0,misses=0,total=0
    private var costs=[Double](),crossings=[Int:Int](),active=Set<Int>()
    init(_ booth:Booth,_ tag:String,movie:Bool,lyrics:Bool=true)throws {
        booth.stageWords=lyrics
        if let idx=CommandLine.arguments.firstIndex(of:"--scene-group"),
           CommandLine.arguments.indices.contains(idx+1) {
            let name=CommandLine.arguments[idx+1]
            guard let group=SceneGroup.allCases.first(where:{$0.name==name}) else{throw BuildFailure("Unknown stage group")}
            booth.stageGroup=group
        }
        view.booth=booth
        if Self.dual {
            guard !CommandLine.arguments.contains("--led") else {throw BuildFailure("Choose a main film for the two-output check")}
            let other=Stage(frame:view.bounds)
            other.auxiliary=true
            other.booth=booth
            side=other
            view.previewCompanion=true
            booth.cleanFilm=true
        }
        if !movie {
            flat=CGContext(data:nil,width:Self.width,height:Self.height,bitsPerComponent:8,
                           bytesPerRow:0,space:space,bitmapInfo:flags)
            guard flat != nil else{throw BuildFailure("No projection surface")}
            return
        }
        let dest=URL(fileURLWithPath:"Previews/"+tag+"Stage.mp4")
        let temp=dest.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".mp4")
        let writer=try AVAssetWriter(outputURL:temp,fileType:.mp4)
        let settings:[String:Any]=[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:Self.width,
           AVVideoHeightKey:Self.height,AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:Self.dual ? 11_000_000:5_500_000]]
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        input.expectsMediaDataInRealTime = !CommandLine.arguments.contains("--lyric-reel") && !CommandLine.arguments.contains("--film-clips")
        let attributes:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
             kCVPixelBufferWidthKey as String:Self.width,kCVPixelBufferHeightKey as String:Self.height,
             kCVPixelBufferCGBitmapContextCompatibilityKey as String:true]
        let frames=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:attributes)
        guard writer.canAdd(input) else{throw BuildFailure("No H.264 encoder")}
        writer.add(input)
        guard writer.startWriting() else{throw writer.error ?? BuildFailure("Stage recorder unavailable")}
        writer.startSession(atSourceTime:.zero)
        url=temp;output=dest;video=writer;channel=input;adaptor=frames
    }
    private func paint(_ context:CGContext){
        NSGraphicsContext.saveGraphicsState()
        defer {NSGraphicsContext.restoreGraphicsState()}
        NSGraphicsContext.current=NSGraphicsContext(cgContext:context,flipped:false)
        context.saveGState()
        context.clip(to:view.bounds)
        view.draw(view.bounds)
        context.restoreGState()
        if let pitchPanel,let booth=view.booth {
            // Use the booth's own labels and gates from this exact mix.
            // Only an explicitly requested rehearsal gets the deck inset.
            context.saveGState()
            context.translateBy(x:28,y:CGFloat(Self.height)-28)
            context.scaleBy(x:1.38,y:-1.38)
            NSGraphicsContext.current=NSGraphicsContext(cgContext:context,flipped:true)
            box(R(x:0,y:0,width:220,height:215),consoleColor.withAlphaComponent(0.97),4,border)
            context.translateBy(x:13,y:-269)
            booth.drawPrintedPitch(pitchPanel,0,0,proof:true)
            context.restoreGState()
            NSGraphicsContext.current=NSGraphicsContext(cgContext:context,flipped:false)
        }
        if let side {
            side.previewTime=view.previewTime
            side.previewPair=view.previewPair
            side.previewMix=view.previewMix
            side.previewIncomingTime=view.previewIncomingTime
            context.saveGState()
            context.translateBy(x:CGFloat(Self.panel),y:0)
            context.clip(to:side.bounds)
            side.draw(side.bounds)
            context.restoreGState()
        }
    }
    // Feed the real projector from a file clock. This path is only used in
    // an offline rehearsal. Live recording always drops late frames.
    func rehearse(_ cue:LyricMoment,source:String,lines:[Caption],start:Double,frames:Int)throws {
        guard let booth=view.booth else{throw BuildFailure("Missing projector")}
        let score=view.moments
        booth.pumpFor(2){score.cue(lines:lines,at:cue.hit,track:source)==nil}
        guard score.cue(lines:lines,at:cue.hit,track:source)?.act==cue.act else{
            throw BuildFailure("Projector did not acquire the vocal cue")
        }
        try scene(start,frames:frames)
    }
    func scene(_ start:Double,frames:Int,custom:Bool=false,dive:Bool=false,pair:Edit?=nil,wall:Bool=false)throws {
        view.previewPair=pair
        guard let channel,let video else{throw BuildFailure("Missing projector")}
        let audition=CommandLine.arguments.contains("--make-preview")
        let marker=dataRoot.appendingPathComponent("on-air")
        var expectedDive=0
        for index in 0..<frames {
            try autoreleasepool {
                if audition && index.isMultiple(of:12) {
                    if let date=try? marker.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                       date.timeIntervalSinceNow > -6 {
                        video.cancelWriting()
                        throw BuildFailure("Stopped for live audio")
                    }
                    if index.isMultiple(of:72) {print("Rendering",index,frames)}
                }
                let limit=CACurrentMediaTime()+3
                while !channel.isReadyForMoreMediaData && video.status == .writing && CACurrentMediaTime()<limit {
                    Thread.sleep(forTimeInterval:0.003)
                }
                let time=Double(index)/24
                view.previewTime=start+time
                if let edit=pair,let b=view.booth {
                    let t=start+time-edit.start
                    if t>=0 {
                        let local=(edit.tunak || edit.holi) ? t:t*edit.b.speed
                        let p=clamp(local/(edit.unit*edit.beats))
                        view.previewMix=(edit.kind,p)
                        view.previewIncomingTime=edit.incoming(at:local)
                        if Self.showPads,let score=edit.pitchPerformance {
                            pitchPanel=local<edit.unit*(edit.beats+2)
                                ? .init(part:score,beat:local/edit.unit,beats:edit.beats):nil
                        }
                        b.cross=p
                        if edit.holi || edit.tunak {
                            if p>=0.25 {expectedDive+=1}
                        } else if p>0 && p<1 {expectedDive+=1}
                    }
                }
                if dive,let b=view.booth {
                    let a=b.decks[0],incoming=b.decks[1]
                    let z=(start+time-a.grid)/a.beat-96
                    if z >= -16 {
                        let pos=clamp((z+16)/32)
                        view.previewMix=(3,pos)
                        view.previewIncomingTime=incoming.grid+(128+z)*incoming.beat
                        b.cross=pos
                        expectedDive+=1
                    }
                }
                next=time
                try frame(time,row:0,inMix:false)
            }
        }
        if let side {
            print("Main film",view.filmProofFrames,"separate wall",side.ledFrames,"of",frames)
            guard side.ledFrames==frames,side.filmProofFrames==0,view.ledFrames==0,view.letteredFrames==0
            else {throw BuildFailure("Outputs leaked into each other")}
        } else if CommandLine.arguments.contains("--led") || CommandLine.arguments.contains("--directed"){
            print("LED frames",view.ledFrames,"film frames",view.filmProofFrames,"of",frames)
            // The user can choose a section between two light breaks. The
            // dedicated lighting test still requires a real change of source.
            guard (view.ledFrames>0 || (audition && !wall)),
                  view.ledFrames+view.filmProofFrames>=frames else {throw BuildFailure("Missing LED picture")}
            guard view.letteredFrames<=frames else {throw BuildFailure("The wall and film both claimed a lyric")}
        }
        guard total==frames,misses==0 else{throw BuildFailure("Incomplete offline rehearsal")}
        if wall {
            guard view.ledFrames==frames,view.filmProofFrames==0 else{throw BuildFailure("Missing wall-program frames")}
            print("Light show frames",view.ledFrames,"of",frames)
        }
        if custom {
            guard view.filmProofFrames==frames else{throw BuildFailure("Custom film missed frames or used fallback")}
            print("Custom film frames",view.filmProofFrames,"of",frames)
        }
        if let pair {
            let verified=(pair.holi || pair.tunak) ? view.pairFrames:view.spliceFrames
            print("Incoming film frames",verified,"of",expectedDive)
            guard expectedDive>0,verified==expectedDive else{throw BuildFailure("Incoming film routing failed")}
        }
        if dive {
            guard expectedDive>0,view.diveProofFrames==expectedDive else{throw BuildFailure("Missing DÁKITI handoff")}
            print("DÁKITI / Players composite",expectedDive,"frames")
        }
        try finish(Double(frames)/24,0)
    }
    func frame(_ t:Double,row:Int,inMix:Bool)throws {
        // Retain 24 Hz across the whole movie or the busiest parts of a
        // rehearsal. Long non-mix sections are sampled just four times/s.
        let entering=inMix && !active.contains(row)
        guard t>=next || entering else{return}
        let began=CACurrentMediaTime()
        let period=video != nil || inMix ? 1.0/24:0.25
        next=(entering || t-next>period ? t:next)+period
        if let g=flat {paint(g)}
        else if let video,let channel,let adaptor {
            guard video.status == .writing else{throw video.error ?? BuildFailure("Encoder stopped")}
            guard channel.isReadyForMoreMediaData,let pool=adaptor.pixelBufferPool else{misses+=1;return}
            var value:CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&value)==kCVReturnSuccess,let value,
                  CVPixelBufferLockBaseAddress(value,[])==kCVReturnSuccess else{misses+=1;return}
            do {
                defer{CVPixelBufferUnlockBaseAddress(value,[])}
                guard let g=CGContext(data:CVPixelBufferGetBaseAddress(value),width:Self.width,height:Self.height,
                    bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(value),space:space,bitmapInfo:flags)
                else{throw BuildFailure("Frame render unavailable")}
                paint(g)
            }
            guard adaptor.append(value,withPresentationTime:CMTime(seconds:t,preferredTimescale:60000))
            else{throw video.error ?? BuildFailure("Encoder rejected projection frame")}
        }
        if inMix {
            if !entering {wallGap=max(wallGap,t-last)}
            active.insert(row)
            crossings[row,default:0]+=1
        }
        costs.append(1000*(CACurrentMediaTime()-began));total+=1;last=t
    }
    func finish(_ elapsed:Double,_ count:Int)throws{
        if let video,let url,let output {
            video.endSession(atSourceTime:CMTime(seconds:elapsed,preferredTimescale:60000))
            channel?.markAsFinished()
            let ready=DispatchSemaphore(value:0)
            video.finishWriting{ready.signal()}
            guard ready.wait(timeout:.now()+15) == .success,video.status == .completed else{
                throw video.error ?? BuildFailure("Video failed to finish")
            }
            if FileManager.default.fileExists(atPath:output.path) {_ = try FileManager.default.replaceItemAt(output,withItemAt:url)}
            else{try FileManager.default.moveItem(at:url,to:output)}
            self.url=nil
        }
        let sorted=costs.sorted()
        guard !sorted.isEmpty else{throw BuildFailure("No projection frames")}
        let quality=String(format:"p50 %.2f ms, p95 %.2f ms, max %.2f ms, longest in-mix interval %.1f ms",
            sorted[sorted.count/2],sorted[sorted.count*95/100],sorted.last!,wallGap*1000)
        print("Stage \(Self.width)x\(Self.height)",total,"frames",crossings.count,"handoffs, encoder skips",misses,quality)
        guard active==Set(0..<count),crossings.values.allSatisfy({$0>=3}) else{
            throw BuildFailure("A projection handoff was missed")
        }
    }
    deinit{
        if video?.status == .writing {video?.cancelWriting()}
        if let url {try? FileManager.default.removeItem(at:url)}
    }
}


extension Booth {
    func pumpFor(_ seconds:Double,while running:()->Bool) {
        let until=clock+seconds
        while running() && clock<until {
            autoreleasepool {RunLoop.current.run(until:Date().addingTimeInterval(0.015));tick()}
        }
    }
    func auditLibrary()throws {
        let cache=CueLibrary.shared
        prepareCues()
        while cache.running {autoreleasepool { RunLoop.main.run(until:Date().addingTimeInterval(0.10)) }}
        refreshStems();refreshWords()
        let tracks=library.filter{$0.file != nil}
        var rows=["Title\tArtist\tCrates\tLength (s)\tBPM\tKey\tSource LUFS\tGain (dB)\tEnergy\tOpening (s)\tDrop (s)\tPads\tVocal stem\tVoiced (s)\tLyrics\tWords"]
        var grids=0,drops=0,stems=0,pads=0
        for t in tracks {
            guard let a=t.analysis else{print("No analysis",t.title);continue}
            let marks=cache.hints(t)
            func num(_ value:Double?)->String {value.map{String(format:"%.2f",$0)} ?? ""}
            if t.bpm>0 {grids+=1}
            if marks.drop != nil {drops+=1}
            if t.stem?.frames==a.frames {stems+=1}
            if marks.pads.count==8 && marks.pads.allSatisfy({$0>=0 && $0<a.seconds}) {pads+=1}
            var row=[t.title,t.genre,t.crates.joined(separator:" / "),num(a.seconds),t.bpm>0 ? num(t.bpm):"Free",a.key]
            row+=[num(a.loudness),num(a.gain),num(a.energy),num(a.opening),num(marks.drop),String(marks.pads.count)]
            row+=[t.stem?.frames==a.frames ? "Ready":"",num(t.stem?.voicedSeconds),lyricSources[t.index] ?? t.stem?.lyricStatus ?? "",String(transcripts[t.index]?.count ?? 0)]
            rows.append(row.map{$0.replacingOccurrences(of:"\t",with:" ").replacingOccurrences(of:"\n",with:" ")}.joined(separator:"\t"))
        }
        try (rows.joined(separator:"\n")+"\n").write(toFile:"Previews/LibraryAnalysis.tsv",atomically:true,encoding:.utf8)
        print("Library",tracks.count,"prepared",analyzedCount,"grids",grids,"cue banks",pads,"drops",drops,"failures",cache.failed)
        print("All four parts",splitCount,"of",localCount)
        print("Vocal stems",stems,"lyrics",lyricSources.count,"party",crate.filter{$0.file != nil}.count,"genres",genreCounts)
        let profiles=tracks.compactMap{$0.analysis}
        let verified=profiles.filter{$0.neuralStamp != nil}
        print("Neural fits",verified.count,"of",profiles.count,"switch candidates",verified.reduce(0){$0+($1.phrases.changes?.count ?? 0)},"bass maps",tracks.filter{$0.bassMap != nil}.count)
        print("Lyric sources",Dictionary(grouping:lyricSources.values,by:{$0}).mapValues{$0.count})
        print("Acoustic timing",sungTracks.count,"tracks")
        for t in tracks where lyricSources[t.index]=="SYNC" || sungTracks.contains(t.index) {
            guard let words=transcripts[t.index],let grouped=captions[t.index],
                  words.count==grouped.reduce(0,{$0+$1.words.count}),
                  zip(words,words.dropFirst()).allSatisfy({$0.end<=$1.start}) else{throw BuildFailure("Damaged caption timeline")}
        }
        precondition(analyzedCount==tracks.count && pads==tracks.count && cache.failed==0)
    }
}

// No microphone or audio output. Install a pre-master tap in the check
// process only and keep the real hardware output muted.
private final class BoothCapture {
    let bus:AVAudioMixerNode,pcm:AVAudioPCMBuffer
    private let decks:[Deck],sourceMisses:[Int]
    private(set) var host:UInt64=0,missed=0
    private var sampleEnd:AVAudioFramePosition?
    init(_ booth:Booth){
        pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(68*rate))!
        booth.engine.mainMixerNode.outputVolume=0
        decks=booth.decks;sourceMisses=decks.map{$0.stems.missed}
        bus=booth.program.safetyTrim
        bus.installTap(onBus:0,bufferSize:1024,format:stereo){[weak self] b,when in
            guard let self else{return}
            let cursor=self.pcm.frameLength
            let n=min(self.pcm.frameCapacity-cursor,b.frameLength)
            if n==0 {return}
            if cursor==0 {self.host=when.hostTime}
            if when.isSampleTimeValid {
                if let end=self.sampleEnd,end != when.sampleTime {self.missed+=Int(abs(end-when.sampleTime))}
                self.sampleEnd=when.sampleTime+AVAudioFramePosition(n)
            }
            for c in 0...1 {
                (self.pcm.floatChannelData![c]+Int(cursor)).update(from:b.floatChannelData![c],count:Int(n))
            }
            self.pcm.frameLength+=n
        }
    }
    func stop(_ name:String)throws {
        bus.removeTap(onBus:0)
        try testWave(pcm,name)
        let blockMisses=decks.indices.map{decks[$0].stems.missed-sourceMisses[$0]}
        print("Captured",name,"deck callbacks lost",blockMisses,"tap sample gaps",missed,"peak",stereoPeak(pcm))
        guard blockMisses.allSatisfy({$0==0}),missed==0 else{throw BuildFailure("An audio block was dropped during "+name)}
    }
}

private func testWave(_ buffer:AVAudioPCMBuffer,_ name:String)throws {
    let url=URL(fileURLWithPath:"Previews/"+name+".wav")
    let file=try AVAudioFile(forWriting:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,
                      AVSampleRateKey:rate,AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:24])
    try file.write(from:buffer)
}

extension Booth {
    private func checkShelves()throws {
        // Isolate A in the left channel, B in the right. A level test alone
        // cannot distinguish moving a fader from actually killing the bass.
        func tones(_ channel:Int,_ f:Double)->SongSide {
            let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(40*rate))!
            pcm.frameLength=pcm.frameCapacity
            for i in 0..<Int(pcm.frameLength) {
                let phase=2*pi*Double(i)/rate
                pcm.floatChannelData![channel][i]=Float(0.19*sin(f*phase)+0.08*sin(8100*phase)+0.07*sin(940*phase))
                pcm.floatChannelData![1-channel][i]=0
            }
            return SongSide(pcm,120,0,0,nil)
        }
        let left=tones(0,60),right=tones(1,80)
        for kind in [3,17,20,21,22,23] where renderedMove(kind) {
            let e=Edit(prepared:left,next:right,style:kind,exit:30,hit:30,bars:kind==23 ? 8:4)!
            let audio=try e.render()
            if kind==3 {try testWave(audio,"EQProbe")}
            func amp(_ side:Int,_ hz:Double,_ when:Double)->Double {
                let start=Int((e.overlap*when-0.10)*rate)
                var s=0.0,c=0.0
                for j in 0..<8820 {
                    let x=Double(audio.floatChannelData![side][j+start]),phase=Double(j)*2*pi*hz/rate
                    s+=sin(phase)*x;c+=cos(phase)*x
                }
                return hypot(s,c)/4410
            }
            let pre=kind==23 ? 0.25:0.34,post=1-pre
            let out=amp(0,60,pre),into=amp(1,80,post)
            let before=20*log10(max(1e-8,amp(1,80,pre))/into)
            let after=20*log10(max(1e-8,amp(0,60,post))/out)
            let highs=amp(1,8100,0.34)
            print(String(format:"%@ • B low %.2f dB before, A low %.2f dB after, B hats %.4f",e.label,before,after,highs))
            fflush(stdout)
            if [3,17,23].contains(kind) {precondition(before < -22 && after < -22 && highs>0.005 && out>0.09 && into>0.09)}
        }
    }

    private func captureMixer(_ name:String){
        let width=1400,height=644
        guard let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
                bytesPerRow:0,bitsPerPixel:0),let context=NSGraphicsContext(bitmapImageRep:image) else{return}
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:context.cgContext,flipped:true)
        context.cgContext.translateBy(x:0,y:CGFloat(height))
        context.cgContext.scaleBy(x:1,y:-1)
        draw(bounds)
        NSGraphicsContext.restoreGraphicsState()
        try! image.representation(using:.jpeg,properties:[.compressionFactor:0.92])!.write(to:dataRoot.appendingPathComponent(name+".jpg"))
    }
    func checkBass(_ shot:(NSView,String)->Void)throws {
        func verify(_ ok:Bool,_ line:Int = #line)throws {
            if !ok {
                let status=decks.map{String(format:"%@ on=%d pos=%.3f low=%.6f mid=%.6f", $0.track.title,$0.running ? 1:0,$0.position,$0.knobs[2],$0.knobs[1])}
                throw BuildFailure("Bass check failed at line \(line) • \(message) \(status)")
            }
        }
        try checkShelves()
        let testLoop=CommandLine.arguments.contains("--loop-exchange"),testStyle=testLoop ? 16:3
        let custom=CommandLine.arguments.contains("--loop-example")
        if custom {
            for (i,match) in ["Don't You Worry Child","I Gotta Feeling"].enumerated() {
                guard let song=library.first(where:{$0.title.hasPrefix(match)}) else{throw BuildFailure("Missing "+match)}
                load(song,i)
            }
            pumpFor(15){!loading.isEmpty}
        }
        let a=decks[0],b=decks[1],record=BoothCapture(self)
        try verify(ready())
        cross=0;levels()
        let initial=b.position
        b.knob(1,-0.11);b.knob(2,0.18)
        a.seek(custom ? 47:testLoop ? 123.5:a.cue+20*a.beat,play:true)
        pumpFor(0.32){true}
        choose(testStyle)
        guard let e=makeEdit() else{throw BuildFailure("No compatible test songs • "+message)}
        try verify(armExchange(e,to:1))
        try verify(exchange != nil && a.edit==nil && b.edit==nil && b.knobs[2]>=0.16)
        cancel()
        try verify(exchange==nil && !b.running && b.knobs[1]==(-0.11) && b.knobs[2]==0.18 && abs(b.position-initial)<0.001)
        b.knob(1,0);b.knob(2,0)
        choose(testStyle);launch()
        pumpFor(2.5){rendering}
        guard let current=exchange,let handoff=auto else{throw BuildFailure("Could not arm live test • "+message)}
        if testLoop {
            try verify(current.edit.isLoopExchange && a.mixLoop != nil && b.mixLoop != nil)
            guard let m=current.edit.bassMatch else{throw BuildFailure("Unmatched loop")}
            print("Loop match",m.description,"strength",m.confidence,"starting",current.edit.start,"into",current.edit.hit)
            fflush(stdout)
            try testWave(current.edit.render(),"LoopPreview")
        }
        let start=handoff.at,window=handoff.len,video=CommandLine.arguments.contains("--bass-video")
        var sawA=false,sawB=false,testedStall=false,sawReturn=false
        var log=["seconds\tlow_A\tlow_B\tfilter_A\tfilter_B\tmid_A\tmid_B\thi_A\thi_B\tcross\tfader_A\tfader_B\tgain_A\tgain_B\tB_tempo\tphase_ms"]
        var frames=[String](),nextFrame=start-2.0,errors=[Double]()
        while auto != nil && clock<start+window+2 {
            let t=(clock-start)/window
            if !video && !testedStall && t>0.5-0.122/window {
                // Deliberately block AppKit at the pivot. The AU controls must
                // travel all the way to the second side without a UI tick.
                Thread.sleep(forTimeInterval:0.26)
                // The clock must advance through the midpoint during a UI
                // stall, even on the deliberately longer, staged fade.
                if !testLoop {try verify(current.read().x>=0.497)}
                testedStall=true
            }
            autoreleasepool {
                RunLoop.main.run(until:Date().addingTimeInterval(0.012))
                tick()
            }
            guard exchange != nil else{break}
            try verify(a.edit==nil && b.edit==nil && a.running && b.running)
            let snapshot=pad.snapshot(self)
            try verify(snapshot.decks[0].knobs==a.knobs && snapshot.decks[1].knobs==b.knobs)
            let now=mach_absolute_time(),phase:Double
            if t>0.15,let source=a.beatAtHost(now),let next=b.beatAtHost(now) {
                phase=beatCorrection(next,source)*a.beat*1000
                errors.append(abs(phase))
            }else{phase=0}
            let state=[clock-start,a.knobs[2],b.knobs[2],a.knobs[3],b.knobs[3],a.knobs[1],b.knobs[1],a.knobs[0],b.knobs[0],cross,a.volume,b.volume,Double(a.eq.bands[2].gain),Double(b.eq.bands[2].gain),Double(b.speed.rate),phase]
            log.append(state.map{String(format:"%.5f",$0)}.joined(separator:"\t"))
            if video && clock>=nextFrame {
                let name=String(format:"frameBass%04d",frames.count)
                frames.append(name+"\t"+String(clock-start))
                autoreleasepool {captureMixer(name)}
                nextFrame += 1.0/24
            }
            if testLoop && t>0.33 && t<0.92 {
                try verify(a.insert.volume>0 && a.programGain==0 && a.loopLit && b.loopLit)
                try verify(a.position>=current.edit.start-0.003 && a.position<=current.edit.start+Double(current.edit.bassMatch?.period ?? 2)*a.beat+0.003)
                try verify(snapshot.decks[0].loop && snapshot.decks[1].loop)
            }
            if t>0.85 && a.knobs[2] > -0.95 && a.knobs[2] < -0.06 {
                guard a.programGain+a.insert.volume < 0.001 && cross>=0.9999 else{throw BuildFailure("EQ returned on an audible channel")}
                sawReturn=true
            }
            if t>0.32 && t<0.39 && !sawA {
                try verify(b.eq.bands[2].gain < -25 && a.eq.bands[2].gain > -0.1 && b.programGain>0.04)
                sawA=true;if !video {shot(self,testLoop ? "LoopBefore":"BassBefore")}
            }
            if t>(testLoop ? 0.83:0.64) && t<0.92 && !sawB {
                try verify(a.eq.bands[2].gain < -25 && b.eq.bands[2].gain > -0.1 && a.programGain+a.insert.volume>0.02)
                sawB=true;if !video {shot(self,testLoop ? "LoopAfter":"BassAfter")}
            }
        }
        if video {
            while clock<start+window+1.5 {
                RunLoop.main.run(until:Date().addingTimeInterval(0.012));tick()
                if clock>=nextFrame {
                    let name=String(format:"frameBass%04d",frames.count)
                    frames.append(name+"\t"+String(clock-start))
                    autoreleasepool {captureMixer(name)}
                    nextFrame+=1.0/24
                }
            }
        }
        pumpFor(0.42){true}
        let prefix=testLoop ? "LoopExchange":"LiveExchange"
        try record.stop(prefix)
        try verify(!a.loopLit && !b.loopLit && a.insert.volume==0)
        let hostStart=Double(mach_absolute_time())-Double(record.host)
        let offset=AVAudioTime.seconds(forHostTime:UInt64(max(0,hostStart)))-(clock-start)
        try (log.joined(separator:"\n")+"\n").write(toFile:"Previews/"+prefix+".tsv",atomically:true,encoding:.utf8)
        if video {try ([String(offset)]+frames).joined(separator:"\n").write(toFile:".build/bass-frames.tsv",atomically:true,encoding:.utf8)}
        let median=errors.isEmpty ? 999:errors.sorted()[errors.count/2]
        print("Live",current.edit.label,"bars",current.edit.bars,"host offset",offset,"duration",window,"median phase ms",median,"worst",errors.max() ?? 0,"frames",frames.count)
        fflush(stdout)
        try verify(sawA && sawB && sawReturn && (testedStall || video) && auto==nil && exchange==nil && !a.running && b.running && cross==1)
        try verify(a.knobs.allSatisfy{abs($0)<0.001} && b.knobs.allSatisfy{abs($0)<0.001})
        try verify(median<32)
        if testLoop && video {print("Live matched loop released at the planned beat");return}
        b.seek(testLoop ? 96.5:b.cue+32*b.beat,play:true);a.seek(a.cue,play:false)
        pumpFor(0.2){true}
        choose(testStyle);launch()
        pumpFor(2.5){rendering}
        guard let reverse=auto else{throw BuildFailure("Reverse mix unavailable • "+message)}
        pumpFor(70){clock<reverse.at+0.30*reverse.len}
        try verify(exchange != nil && a.knobs[2] < -0.99)
        // A fader touch must leave the audio writer in charge. Only explicit
        // takeover hands both sounding loops back to the controller.
        let high=a.knobs[0]
        pad.handle(PadCommand(action:"high",deck:0,value:0.25))
        try verify(auto != nil && exchange != nil && a.knobs[0]==high)
        pad.handle(PadCommand(action:"takeover",deck:0,value:1))
        pad.handle(PadCommand(action:"high",deck:0,value:0.25))
        try verify(auto==nil && exchange==nil && a.running && b.running && a.knobs[0]==0.25 && a.knobs[2] < -0.99)
        if testLoop {
            try verify(a.loopStart != nil && b.loopStart != nil && [2.0,4.0].contains(where:{abs(a.loopLength-$0*a.beat)<0.001}))
            print("Loop landed, count-in cleared and live manual loops inherited")
        }
        print("Pre-roll cancellation, independent EQ, restored trims, iPad takeover and reverse mix passed")
    }
}

extension Booth {
    // Keep tests and locally saved examples on the practice selection.
    var testSelection:Set<Int> {
        let source=(try? String(contentsOf:partyRoot.appendingPathComponent("Credits.md"),encoding:.utf8)) ?? ""
        let original=source.components(separatedBy:"\n").filter{$0.contains("[NCS terms]")}
        return Set(library.compactMap { t in
            guard let file=t.file else{return nil}
            let name=file.deletingPathExtension().lastPathComponent
            if original.contains(where:{$0.contains("["+name+"]")}) || name.contains("[NCS") {return nil}
            return t.index
        })
    }
    func exerciseProgram(_ shot:(NSView,String)->Void)throws {
        let args=CommandLine.arguments
        func value(_ key:String)->String? {
            guard let i=args.firstIndex(of:key),args.indices.contains(i+1) else{return nil}
            return args[i+1]
        }
        let durations=(value("--minutes") ?? "60").split(separator:",").compactMap{Int($0)}
        let genre=Set((value("--genres") ?? "").split(separator:",").map(String.init))
        let filename=value("--label") ?? "Program"
        let music=testSelection
        engine.mainMixerNode.outputVolume=0
        partyOnly = !args.contains("--all")
        guard let arc=SetArc(rawValue:value("--arc") ?? "open") else{throw BuildFailure("Invalid arc")}
        setArc=arc;skipPlayed = !args.contains("--encores");openSetPanel()
        if args.contains("--video-only") {
            FilmLibrary.shared.refresh(wait:true)
            setVideoOnly=true
        }
        for (name,role) in [("--pin-first",SetPins.Role.first),("--pin-in",.include),("--pin-last",.last)] {
            if let title=value(name) {
                let selections=availableTracks.filter{$0.file != nil && $0.title==title}
                guard selections.count==1 else{throw BuildFailure("Choose one exact local title • "+title)}
                setPin(role,for:selections[0])
            }
        }
        if args.contains("--exercise-ui") {
            // Use the exact AppKit hit regions even when the main window is offscreen.
            shot(self,"DurationPicker")
            func click(_ x:Double,_ y:Double)throws {
                guard let action=hits.last(where:{$0.0.contains(NSPoint(x:x,y:y))})?.1 else{throw BuildFailure("Missing control at \(x),\(y)")}
                action()
            }
            for (x,minutes) in [(29,5),(84,15),(120,30),(170,45),(221,60),(290,90),(339,120)] {
                try click(Double(x),libraryTop+84)
                guard setMinutes==minutes else{throw BuildFailure("Duration control \(minutes)")}
            }
            for pace in 0...2 {
                try click(Double(91+pace*100),libraryTop+166)
                guard setPace==pace else{throw BuildFailure("Pace control \(pace)")}
            }
            try click(190,libraryTop+210)
            guard preparingSet else{throw BuildFailure("Build did not start")}
            stopBuilding();pumpFor(0.2){true}
            guard !preparingSet && setRows.isEmpty else{throw BuildFailure("Build cancellation failed")}
            print("All duration and pace hit targets, start and cancel passed")
        }
        for length in durations {
            let started=clock,tag=filename+String(length)
            clearSet();setMinutes=length;setGenres=genre;setPace=Int(value("--pace") ?? "0") ?? 0
            guard (1...180).contains(length),(0...2).contains(setPace) else{throw BuildFailure("Invalid test configuration")}
            if let title=value("--open") {
                guard let saved=savedSets.first(where:{$0.title==title && $0.minutes==length}) else{throw BuildFailure("Missing performance "+title)}
                openSet(saved)
            }else{
                buildSet(title:value("--save"),selection:music)
            }
            if !args.contains("--no-shot") {
                pumpFor(2.0){preparingSet && setProgress<0.12}
                if preparingSet {autoreleasepool {shot(self,tag+"Preparing")}}
            }
            pumpFor(420){preparingSet}
            let buildTime=clock-started
            print(tag,setStatus,String(format:"%.1f s",buildTime));fflush(stdout)
            guard !setRows.isEmpty,!preparingSet,let end=setRows.last?.end else{throw BuildFailure("Build failed • "+setStatus)}
            if args.contains("--video-only") && (!setVideoOnly || !setRows.allSatisfy({ FilmLibrary.shared.contains($0.track) })) {
                throw BuildFailure("Program included a track without matching footage")
            }
            if args.contains("--save") {
                guard let match=savedSets.first(where:{$0.id==currentSetID}) else{throw BuildFailure("Save failed • "+setStatus)}
                let check=try match.read(library,cancelled:{false})
                guard match.arc==setArc,match.fresh==skipPlayed,check.count==setRows.count,
                      zip(check,setRows).allSatisfy({$0.track.index==$1.track.index && $0.at==$1.at && $0.style==$1.style && $0.clip?.frameLength==$1.clip?.frameLength}) else{throw BuildFailure("Disk round trip failed")}
            }
            if !args.contains("--no-shot") {autoreleasepool {shot(self,tag)}}
            let ids=setRows.map{$0.track.index}
            let selected=Set(setRows.flatMap{$0.track.crates})
            guard Set(ids).count==ids.count,Set(setRows.map{$0.track.song.record}).count==ids.count,genre.isSubset(of:selected),
                  setRows.allSatisfy({genre.isEmpty || !Set($0.track.crates).isDisjoint(with:genre)}) else{throw BuildFailure("Duplicate or incorrect genre")}
            let pace=SetPace(setPace)
            var table=["Start\tPlay\tArtist\tTitle\tBPM\tKey\tPitch\tSource in\tSource out\tMove\tBars\tWhy"]
            var kinds=[String:Int](),adjacent=0,onPace=0,probable=0
            for (i,row) in setRows.enumerated() {
                let seconds=row.cue+row.sourceSpan
                guard abs(row.at-(i==0 ? 0:setRows[i-1].end))<0.001,row.span>0,seconds<=row.length,
                      (i==setRows.count-1 ? row.clip==nil:row.clip != nil) else{throw BuildFailure("Invalid timeline at \(i)")}
                let label=row.style<0 ? "Fade":moveNames[row.style]
                if row.style>=0 {kinds[label,default:0]+=1}
                if i>0 && row.style==setRows[i-1].style {adjacent+=1}
                if (pace.lower-0.01...pace.upper+0.01).contains(row.span) {onPace+=1}
                if let clip=row.clip {
                    let beats=Double((row.blendBars ?? editBars(row.style))*4)
                    let next=setRows[i+1],beat=row.track.bpm>0 ? 60/row.track.bpm:0.5
                    let tail=4*(next.track.bpm>0 ? 60/next.track.bpm:0.5)
                    let runtime=beats*beat/row.tempo+tail/next.tempo
                    let ratio=row.onDeck ? 1:next.tempo
                    guard abs(Double(clip.frameLength)/rate/ratio-runtime)<0.002,
                          row.span-beats*beat/row.tempo>2.7 else{throw BuildFailure("Bad mix duration at \(i)")}
                    if longOverlap(row.style) {
                        guard abs(row.track.bpm*row.tempo-next.track.bpm*next.tempo)<0.05 else{throw BuildFailure("Unsynced overlay at \(i)")}
                        probable+=1
                    }
                    if row.style==9 && setRows[..<i].suffix(7).contains(where:{$0.style==9}) {throw BuildFailure("Wordplay repeated")}
                }
                let key=row.track.tags?.key.flatMapKey(row.shift) ?? ""
                let fields=[String(format:"%.3f",row.at),String(format:"%.2f",row.span),row.track.genre,row.track.title,
                            String(format:"%.2f",row.track.bpm*row.tempo),key,String(row.shift),String(format:"%.3f",row.cue),
                            String(format:"%.3f",seconds),label,String(row.blendBars ?? 0),row.reason]
                table.append(fields.joined(separator:"\t"))
            }
            print("Target",length,"min, timing",end,"seconds. In pace",onPace,"of",setRows.count,"synced overlaps",probable,"adjacent repeats",adjacent)
            print(kinds);fflush(stdout)
            try (table.joined(separator:"\n")+"\n").write(toFile:"Previews/"+tag+".tsv",atomically:true,encoding:.utf8)
            if !args.contains("--short") && abs(end-Double(length)*60)>0.01 {throw BuildFailure("Unexpected short set")}
            if args.contains("--short") && end>=Double(length)*60 {throw BuildFailure("Expected a shorter selection")}
            if args.contains("--preview"),let i=setRows.firstIndex(where:{liveExchange($0.style)}) {
                let trims=decks.map{$0.knobs},fader=cross
                previewSetRow(i);pumpFor(0.38){true}
                guard audition.isPlaying,cueMix != nil,decks.map({$0.knobs})==trims,cross==fader else{throw BuildFailure("Audition state changed • "+setStatus)}
                previewSetRow(i)
                guard cueMix==nil && !audition.isPlaying else{throw BuildFailure("Preview did not stop")}
            }
            if args.contains("--revise") {
                guard args.contains("--isolated"),let source=savedSets.first(where:{$0.id==currentSetID}) else{
                    throw BuildFailure("Use an isolated saved set for revision checks")
                }
                let moves=transitionMenu().items.filter{$0.action != nil}
                guard moves.map({$0.tag})==Array(moveNames.indices) else{throw BuildFailure("Incomplete moves menu")}
                let original=setRows
                var options=0
                for index in setRows.indices.dropLast(){
                    let seen=transitionMenu(index).items.filter{$0.action != nil}.map{$0.tag}
                    let allowed=moveNames.indices.filter{original[index].style==$0 || original[index].accepts($0,to:original[index+1])}
                    guard seen==allowed,seen.count>1 else{throw BuildFailure("No substitutions at \(index)")}
                    options+=seen.count-1
                }
                let j=original.indices.dropLast().first{original[$0].accepts(3,to:original[$0+1])} ?? 0
                guard let button=transitionMenu(j).items.first(where:{$0.action != nil && $0.state != .on && $0.tag==3}) ??
                    transitionMenu(j).items.first(where:{$0.action != nil && $0.state != .on}) else{throw BuildFailure("Empty move picker")}
                if let selector=button.action {_=NSApplication.shared.sendAction(selector,to:button.target,from:button)}
                pumpFor(45){preparingSet}
                guard let saved=savedSets.first(where:{$0.id==currentSetID}),saved.id != source.id else{throw BuildFailure("Edit not saved • "+setStatus)}
                let copy=try saved.read(library,cancelled:{false})
                let previous=try source.read(library,cancelled:{false})
                guard copy.count==original.count,previous.count==original.count else{throw BuildFailure("Missing tracks in revised set")}
                for i in original.indices {
                    let a=original[i],b=copy[i]
                    guard previous[i].style==a.style,a.at==b.at,a.span==b.span,a.track.index==b.track.index,
                          a.cue==b.cue,b.style==(i==j ? button.tag:a.style),i==j || a.clip===setRows[i].clip else{
                        throw BuildFailure("Unexpected change at \(i)")
                    }
                }
                print("Verified \(moves.count) moves, \(options) substitutions, revised mix \(j+1), preserved original and duration")
                let revised=setRows[j]
                var columns=table[j+1].components(separatedBy:"\t")
                columns[9]=moveNames[revised.style];columns[10]=String(revised.blendBars ?? 0);columns[11]=revised.reason
                table[j+1]=columns.joined(separator:"\t")
                try (table.joined(separator:"\n")+"\n").write(toFile:"Previews/"+tag+"Revised.tsv",atomically:true,encoding:.utf8)
                if !args.contains("--no-shot") {autoreleasepool {shot(self,tag+"Revised")}}
            }
            if args.contains("--through") || args.contains("--live-hour") {
                try playProgram(tag,seek:!args.contains("--live-hour"),shot:shot)
            }
        }
    }

    private func playProgram(_ tag:String,seek:Bool,shot:(NSView,String)->Void)throws {
        let total=setRows.last!.end
        let fullCapture=CommandLine.arguments.contains("--capture-program")
        let movie=CommandLine.arguments.contains("--stage-movie")
        let liveStage=movie || CommandLine.arguments.contains("--stage-live")
        let projection=try liveStage ? LiveStageProbe(self,tag,movie:movie):nil
        let recording=try fullCapture ? LongProgramCapture(self,tag):nil
        playSet()
        pumpFor(25){performingSet && setIndex<0}
        guard setIndex==0,performingSet else{throw BuildFailure("Could not play • "+setStatus)}
        let begin=clock
        recording?.markStart()
        var activeRow = -1,staged = -1,visits=0,seen=[Int](),lastBeat=begin
        var events=["Row\tWall seconds\tShow seconds\tHandoff"]
        let file="Previews/"+tag+"Playback.tsv"
        while performingSet && clock<begin+total+80 {
            autoreleasepool{RunLoop.main.run(until:Date().addingTimeInterval(liveStage ? 0.010:0.02));tick()}
            let row=setRows[setIndex],d=decks[setIndex%2]
            let wall=clock-begin
            if activeRow != setIndex {
                activeRow=setIndex;visits+=1;lastBeat=clock
                let show=row.at+(d.position-row.cue)/row.tempo
                let label=row.style<0 ? "Fade":moveNames[row.style]
                events.append("\(setIndex+1)\t\(wall)\t\(show)\t\(label)")
                try (events.joined(separator:"\n")+"\n").write(toFile:file,atomically:true,encoding:.utf8)
                print("Playing",setIndex+1,"wall",wall,"show",show,"next",label);fflush(stdout)
                if !CommandLine.arguments.contains("--no-shot") && (setIndex==1 || setIndex==setRows.count/2) {
                    autoreleasepool{shot(self,tag+"Live\(setIndex)")}
                }
                if !d.running || abs(d.speed.rate-Float(row.tempo))>0.001 {throw BuildFailure("Deck state mismatch at \(setIndex)")}
            }
            if let projection {
                try autoreleasepool {try projection.frame(wall,row:setIndex,inMix:auto != nil)}
            }
            if let plan=auto,seen.count==setIndex {
                guard plan.kind==row.style else{throw BuildFailure("Unexpected fallback from \(row.style) to \(plan.kind) at \(setIndex)")}
                seen.append(plan.kind)
            }
            if seek && staged != setIndex && (setDeckReady || row.style == -1) {
                let overlap=Double((row.blendBars ?? 1)*4)*d.beat
                let delta=row.style<0 ? 3.2*row.tempo:overlap+1.2*row.tempo
                d.seek(max(row.cue,row.cue+row.sourceSpan-delta),play:true)
                setTransport.skipped=true
                setTransport.arrive(row,now:clock,position:d.position)
                staged=setIndex
            }
            if clock-lastBeat>row.span+22 {throw BuildFailure("Playback stalled at \(setIndex)")}
        }
        let elapsed=clock-begin
        try recording?.finish(seek ? elapsed:total)
        try projection?.finish(elapsed,setRows.count-1)
        print("Played",visits,"tracks",seen.count,"handoffs, wall",elapsed,"requested",total,"drift",seek ? "seek test":String(elapsed-total),setStatus)
        fflush(stdout)
        guard visits==setRows.count,seen==setRows.dropLast().map({$0.style}),!performingSet,
              !decks.contains(where:{$0.running}),setStatus.hasPrefix("Set complete") else{throw BuildFailure("Playback incomplete • "+setStatus)}
        if !seek && abs(elapsed-total)>1.5 {throw BuildFailure("Show timing exceeded 1.5 seconds of drift")}
    }
}

private extension String {
    func flatMapKey(_ shift:Int)->String {NoteKey(self)?.name(shift) ?? self}
}

extension Booth {
    // Exercise the same cue selection, stem extraction, render and time/pitch
    // path as the live app. Raw clips and measured result tables stay local.
    func exerciseMoves(_ shot:(NSView,String)->Void)throws {
        let eligible=testSelection
        let songs=crate.filter{eligible.contains($0.index) && $0.bpm>0 && $0.analysis != nil}
        guard songs.count>10 else{throw BuildFailure("Need more local songs for the transition lab")}
        let folder=URL(fileURLWithPath:"Previews/MixLab")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let styles=moveNames.indices.filter{renderedMove($0) && $0 != 9}
        let attempts=CommandLine.arguments.contains("--quick-lab") ? 2:6
        var made=[Int:Int](),rows=["File\tStyle\tOut\tIn\tSource start\tSource end\tArrival\tBPM out\tBPM in\tSpeed\tShift\tBlend seconds\tSeconds\tPeak"]
        func loadTrack(_ t:Track,_ i:Int)throws{
            let d=decks[i],pcm=try t.decode(),profile=t.analysis!
            d.keyLock=false;d.grid=profile.grid;d.load(t,pcm)
            d.cue=profile.opening;d.seek(d.cue,play:false)
            installCues(i)
        }
        for (j,t) in songs.prefix(40).enumerated() {
            if styles.allSatisfy({made[$0,default:0]>=attempts}) {break}
            try autoreleasepool {
                let a=decks[0],b=decks[1]
                let candidates=songs.filter{u in
                    let m=DeckMatch(t,speed:1,shift:0,locked:false,to:u)
                    return t.index != u.index && m.synced && m.compatible
                }
                guard !candidates.isEmpty else{return}
                try loadTrack(t,0)
                let place=max(5,min(a.duration-35,a.cue+Double(24+8*(j%6))*a.beat))
                let normal=candidates[j%candidates.count]
                let bank=styles.filter{![19,25].contains($0)}+[19,25]
                for style in bank where made[style,default:0]<attempts {
                    var target=normal
                    if style==25 || style==19 {
                        let others=songs.filter{u in
                            let ratio=t.bpm/u.bpm
                            return style==19 ? abs(ratio-0.75)<0.019:(0.74...1.36).contains(ratio) && abs(ratio-1)>0.10
                        }
                        if others.isEmpty {continue}
                        target=others[j%others.count]
                    }
                    if b.track.index != target.index || b.manualCue || abs(b.position-b.cue)>0.00003 {try loadTrack(target,1)}
                    a.seek(place,play:false);b.seek(b.cue,play:false)
                    choose(style)
                    guard let e=makeEdit(),e.kind==style else{continue}
                    let name=String(format:"mix%02d-%02d",style,made[style,default:0])
                    let peak=try renderCheck(e,"MixLab/"+name)
                    let values=[e.start,e.start+e.beats*e.a.beat,e.hit,t.bpm,target.bpm,e.b.speed,Double(e.b.shift),e.overlap,e.seconds,Double(peak)]
                    rows.append(([name,e.label,t.title,target.title]+values.map{String(format:"%.5f",$0)}).joined(separator:"\t"))
                    made[style,default:0]+=1
                }
            }
            try (rows.joined(separator:"\n")+"\n").write(to:folder.appendingPathComponent("metrics.tsv"),atomically:true,encoding:.utf8)
            print("Rendered",rows.count-1,"through pair",j+1);fflush(stdout)
        }
        print("Coverage",made.sorted{$0.key<$1.key}.map{moveNames[$0.key]+" "+String($0.value)})
        let missing=styles.filter{made[$0,default:0]==0}
        if !missing.isEmpty {throw BuildFailure("No examples for "+missing.map{moveNames[$0]}.joined(separator:", "))}
        for style in [3,10,16,20,28] {choose(style);autoreleasepool{shot(self,"Bank\(bankIndex)")}}
        let stage=Stage(frame:R(x:0,y:0,width:800,height:450))
        stage.booth=self;stageWords=false
        for kind in moveNames.indices {
            stage.previewMix=(kind,0.61)
            autoreleasepool {shot(stage,"frameTestMove\(kind)")}
        }
        print("Projected",moveNames.count,"mix types")
    }
}

extension Booth {
    func auditBassPlans() throws {
        let known=library.filter{$0.bassMap != nil}
        print("Bass maps",known.count,"of",library.filter{$0.file != nil}.count)
        let planSet=known.filter{testSelection.contains($0.index) && $0.analysis != nil && $0.bpm>0}
        var count=0,tries=0,long=0,worst=0.0
        var report=["Source\tTarget\tLoop start\tTarget loop start\tBeats\tMatch\tBass pitch shift\tRhythm\tContour\tRuntime ms"]
        let large=CommandLine.arguments.contains("--catalog")
        for track in planSet.prefix(large ? 150:8) {
            guard let a=BassSource(track,cents:0) else{continue}
            var pairs=0
            for other in planSet where other.index != track.index {
                let match=DeckMatch(track,speed:1,shift:0,locked:false,to:other)
                guard match.synced,let b=BassSource(other,cents:Double(match.shift)*100) else{continue}
                let anchors=large ? [0.29*a.map.duration]:[track.analysis!.opening+20*a.beat,0.45*a.map.duration]
                for t in anchors {
                    let start=t+0.8,stop=min(start+32*a.beat,a.map.duration-16*a.beat-0.2)
                    if start>=stop {continue}
                    let began=clock
                    let plan=BassPlan.choose(a,b,start:start...stop,preferred:start,entry:other.analysis!.opening,
                                             limit:b.map.duration,hints:CueLibrary.shared.hints(other))
                    let ms=1000*(clock-began)
                    tries+=1;worst=max(worst,ms)
                    if let p=plan {
                        precondition(p.match.valid && p.start>=start && p.start<=stop && p.hit<b.map.duration)
                        count+=1;if p.match.period==4 {long+=1}
                        let incoming=p.hit-Double(p.match.period)*b.beat
                        let fields=[p.start,incoming,Double(p.match.period),p.match.confidence,p.match.shift,p.match.rhythm,p.match.contour,ms]
                        report.append(([track.title,other.title]+fields.map{String(format:"%.3f",$0)}).joined(separator:"\t"))
                        if tries<8 {print(track.title,other.title,round(t),round(p.start),round(incoming),p.match.description,ms)}
                    }else if tries<8 {print("No match at",round(t),track.title,"to",other.title)}
                }
                pairs+=1;if pairs>=3 {break}
            }
        }
        print("Matched",count,"of",tries,"four-beat",long,"slowest",worst,"ms")
        try (report.joined(separator:"\n")+"\n").write(toFile:"Previews/BasslinePairs.tsv",atomically:true,encoding:.utf8)
        if count==0 {throw BuildFailure("No usable bassline match")}
    }
}

extension Booth {
    func auditFlow(_ shot:(NSView,String)->Void)throws {
        let d=decks[0],record=BoothCapture(self)
        guard ready(),decks.allSatisfy({$0.stems.ready}) else{throw BuildFailure("Missing stereo stems on test pair")}
        cross=0;levels()
        var log=["Action\tTime\tLatency ms\tPosition"]
        func mark(_ name:String,_ started:Double) {
            let elapsed=1000*(clock-started)
            log.append("\(name)\t\(Double(record.pcm.frameLength)/rate)\t\(elapsed)\t\(d.position)")
            print(name,String(format:"%.3f ms",elapsed));fflush(stdout)
        }
        let example=137.0
        for index in -1..<4 {
            d.seek(example,play:false)
            if index<0 {d.stems.set(StemRack.all)}
            else {d.stems.isolate(index)}
            let start=clock
            d.seek(example,play:true)
            mark(index<0 ? "Original":"Solo\(index)",start)
            pumpFor(1.75){true}
        }
        d.stems.set(StemRack.all)
        d.seek(125,play:true)
        pumpFor(0.32){true}
        var maximum=0.0
        for style in [3,18,16,10,28,22,3,24,23] {
            let b=decks[1]
            if !b.running {b.seek(b.cue,play:false)}
            choose(style)
            let started=clock
            launch()
            let elapsed=clock-started
            maximum=max(maximum,elapsed)
            mark("Click \(style) "+moveNames[style],started)
            var last=clock,worst=0.0
            while clock-started<0.43 {
                RunLoop.main.run(until:Date().addingTimeInterval(0.006));tick()
                worst=max(worst,clock-last);last=clock
            }
            print("Control gap",round(worst*10000)/10,"ms, armed",auto?.kind ?? -1,"rendering",rendering,message)
            guard d.running else {throw BuildFailure("Lead stopped during mix "+moveNames[style])}
            let t=clock
            cancel();mark("Cancel \(style)",t)
            if decks[1].running {decks[1].seek(decks[1].cue,play:false)}
            if !d.running {d.seek(126,play:true)}
            cross=0;levels()
            pumpFor(0.15){true}
        }
        try record.stop("Flow")
        try (log.joined(separator:"\n")+"\n").write(toFile:"Previews/Flow.tsv",atomically:true,encoding:.utf8)
        print("Missed audio frames",record.missed,"maximum mix click ms",maximum*1000)
        guard record.missed==0 && maximum<0.05 else{throw BuildFailure("Check mix latency")}
        d.seek(131,play:false)
        d.stems.isolate(0);shot(self,"StemButtons")
    }
}

extension Booth {
    func auditLayers(_ shot:(NSView,String)->Void)throws {
        let a=decks[0],b=decks[1]
        guard a.stems.ready,b.stems.ready else{throw BuildFailure("Prepare the first two songs' stems first")}
        let record=BoothCapture(self)
        guard ready() else{throw BuildFailure("No Core Audio device")}
        cross=0;levels()
        a.seek(123.5,play:false);b.seek(b.cue,play:false)
        func check(_ ok:Bool,_ reason:String)throws {
            if !ok {throw BuildFailure(reason+" • "+message)}
        }
        func press(_ x:Double,_ y:Double)throws {
            guard let action=hits.last(where:{$0.0.contains(NSPoint(x:x,y:y))})?.1 else{
                throw BuildFailure("Missing control \(x) / \(y)")
            }
            action()
        }
        func command(_ name:String,_ i:Int=0,_ value:Double=0) {
            pad.handle(PadCommand(action:name,deck:i,value:value))
        }
        let available=availableTracks.filter{$0.file != nil}
        updateRequestLibrary()
        try check(requests.library.count==available.count,"Requests bypassed music preferences")
        try check(picks.allSatisfy{!hiddenTracks.contains($0.track.key)},"Suggestion includes hidden track")
        try check(eligibleTracks.allSatisfy{!hiddenTracks.contains($0.key)},"Set pool includes hidden track")
        search.stringValue=library.first(where:{hiddenTracks.contains($0.key)})?.title ?? "Party"
        try check(visibleTracks.allSatisfy{!hiddenTracks.contains($0.key)},"Search leaked hidden song")
        search.stringValue=""
        try check(libraryMenu(at:NSPoint(x:160,y:libraryTop+61))?.items.count ?? 0 >= 3,"Missing track menu")
        print("Music preferences • visible",available.count,"of",library.filter{$0.file != nil}.count,"party",crate.count,"hidden",hiddenTracks.count)
        for index in 0...3 {
            command("stemSolo",0,Double(index))
            try check(a.stems.solo==index && a.stems.values[index]==1 && a.stems.values.reduce(0,+)==1,"Solo")
            try check(pad.snapshot(self).decks[0].stemSolo==index,"Solo feedback")
            command("stemReset")
        }
        command("instrumental");try check(a.stems.values==[0,1,1,1],"Instrumental")
        command("stemReset")
        choose(3)
        shot(self,"BoothCurrent")
        try press(1184,561)
        pumpFor(4){searchingLater}
        guard let queue=later else{throw BuildFailure("No queue • "+message)}
        try check(queue.ending.at>a.duration*0.55 && queue.ending.at<a.duration-1,"Queued at an implausible time")
        try check(a.running && !b.running && pad.snapshot(self).queuedMix != nil,"Premature incoming song")
        print("Prepared",moveNames[queue.kind],queue.start,queue.ending.at,"of",a.duration,queue.ending.reason);fflush(stdout)
        shot(self,"MixLater")
        command("queueMix")
        try check(!hasLater && a.running && !b.running,"Cancel jumped the transport")
        command("queueMix");pumpFor(4){searchingLater}
        try check(later != nil,"iPad did not requeue")
        try press(1322,559)
        pumpFor(4){rendering}
        try check(!hasLater && auto != nil,"Mix Now did not supersede Mix Later")
        cancel()
        let autoStart=a.position
        try check(a.running && !b.running,"Mix Now cancel")
        choose(18);toggleLater();pumpFor(4){searchingLater}
        guard let late=later else{throw BuildFailure("Failed to plan printed handoff • "+message)}
        a.seek(late.start-2*late.source.speed,play:true)
        pumpFor(2.1){auto==nil}
        try check(auto?.kind==18 && !hasLater && autoStart<late.start,"Late handoff was not armed")
        pumpFor(12){isBusy}
        try check(active==1 && b.running && !a.running && !isBusy,"Late handoff did not finish")
        print("Mix Now priority, cancellation, timed execution and iPad round trip passed");fflush(stdout)
        b.seek(b.cue,play:false);cross=0;active=0;levels()
        a.seek(123.5,play:true)
        pumpFor(0.32){true}
        try check(canMashup && pad.snapshot(self).mashup=="Ready","Mashup not available")
        shot(self,"MashupReady")
        try press(1051,557)
        pumpFor(4){rendering}
        guard let mix=mashup else{throw BuildFailure("No layers • "+message)}
        try check(pad.snapshot(self).layering==true && mix.plan.sections.count>=4,"No arrangement")
        print("Mashup",mix.plan.beats,"beats from",mix.plan.start,"to",mix.plan.entry,"sections",mix.plan.sections.map{$0.label}.joined(separator:", "));fflush(stdout)
        var layered=0,maxStack=0.0
        var phases=[Double]()
        var captured=false
        let stop=mix.anchor+mix.pulse*25
        while clock<stop && mashup != nil {
            pumpFor(0.035){true}
            let beat=(clock-mix.anchor)/mix.pulse
            if beat<8 {continue}
            try check(a.running && b.running,"Lost one of the decks")
            let s=pad.snapshot(self)
            try check(s.decks[0].stems==a.stems.values && s.decks[1].stems==b.stems.values,"iPad lost the stem gains")
            let now=mach_absolute_time()
            if let x=a.beatAtHost(now),let y=b.beatAtHost(now){phases.append(abs(beatCorrection(y,x))*1000*mix.pulse)}
            maxStack=max(maxStack,min(a.stems.values[0],b.stems.values[0]))
            if a.stems.values.reduce(0,+)>0.35 && b.stems.values.reduce(0,+)>0.35 && min(a.programGain,b.programGain)>0.08 {
                layered+=1
                if !captured && beat>10 {captured=true;shot(self,"MashupLive")}
            }
        }
        try check(layered>50 && captured && maxStack<0.05,"Missing or overlapping lead singers")
        command("mashupEnd",1)
        pumpFor(11){isBusy}
        try check(!isBusy && b.running && !a.running && cross==1 && decks.allSatisfy{!$0.stems.changed},"Mashup exit")
        let median=phases.isEmpty ? 999:phases.sorted()[phases.count/2]
        print("Two-deck observations",layered,"max double vocal gain",maxStack,"median phase ms",median,"audio gaps",record.missed)
        try record.stop("LayerPerformance")
        try check(record.missed==0 && median<32,"Deck alignment or audio continuity")
        a.seek(a.cue,play:false);b.seek(103,play:true);pumpFor(0.2){true}
        command("mashup",1);pumpFor(4){rendering}
        try check(mashup != nil,"Reverse mashup did not arm")
        command("takeover")
        try check(!isBusy && !a.running && b.running && a.stems.values==StemRack.all,"Cancelled mashup contaminated next deck")
        b.seek(0,play:false)
        print("Mashup lead, release, reverse pre-roll takeover and held stem masks passed")
    }
}

extension Booth {
    func auditPitch(_ shot:(NSView,String)->Void)throws {
        let recorder=BoothCapture(self)
        guard ready() else{throw BuildFailure("Audio unavailable")}
        let a=decks[0],b=decks[1]
        func verify(_ ok:Bool,_ reason:String)throws {
            guard ok else{throw BuildFailure(reason+" • "+message)}
        }
        func command(_ action:String,_ value:Double=0,_ i:Int=0) {
            pad.handle(PadCommand(action:action,deck:i,value:value))
        }
        func press(_ x:Double,_ y:Double)throws {
            let p=NSPoint(x:x,y:y)
            guard let action=hits.last(where:{$0.0.contains(p)})?.1 else{
                throw BuildFailure("No control at \(p)")
            }
            down=p;action()
        }
        a.seek(137,play:false);b.seek(b.cue,play:false)
        cross=0;levels()
        shot(self,"PitchStart");try press(170,249)
        try verify(pitchOpen[0],"Pitch Play control")
        try verify(pad.snapshot(self).decks[0].pitchPart=="riff","Missing backing selector")
        command("pitchPart",1)
        try verify(pad.snapshot(self).decks[1].pitchPart=="bass","Bass selection did not reach the Mac")
        command("pitchPart",0)
        try verify(pad.snapshot(self).decks[0].pitchPart=="riff","Riff selection did not reach the Mac")
        command("pitchBeats",1)
        command("pitchCapture")
        let bank=pitchPads[0]
        pumpFor(7){bank.preparing}
        let snapshot=pad.snapshot(self).decks[0]
        try verify(bank.ready && snapshot.pitchReady==true && snapshot.mode==5,"Mac and iPad disagree")
        try verify(bank.labels.count==8 && Set(bank.shifts).count==8,"Notes missing")
        try verify(snapshot.pitchReference==bank.shifts.firstIndex(of:0) &&
                   PitchPage.allCases.contains(where:{$0.steps==bank.shifts}),"Missing reference pad or chromatic page")
        print("Pads",bank.labels,"steps",bank.shifts,"target",bank.targetKey,"motif",bank.suggested,"source",bank.sourceName)
        shot(self,"PitchBank")
        for i in 0..<8 {
            if i%2==0 {try press(111+Double(i%4)*49.5,356+Double(i/4)*42)}
            else{command("pad",Double(i))}
            pumpFor(0.12){bank.lit != i}
            try verify(bank.lit==i,"Wrong pad \(i)")
            if i==4 {shot(self,"PitchLive")}
            pumpFor(0.40){true}
        }
        command("pitchStop")
        command("cross",1)
        pumpFor(0.45){true}
        let before=Int(recorder.pcm.frameLength)
        command("pad",3)
        pumpFor(0.80){true}
        let after=Int(recorder.pcm.frameLength)
        try verify(after-before>Int(rate/2),"No output frames")
        var leak:Float=0
        for c in 0...1 {for j in before..<after {leak=max(leak,abs(recorder.pcm.floatChannelData![c][j]))}}
        print("Closed fader peak",leak,"cross",cross,"pad",a.stems.trim.value,"stem",a.programGain,"frame",before,after,"running",a.running,b.running)
        try testWave(recorder.pcm,"FaderTest")
        for first in stride(from:before,to:after,by:4410){
            var p:Float=0
            for j in first..<min(first+4410,after) {p=max(p,abs(recorder.pcm.floatChannelData![0][j]))}
            print("Peak at",first-before,p)
        }
        try verify(leak<0.0001,"Pitch Play leaked across the crossfader")
        command("cross",0)
        command("volume",0)
        try verify(a.stems.trim.value==0,"Pitch bypassed channel level")
        command("volume",0.85)
        command("pitchDemo")
        pumpFor(2.15){true}
        command("pitchStop")
        command("mode",0)
        try verify(!pitchOpen[0],"Leaving Pitch Play")
        setAssist()
        command("mode",5)
        shot(self,"PitchManual");try press(245,451)
        try verify(!bank.ready,"Clear did not clear")
        try recorder.stop("PitchPlay")
        try verify(stereoPeak(recorder.pcm)>0.003,"No recorded pad output")
        try verify(stereoPeak(recorder.pcm)<=0.92,"No master headroom")
        print("Pitch pads, iPad commands, channel gating, demo and manual clear passed")
    }
}

extension Booth {
    func auditBrowser(_ shot:(NSView,String)->Void)throws {
        func require(_ ok:Bool,_ reason:String)throws {if !ok {throw BuildFailure("Browser • "+reason)}}
        let arrivals=ArrivalQueue(store:nil)
        let batch=Array(library.filter{$0.file != nil}.prefix(3))
        try require(batch.count==3,"Test recordings missing")
        arrivals.queue(batch.prefix(2),at:1)
        let submitted=arrivals.pending
        arrivals.queue(batch.suffix(2),at:3)
        try require(arrivals.pending.count==3 && arrivals.next==13,"Import batches not coalesced")
        arrivals.finish(submitted)
        try require(arrivals.pending==Set([batch[2].key]),"New download lost during preparation")
        arrivals.setEnabled(false);arrivals.queue(batch[...],at:14)
        try require(arrivals.pending.isEmpty,"Disabled preference ignored")
        try require(SetPick.releases.count>100,"Set picks missing")
        try require(Set(SetPick.releases.map{$0.id}).count==SetPick.releases.count,"Duplicate release")
        try require(SetPick.match("We Found Love ft. Calvin Harris","Rihanna") != nil,"Featured artist")
        try require(SetPick.match("We Found Love (Acoustic Cover)","Rihanna")==nil,"Alternate version")
        try require(SetPick.match("Work","Incorrect artist")==nil,"Wrong artist")
        try require(SetPick.match("01 Wake Me Up","Avicii") != nil,"Track number")
        let file=URL(fileURLWithPath:"/music/03 - One Kiss.flac")
        try require(SetPick.checkedMatch(file,FileCredits(title:"One Kiss",artist:"Calvin Harris & Dua Lipa"))?.title=="One Kiss","Tagged file")
        try require(SetPick.checkedMatch(file,FileCredits(title:"One Kiss",artist:"Not Calvin Harris"))==nil,"Incorrect performer")
        try require(SetPick.checkedMatch(file,FileCredits(title:"One Kiss (Bootleg)",artist:"Calvin Harris"))==nil,"Unrequested edit")
        try require(SetPick.checkedMatch(file.deletingLastPathComponent().appendingPathComponent("One Kiss (Karaoke).mp3"),FileCredits(title:"One Kiss",artist:"Calvin Harris"))==nil,"Disguised karaoke")
        if CommandLine.arguments.contains("--scan") {
            let home=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(CompletedMusic.directory)
            let scanned=CompletedMusic().matches(in:home,missing:Set(SetPick.releases.map(\.id)),excluding:[])
            print("Completed folder",scanned.count,scanned.compactMap{$0.pick?.title}.prefix(15))
            records.accept(scanned,in:self)
        }
        try require(recordMenu().items.contains{$0.representedObject as? String==RecordFilter.hindi},"Hindi menu")
        try require(recordMenu().items.contains{$0.representedObject as? String==RecordFilter.iconic},"International menu")
        let original=decks.map{$0.track.key},prefs=hiddenTracks
        print("Set picks",SetPick.releases.count,"matched",SetPick.releases.count-records.outstanding.count,"need files",records.outstanding.count)
        for option in RecordFilter.options(availableTracks)+[.missing] {
            changeRecords(option)
            let rows=records.browse(self)
            print(option.title,rows.tracks.filter{$0.file != nil}.count,"local",rows.references.count,"references")
            if let genre=option.genre {
                try require(rows.tracks.allSatisfy{$0.crates.contains(genre)} && rows.references.allSatisfy{$0.genres.contains(genre)},"Wrong genre "+genre)
                try require(picks.allSatisfy{$0.track.crates.contains(genre)},"Wrong suggestion genre")
            }
            try require(rows.tracks.allSatisfy{!prefs.contains($0.key)},"Hidden song")
            if option.key==RecordFilter.iconic {
                try require(!rows.tracks.isEmpty && rows.tracks.count<availableTracks.count,"International selection")
                print("International tracks",rows.tracks.map{$0.title}.joined(separator:", "))
                shot(self,"IconicInternational")
            }
            if option.key==RecordFilter.hindi {
                try require(rows.count>50,"Hindi tracks missing")
                shot(self,"HindiMusic")
                search.stringValue="Rihanna"
                try require(recordCount==0,"Search escaped genre")
                search.stringValue="Karan Aujla"
                try require(recordCount>=3,"Punjabi search")
                search.stringValue=""
            }
            if option == .missing {
                try require(rows.tracks.isEmpty && !rows.references.contains(where:{$0.title=="We Found Love"}),"Needs audio leak")
                scroll=recordCount-page;shot(self,"NeedsAudio")
                try require(scroll==max(0,recordCount-page),"Short crate scroll bounds")
            }
            if option.key=="Hip-Hop" {shot(self,"RapMusic")}
            if option == .party {shot(self,"PartyMusic")}
        }
        changeRecords(RecordFilter(key:"set:Calvin"))
        try require(visibleTracks.contains{$0.title.contains("We Found Love")},"Set filter")
        shot(self,"SetPicks")
        changeRecords(.all)
        FilmLibrary.shared.refresh(wait:true)
        onlyVideo=true
        let videos=records.browse(self)
        let matched=availableTracks.filter{FilmLibrary.shared.contains($0)}
        try require(videos.references.isEmpty && Set(videos.tracks.map(\.index))==Set(matched.map(\.index)),
                    "Video filter missed a matching cut or exposed an unprepared one")
        if !matched.isEmpty {
            print("Video filter",matched.count,"verified recordings")
            shot(self,"VideoLibrary")
        }
        changeRecords(.all)
        try require(!onlyVideo,"All tracks did not clear video filter")
        let first=availableTracks.first{$0.file != nil}!
        played.insert(first.key)
        try require(visibleTracks.contains{$0.index==first.index},"Played songs should stay visible")
        hidePlayed=true
        try require(!visibleTracks.contains{$0.index==first.index},"Fresh failed")
        played.remove(first.key);hidePlayed=false
        let free=library.filter{$0.genre.localizedCaseInsensitiveContains("Elektronomia")}
        try require(free.allSatisfy{prefs.contains($0.key)},"Unexpected electronic tracks in library")
        try require(decks.map{$0.track.key}==original && prefs==hiddenTracks,"Browser modified a deck")
        if CommandLine.arguments.contains("--inventory"){records.updateList(library,synchronous:true)}
        print("Record pool filters, Apple links, history and deck state passed")
    }
}

extension Booth {
    func auditAttachments(_ shot:(NSView,String)->Void)throws {
        let a=decks[0],b=decks[1]
        guard a.track.splittable,b.track.splittable,a.stems.ready,b.stems.ready else{
            throw BuildFailure("Prepare stems on both test tracks.")
        }
        let record=BoothCapture(self)
        guard ready() else{throw BuildFailure("Engine unavailable")}
        // Start as two dry decks as if the offline worker had not finished.
        for d in [a,b] {d.stems.load(nil);d.track.bassMap=nil;d.track.stem=nil}
        cross=0;levels();active=0
        b.seek(b.cue+2*b.beat,play:true);pumpFor(0.06){true};b.toggle()
        a.seek(a.cue+17*a.beat,play:true)
        pumpFor(0.29){true}
        guard !canMashup else{throw BuildFailure("Advertised unprepared mashup")}
        shot(self,"BeforeSplit")
        let start=a.position,paused=b.position,host=clock
        // Exercise the same scan as a changed file on disk. Keep the saved
        // library intact, dropping the readiness annotations only in memory.
        for d in [a,b] {library[d.track.index].bassMap=nil;library[d.track.index].stem=nil}
        pollSplits(force:true)
        pumpFor(8){splits.checking}
        let elapsed=clock-host,travel=a.position-start
        guard a.stems.ready,b.stems.ready,canMashup,a.stems.scheduled,b.stems.scheduled,
              a.running,!b.running,abs(paused-b.position)<0.001,abs(travel-elapsed)<0.08 else{
            throw BuildFailure("Stem attach changed the audio clock or failed to publish the parts")
        }
        print("Hot attach",Int(elapsed*1000),"ms, travel",travel,"paused position unchanged",b.position)
        touchStem(0,.solo(1));pumpFor(0.29){true}
        guard a.stems.values==[0,1,0,0],a.running else{throw BuildFailure("Drum solo failed after attaching")}
        shot(self,"AfterSplit")
        touchStem(0,.reset)
        b.toggle();pumpFor(0.16){true}
        touchStem(1,.solo(0));cross=1;levels()
        pumpFor(0.34){true}
        guard b.stems.values==[1,0,0,0],b.running,b.position>paused+0.2 else{throw BuildFailure("Paused deck did not resume with attached voices")}
        touchStem(1,.reset);try record.stop("Attach")
        a.toggle();b.toggle()
    }
    func auditStemMoves(_ shot:(NSView,String)->Void)throws {
        guard ready(),decks.allSatisfy({$0.stems.ready}) else{throw BuildFailure("Missing stereo splits")}
        let args=CommandLine.arguments
        let styles=args.contains("--duet-only") ? [33]:[32,33,34,35]
        for (j,kind) in styles.enumerated() {
            let side=j%2,dest=1-side,a=decks[side],b=decks[dest]
            let record=BoothCapture(self)
            active=side;cross=Double(side);levels()
            for d in [a,b] {d.stems.set(StemRack.all);d.keyLock=true;d.speed.rate=1;d.speed.shift=0;d.manualCue=false}
            a.seek(a.cue+20*a.beat,play:true);b.seek(b.cue,play:false)
            pumpFor(0.16){true}
            let match=DeckMatch(a,b)
            let aTrim=a.volume,bTrim=b.volume
            let initial=b.position
            choose(kind)
            func build()->Edit? {
                var target=SongSide(b)
                target.speed=match.rate;target.shift=match.shift;target.locked=match.locked
                if kind==33,let cue=PairRoutine.find(a.track,b.track) {
                    pairRoutine=cue
                    return attachedRoutine(cue)
                }
                let count=Double(editBars(kind)*4)
                let start=a.grid+ceil((a.position+0.7-a.grid)/(4*a.beat))*4*a.beat
                let pivot=CueLibrary.shared.hints(b.track).drop ?? b.cue
                return Edit(prepared:SongSide(a),next:target,style:kind,exit:start+count*a.beat,hit:pivot+count*b.beat/2)
            }
            guard let first=build(),armExchange(first,to:dest) else{throw BuildFailure("Cannot arm "+moveNames[kind]+" • "+message)}
            cancel()
            guard !b.running,abs(b.position-initial)<0.01,!a.stems.changed,!b.stems.changed else{throw BuildFailure("Pre-roll cancellation left a stem muted")}
            choose(kind)
            let then=clock
            guard let e=build(),armExchange(e,to:dest),let handoff=auto else{throw BuildFailure("Unable to rearm "+moveNames[kind])}
            let cost=(clock-then)*1000
            var obs=0,leadClash=0.0,phase=[Double](),seen=false,states=Set<String>()
            pumpFor(e.overlap+13){
                if self.clock>handoff.at && self.exchange != nil {
                    let t=(self.clock-handoff.at)/handoff.len
                    obs+=1
                    let l=a.stems.values,r=b.stems.values
                    let leak=min(l[0]*Double(a.programGain),r[0]*Double(b.programGain))
                    leadClash=max(leadClash,leak)
                    states.insert((l+r).map{String(Int($0*9))}.joined())
                    if t>0.10,t<0.85 {
                        let host=mach_absolute_time()
                        if let x=a.beatAtHost(host),let y=b.beatAtHost(host) {
                            phase.append(abs((x-y).remainder(dividingBy:1))*a.beat*1000)
                        }
                    }
                    if !seen && t>0.35 {shot(self,"StemMove"+String(kind));seen=true}
                }
                return self.auto != nil
            }
            try record.stop("Live"+String(kind))
            let median=phase.isEmpty ? 1e3:phase.sorted()[phase.count/2]
            print(e.label,"observations",obs,"distinct masks",states.count,"arm ms",cost,"double lead",leadClash,"median phase ms",median)
            guard obs>30,states.count>6,leadClash<0.03,median<28,!a.running,b.running,abs(cross-Double(dest))<0.00001,
                  !a.stems.changed,!b.stems.changed,abs(a.volume-aTrim)<0.001,abs(b.volume-bTrim)<0.001 else{
                throw BuildFailure("Live stem handoff failed • "+e.label)
            }
            b.toggle();a.seek(a.cue,play:false);b.seek(b.cue,play:false)
        }
    }
}


extension Booth {
    func checkAllStems()throws {
        let tracks=library.filter{$0.file != nil}
        let allowPending=CommandLine.arguments.contains("--ready-only")
        var tested=0,pending=0,failed=0,worst=0.0
        var rows=["Track\tArtist\tStatus\tMaximum error"]
        for t in tracks {
            let name=[t.title,t.genre].map{$0.replacingOccurrences(of:"\t",with:" ").replacingOccurrences(of:"\n",with:" ")}.joined(separator:"\t")
            if !t.splittable {
                pending+=1;rows.append(name+"\tPending\t");continue
            }
            do {
                let error=try autoreleasepool { ()throws->Double in
                    let audio=try t.decode()
                    guard let parts=SongParts.prepare(t,audio) else{throw BuildFailure("Stale or missing stem audio")}
                    return try StemRack.verifySplit(audio,parts)
                }
                worst=max(worst,error);tested+=1
                rows.append(name+"\tPassed\t"+String(error))
                if tested%25==0 {print("Checked",tested,"of",tracks.count)}
            }catch{
                failed+=1;rows.append(name+"\tFailed\t")
                print("Stem issue",t.title,error.localizedDescription)
            }
        }
        try (rows.joined(separator:"\n")+"\n").write(toFile:"Previews/StemChecks.tsv",atomically:true,encoding:.utf8)
        print("Stereo stem switches",tested,"of",tracks.count,"pending",pending,"failed",failed,"max sample error",worst)
        guard tested>0,failed==0,(pending==0 || allowPending) else{throw BuildFailure("Library still needs stem preparation")}
    }
}

extension Booth {
    func checkSetOrders()throws {
        let actual=played
        defer{played=actual}
        guard let recent=eligibleTracks(for:[]).first else{throw BuildFailure("No tracks for ordering")}
        played.insert(recent.key)
        skipPlayed=true
        guard !eligibleTracks(for:[]).contains(where:{$0.song.record==recent.song.record})
        else{throw BuildFailure("Previously played song returned through another release")}
        skipPlayed=false
        guard eligibleTracks(for:[]).contains(where:{$0.song.record==recent.song.record})
        else{throw BuildFailure("Explicit encore unavailable")}
        played=[];skipPlayed=true
        var summary=["Style\tMinutes\tGenres\tSeed\tTracks\tDistinct\tChanges\tLongest groove\tFirst BPM\tLast BPM\tDiscoveries\tArtist repeats\tPrepared pairs\tFamilies\tLargest family\tLongest genre run"]
        let examples:[Set<String>]=[[],["Hindi + Punjabi"],["Dance","Hip-Hop","House"]]
        let candidates=eligibleTracks(for:[])
        for genres in examples {
            let pool=eligibleTracks(for:genres).filter{$0.analysis != nil}
            if pool.count<12 || !genres.isSubset(of:Set(pool.flatMap{$0.crates})) {continue}
            for arc in SetArc.allCases {
                for length in [30,60,90] {
                    for seed in [7,109,293] {
                        let order=SetOrder(pool,lengths:lengths,genres:genres,pace:SetPace(0),seconds:Double(length*60),seed:UInt64(seed),stars:starred,arc:arc)
                        let list=try order.plan(cancelled:{false})
                        guard list.count>=2,Set(list.map{$0.song.record}).count==list.count,
                              genres.isSubset(of:Set(list.flatMap{$0.crates})),
                              list.allSatisfy({!hiddenTracks.contains($0.key)}) else{throw BuildFailure("Order history, genre or duplicate error")}
                        var tempo=1.0,locked=false,shift=0,repeats=0,longest=1,changes=0,run=1,pairs=0
                        var tempos=[list[0].bpm]
                        for (a,b) in zip(list,list.dropFirst()){
                            let match=DeckMatch(a,speed:tempo,shift:shift,locked:locked,to:b)
                            if a.song.artist==b.song.artist && !a.song.artist.isEmpty {repeats+=1}
                            if match.synced {run+=1}else{changes+=1;run=1}
                            if match.synced,match.compatible,let from=PairRoutine.lookup(a),let to=PairRoutine.lookup(b),
                               PairRoutine.catalog[from+">"+to] != nil {pairs+=1}
                            tempo=match.rate;locked=match.locked;shift=match.shift
                            tempos.append(tempo*b.bpm);longest=max(longest,run)
                        }
                        func mean(_ a:ArraySlice<Double>)->String {String(format:"%.1f",a.reduce(0,+)/Double(a.count))}
                        let q=max(1,tempos.count/4)
                        let unique=Set(list.map{$0.song.record}).count
                        let discoveries=list.filter{$0.discovery}.count
                        let tags=genres.sorted().joined(separator:" / ")
                        var fields:[String]=[arc.rawValue,String(length),tags,String(seed)]
                        fields += [String(list.count),String(unique),String(changes),String(longest)]
                        fields += [mean(tempos.prefix(q)),mean(tempos.suffix(q))]
                        fields += [String(discoveries),String(repeats),String(pairs)]
                        var counts=[String:Int](),runGenre=0,most=0,previous=""
                        for t in list {
                            let g=t.crates.first(where:{$0 != "Dance" && $0 != "Electronic" && $0 != "Other"}) ?? t.crates.first ?? "Other"
                            counts[g,default:0]+=1;runGenre=previous==g ? runGenre+1:1
                            most=max(most,runGenre);previous=g
                        }
                        fields += [String(counts.count),String(counts.values.max() ?? 0),String(most)]
                        summary.append(fields.joined(separator:"\t"))
                    }
                }
            }
        }
        guard summary.count>1 else{throw BuildFailure("Too few eligible recordings")}
        try (summary.joined(separator:"\n")+"\n").write(toFile:"Previews/SetOrders.tsv",atomically:true,encoding:.utf8)
        print("Order checks",summary.count-1,"with",candidates.count,"unique tracks • fresh / encore, hidden tracks and genre coverage passed")
    }
}


extension Booth {
    private func filmPrinted(_ edit:Edit,_ clip:AVAudioPCMBuffer,_ tag:String)throws{
        engine.mainMixerNode.outputVolume=0
        let a=decks[0],b=decks[1]
        for i in decks.indices {
            let d=decks[i]
            spectra[i]=Spectrum(d.buffer);installCues(i)
            d.volume=0.85;d.keyLock=false;d.speed.rate=1;d.speed.shift=0
            for k in 0...3 {d.knob(k,0)}
        }
        a.cue=edit.start-6*a.beat;b.cue=edit.hit
        a.seek(a.cue,play:false);b.seek(b.cue,play:false)
        cross=0;levels();active=0
        guard ready() else{throw BuildFailure("Couldn't start audio in the muted graph")}
        let projection=try LiveStageProbe(self,tag,movie:true)
        let recording=try LongProgramCapture(self,tag)
        let start=clock
        recording.markStart()
        a.seek(a.cue,play:true)
        pumpFor(0.09){true}
        guard armPrinted(edit,clip,to:1),b.edit?.drumSource != nil else{throw BuildFailure("Lost the incoming kit • "+message)}
        let goal=6*a.beat+edit.seconds+6*b.beat
        while clock-start<goal {
            try autoreleasepool{
                RunLoop.main.run(until:Date().addingTimeInterval(0.005))
                tick()
                try projection.frame(clock-start,row:0,inMix:auto != nil)
            }
        }
        let elapsed=clock-start
        guard b.running,auto==nil,!a.running else{throw BuildFailure("Tempo transfer failed to release")}
        try recording.finish(goal)
        try projection.finish(elapsed,1)
        b.seek(b.cue,play:false)
        print("Captured",tag,"duration",elapsed,"incoming",edit.hit,"landing",6*a.beat+edit.overlap)
    }

    // Compare the same cue and the same four bars as a real set capture.
    // This opt-in reproduction needs both private recordings and drum parts.
    private func checkBridgeFloor()throws {
        let args=CommandLine.arguments
        guard let at=args.firstIndex(of:"--ramp-proof"),at+4<args.count,
              let left=availableTracks.first(where:{$0.title==args[at+1] && $0.bassMap?.stereoReady==true}),
              let exit=Double(args[at+2]),exit.isFinite,
              let right=availableTracks.first(where:{$0.title==args[at+3] && $0.bassMap?.stereoReady==true}),
              let hit=Double(args[at+4]),hit.isFinite else{throw BuildFailure("Supply two prepared song titles with their exit and entry times")}
        engine.mainMixerNode.outputVolume=0
        func side(_ track:Track)throws->SongSide {
            var song=SongSide(try track.decode(),track.bpm,track.analysis?.grid ?? 0,0,nil)
            song.stem=track.stem;song.bassMap=track.bassMap
            return song
        }
        var a=try side(left)
        let b=try side(right)
        if let i=args.firstIndex(of:"--out-bpm") {
            guard i+1<args.count,let bpm=Double(args[i+1]),(0.8...1.25).contains(bpm/left.bpm)
            else{throw BuildFailure("Invalid outgoing tempo")}
            a.speed=Double(Float(bpm/left.bpm));a.locked=true
        }
        guard let edit=Edit(prepared:a,next:b,style:25,exit:exit,hit:hit,bars:4),
              let bridge=DrumBridge(edit) else{throw BuildFailure("No drum transfer for these cues")}
        let clip=try edit.render()
        let landing=Int(clip.frameLength)-Int((b.beat*4*rate).rounded())
        guard DrumSource.read(clip)==bridge.source,let p=clip.floatChannelData else{throw BuildFailure("Wrong source kit")}
        var quiet=0,longest=0,lowest=0.0
        let hop=Int(rate/100)
        for start in stride(from:Int(4*edit.unit*rate),through:landing-hop,by:hop) {
            var power=0.0
            for c in 0...1 {for n in start..<(start+hop) {
                let x=Double(p[c][n]);power+=x*x
            }}
            let db=10*log10(max(1e-14,power/Double(2*hop)))
            lowest=min(lowest,db)
            quiet=db < -54 ? quiet+10:0
            longest=max(longest,quiet)
        }
        let path=URL(fileURLWithPath:"Previews/Tempo",isDirectory:true)
        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
        try testWave(clip,"Tempo/BridgeProof")
        print("Drum bridge",bridge.source,"quietest 10 ms",lowest,"dB, longest below -54 dB",longest,"ms")
        guard longest<320 else{throw BuildFailure("Extended silence within the drum transfer")}
    }

    func auditTempoBridge() throws {
        if CommandLine.arguments.contains("--ramp-proof"){try checkBridgeFloor();return}
        let metric=CommandLine.arguments.contains("--pivots")
        if metric {
            var groups=Set<String>(),curves=0
            for index in 1...20000 {
                let ratio=Double(index)/10000
                guard let shape=MetricPivot(ratio) else{continue}
                let span=16-shape.start
                guard abs(shape.distance(span)-Double(shape.incoming))<1e-8,
                      abs(shape.distance(0.00001)*1e5-1/ratio)<1e-5 else{throw BuildFailure("Pivot endpoint")}
                var last=0.0
                for n in 1...120 {
                    let next=shape.distance(Double(n)*span/120)
                    guard next>last else{throw BuildFailure("Pivot ran backwards")}
                    last=next
                }
                for n in 0...shape.groupsToPlay {
                    let position=shape.distance(Double(n*shape.old))
                    guard abs(position-Double(n*shape.new))<1e-7 else{throw BuildFailure("Shared accent")}
                }
                groups.insert(shape.name);curves+=1
            }
            guard groups.count==MetricPivot.groups.count,MetricPivot(1)==nil,MetricPivot(.nan)==nil,
                  MetricPivot(1.10)==nil,MetricPivot(0.5)==nil else{throw BuildFailure("Incompatible ratio matched")}
            print("Pivot loop",groups.sorted(),curves,"tempo profiles")
        }
        var count=0
        for k in 620...1580 {
            let r=Double(k)/1000
            guard let arc=TempoArc(r) else{continue}
            guard arc.phase(4)==0,abs(arc.phase(16)-arc.cycles)<1e-7,arc.cycles==arc.cycles.rounded(),
                  abs(arc.velocity(16)-r)<1e-9 else{throw BuildFailure("Tempo ramp endpoints")}
            var last=0.0
            for n in 1...1200 {
                let z=4+Double(n)/100,phase=arc.phase(z)
                let slope=(phase-last)*100
                guard slope>=min(r,1)-1e-6,slope<=max(r,1)+1e-6 else{throw BuildFailure("Tempo overshoot")}
                last=phase
            }
            count+=1
        }
        print("Continuous tempo profiles",count)
        let tracks=availableTracks.filter{$0.file != nil && $0.analysis != nil && $0.stem != nil && $0.bassMap?.stereoReady==true}
        let folder=URL(fileURLWithPath:"Previews/Tempo",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var tests=[(Track,Track)]()
        let pairs=metric ? [("Taki Taki","We Found Love"),("Millionaire","I Gotta Feeling"),
                              ("Potion","Tunak Tunak Tun"),("Chor Bazari","Tunak Tunak Tun"),
                              ("Brown Rang","On The Floor"),("One Dance","Party Rock Anthem"),
                              ("Mi Gente","Titanium"),("Players","GANGNAM STYLE"),("Yeah!","London Thumakda")]:
                           [("Brown Rang","Tumhi Ho Bandhu"),("Mi Gente","Temperature"),("One Dance","We Found Love"),
                              ("Morni Banke","Chammak Challo"),("Just Dance","Bom Diggy Diggy"),("Calm Down","Last Friday Night")]
        for (from,to) in pairs {
            if let a=tracks.first(where:{$0.title.hasPrefix(from)}),let b=tracks.first(where:{$0.title.hasPrefix(to)}) {
                tests.append((a,b));tests.append((b,a))
            }
        }
        if tests.isEmpty {
            for a in tracks.prefix(24) {
                if let b=tracks.first(where:{a.bpm>0 && TempoArc($0.bpm/a.bpm) != nil && (!metric || MetricPivot(a.bpm/$0.bpm) != nil)}) {tests.append((a,b))}
            }
        }
        var made=0,pickups=0,up=0,down=0,meters=Set<String>()
        for (i,pair) in tests.enumerated() {
            try autoreleasepool{
                let (left,right)=pair
                let l=left.analysis!,r=right.analysis!,a=decks[0],b=decks[1]
                a.grid=l.grid;a.load(left,try left.decode())
                b.grid=r.grid;b.load(right,try right.decode())
                a.seek(a.duration*0.34,play:false)
                b.seek(CueLibrary.shared.hints(right).drop ?? r.opening,play:false)
                let aa=SongSide(a),bb=SongSide(b)
                guard let edit=Edit(aa,bb,kind:metric ? 19:25),edit.bars==4 else{return}
                let before=clock
                guard let bridge=DrumBridge(edit) else{
                    print("No strong pickup",left.title,"→",right.title)
                    return
                }
                let clip=try edit.render()
                let elapsed=(clock-before)*1000
                let size=Int(clip.frameLength),landing=size-Int((bb.beat*4*rate).rounded())
                var error=0.0,step=0.0
                for c in 0...1 {
                    let y=clip.floatChannelData![c],src=bb.pcm.floatChannelData![c]
                    for j in 0..<size {
                        guard y[j].isFinite,abs(y[j])<1 else{throw BuildFailure("Overflow")}
                        if j>=landing {error=max(error,Double(abs(y[j]-src[edit.resumeFrame-size+j])))}
                    }
                    let at=edit.resumeFrame-size+landing
                    if at>0 {step=max(step,Double(abs(y[landing-1]-src[at-1])))}
                }
                guard error<0.00001,step<0.0002 else{throw BuildFailure("Discontinuous landing")}
                if let pivot=bridge.pivot {meters.insert(pivot.name)}
                try testWave(clip,(metric ? "Tempo/Pivot":"Tempo/Bridge")+String(i))
                // Run one chosen handoff on the real muted graph and capture
                // the projector and master against the same clock.
                let args=CommandLine.arguments
                if let k=args.firstIndex(of:"--show-pair"),k+1<args.count,Int(args[k+1])==i {
                    try filmPrinted(edit,clip,(metric ? "Tempo/Meter":"Tempo/Live")+String(i))
                }
                guard DrumSource.read(clip)==bridge.source else{throw BuildFailure("Drum source mismatch")}
                var playing=edit;playing.drumSource=DrumSource.read(clip)
                for k in 40..<160 {
                    let z=Double(k)*0.1,time=playing.incoming(at:z*edit.unit)
                    guard time>=0,time<bb.length else{throw BuildFailure("Kit display out of range")}
                }
                let pulses=bridge.pivot.map{Double($0.incoming)} ?? bridge.arc.cycles
                print(bridge.pivot?.name ?? "Ramp",i,left.title,"→",right.title,bridge.source,pulses,
                      "kit beats • peak",stereoPeak(clip),"render ms",Int(elapsed),"seam",step)
                made+=1;pickups+=bridge.continuous ? 1:0
                if bridge.arc.ratio>1 {up+=1}else{down+=1}
            }
        }
        print("Actual drum transfers",made,"of",tests.count,"unique pickups",pickups,"up",up,"down",down)
        if metric {print("Confirmed on local audio",meters.sorted())}
        guard made>0 else{throw BuildFailure("Need two dance tracks with prepared drum parts and a tempo change")}
    }
}

extension Booth {
    func checkController()throws {
        guard CommandLine.arguments.contains("--check"),stage==nil,ledWindow==nil else{
            throw BuildFailure("Use the isolated controller check")
        }
        engine.mainMixerNode.outputVolume=0
        let positions=decks.map(\.position),tracks=decks.map{$0.track.key},token=laterToken
        let outputs=NSMenu()
        addProjectionMenu(outputs)
        func invoke(_ label:String)throws {
            func find(_ menu:NSMenu)->NSMenuItem? {
                for option in menu.items {
                    if option.title==label,option.action != nil {return option}
                    if let submenu=option.submenu,let item=find(submenu) {return item}
                }
                return nil
            }
            guard let item=find(outputs),let action=item.action,
                  NSApp.sendAction(action,to:item.target,from:item) else{throw BuildFailure("Missing visual setting "+label)}
        }
        for finish in FilmFinish.allCases {
            try invoke(finish.title)
            guard filmFinish==finish else{throw BuildFailure("Wrong film focus")}
        }
        for look in WallProgram.allCases {
            try invoke(look.name)
            guard wallProgram==look else{throw BuildFailure("Wrong wall look")}
        }
        let desk=R(x:24,y:-128,width:1133,height:744)
        let projectors=[R(x:-1920,y:0,width:1920,height:1080),R(x:1440,y:0,width:2560,height:1440)]
        for n in 0...2 {
            let screens=Array(projectors.prefix(n))
            let pair=FilmAndWall(desk:desk,displays:screens)
            guard !pair.film.intersects(pair.wall),
                  n>0 ? pair.film==projectors[0]:desk.contains(pair.film),
                  n>1 ? pair.wall==projectors[1]:desk.contains(pair.wall)
            else{throw BuildFailure("Overlapping projector windows")}
        }
        try invoke(FilmFinish.dream.title)
        try invoke(WallProgram.score.name)
        let initial=pad.snapshot(self)
        guard let v=initial.visuals,v.valid,v.order.count>1,v.hasOutputs,!v.showing else{
            throw BuildFailure("Missing visual controls")
        }
        func input(_ action:String,_ value:Double,_ deck:Int=0){
            pad.handle(PadCommand(action:action,deck:deck,value:value))
        }
        for finish in FilmFinish.allCases {
            input("vjFocus",Double(finish.rawValue))
            guard filmFinish==finish,pad.snapshot(self).visuals?.focus==finish.rawValue else {
                throw BuildFailure("Tablet lost film focus")
            }
        }
        for look in WallProgram.allCases {
            input("vjWall",Double(look.rawValue))
            guard wallProgram==look,pad.snapshot(self).visuals?.selectedWall==look.rawValue else {
                throw BuildFailure("Tablet lost wall program")
            }
        }
        input("vjFocus",0);input("vjWall",0)
        for mode in ProjectionMode.allCases {
            input("vjProjection",Double(mode.rawValue))
            guard projectionMode==mode,stageScene==0,pad.snapshot(self).visuals?.projection==mode.rawValue else{
                throw BuildFailure("Wrong primary projection mode")
            }
        }
        let current=projectionMode
        for invalid in [-1.0,0.5,3,.infinity,.nan] {input("vjProjection",invalid)}
        input("vjProjection",0,1)
        guard projectionMode==current else{throw BuildFailure("Invalid projection command accepted")}
        input("vjProjection",Double(ProjectionMode.led.rawValue))
        input("vjStep",1)
        guard projectionMode == .directed,stageScene==v.order[1] else{
            throw BuildFailure("Scene selection did not leave lyric mode")
        }
        input("vjAuto",0)
        input("vjWords",0);input("vjMotion",0)
        input("vjRoman",romanScript ? 0:1)
        guard stage==nil,ledWindow==nil,stageScene==0,stageWords,
              decks.map(\.position)==positions,decks.map({$0.track.key})==tracks,
              decks.allSatisfy({!$0.running}),laterToken==token else{
            throw BuildFailure("An iPad visual edit took over the screens or changed playback")
        }
        let state=pad.snapshot(self)
        let packet=try JSONEncoder().encode(state)
        guard let decoded=PadState.read(packet),decoded.suggestions==state.suggestions,
              decoded.recommended==state.recommended,decoded.visuals?.projection==projectionMode.rawValue else{
            throw BuildFailure("iPad snapshot changed in transit")
        }
        print("Controller passed 3 primary modes, separate outputs, closed-window editing, unchanged decks and state round trip")
    }

    // A muted rehearsal can start before the background cue bank is ready.
    // Measure only the requested master, in memory, leaving user caches alone.
    private func rehearsalTrack(_ track:Track)throws->Track {
        guard track.analysis==nil,let file=track.file else{return track}
        let stamp=TrackAnalysis.stamp(file)
        let analysis=try TrackAnalysis(pcm:track.decode(),stamp:stamp,
            tempoHint:Double(track.originalTags?.bpm ?? "") ?? 0,keyHint:track.originalTags?.key ?? "")
        guard !stamp.isEmpty,stamp==TrackAnalysis.stamp(file) else{throw BuildFailure("Rehearsal file changed")}
        var measured=track.withBPM(analysis.bpm)
        measured.analysis=analysis
        library[track.index]=measured;lengths[track.index]=analysis.seconds
        return measured
    }

    // Find the actual qualified row, wherever the normal ranking put it.
    // Test preferences live only in this muted --check process.
    private func pairSuggestion(_ route:AlbumRoute)throws->(Pick,Int) {
        for track in availableTracks where track.file != nil && track.song.record==route.record {
            _=try rehearsalTrack(track)
        }
        records.choice = .all;played=[];recentMoves=[];direction=0
        shortlist.reset(clearHistory:true);pickWorker.invalidate()
        cross=0;levels();rank()
        guard picks.count<=Shortlist.size,Set(picks.map{$0.track.song.record}).count==picks.count,
              let index=picks.firstIndex(where:{$0.track.song.record==route.record && $0.cue?.album==route})
        else{throw BuildFailure("Missing qualified "+route.title+" in the normal first page")}
        pickScroll=max(0,index-pickRowsVisible+1)
        guard let row=visiblePicks().firstIndex(where:{$0.track.song.record==route.record}),
              visiblePicks()[row].style==route.style else{throw BuildFailure("Suggestion did not scroll into view")}
        return (visiblePicks()[row],row)
    }

    private func checkAlbumRoute(_ route:AlbumRoute)throws {
        let (candidate,_)=try pairSuggestion(route)
        let source=decks[0],target=decks[1]
        func absent()throws {
            guard !picks.contains(where:{$0.track.song.record==route.record}),
                  resolvePick(candidate.track.index,style:route.style,version:nil,row:nil,target:1)==nil
            else{throw BuildFailure("Ineligible recording leaked into suggestions")}
        }
        if shortlist.more {showPage(1);try absent();showPage(-1)}
        played.insert(candidate.track.key);rank();try absent()
        played.remove(candidate.track.key)
        hiddenTracks.insert(candidate.track.key);rank();try absent()
        hiddenTracks.remove(candidate.track.key)
        records.choice=RecordFilter(key:"__unmatched__");rank();try absent()

        let (pick,row)=try pairSuggestion(route)
        let padState=pad.snapshot(self)
        guard let item=padState.suggestions?.first(where:{$0.track==pick.track.index}),
              item.special,item.move==route.title,item.at==pick.cue?.at else{
            throw BuildFailure("iPad missed the custom transition")
        }
        let before=source.position,preview=try snapshotForTrial(pick).render()
        guard source.position==before,!source.running,!target.running else{throw BuildFailure("Cue moved a player")}
        loadPick(pick.track.index,style:pick.style,version:shortlist.version,row:row,target:1)
        pumpFor(15){!self.loading.isEmpty};rank()
        guard target.track.song.record==route.record,style==route.style,
              let e=makeEdit(forPreview:true),route == .holi ? e.holi:e.tunak,
              preview.label==e.label,abs(preview.at-e.start)<0.001,abs(preview.hit-e.hit)<0.001
        else{throw BuildFailure("Preview, load and Mix Now disagree for "+route.title)}
        guard pad.snapshot(self).recommended?.contains(route.style)==true else{
            throw BuildFailure("Missing iPad transition rating")
        }
        try absent()
        let loaded=try snapshotForTrial(nil).render()
        guard loaded.label==e.label,loaded.at==preview.at,loaded.hit==preview.hit,
              loaded.audio.frameLength==preview.audio.frameLength else{throw BuildFailure("Loaded preview changed the break")}
        for c in 0...1 {
            let n=Int(preview.audio.frameLength)*MemoryLayout<Float>.size
            guard memcmp(loaded.audio.floatChannelData![c],preview.audio.floatChannelData![c],n)==0
            else{throw BuildFailure("Preview PCM differed after loading")}
        }
        let a=SongSide(source),b=SongSide(target)
        let request=QueuedMix.Request(side:0,style:route.style,a:a,b:b,match:DeckMatch(source,target),
            manual:false,trackA:source.track,trackB:target.track,left:transcripts[source.track.index] ?? [],
            right:transcripts[target.track.index] ?? [],hints:CueLibrary.shared.hints(target.track),words:wordplay)
        guard let plan=request.prepare(),let later=plan.edit,plan.clip != nil,
              later.start>e.start,later.label==e.label,later.hit==e.hit,plan.ending.at==plan.exitTime,
              route.plan(target,source)==nil else{throw BuildFailure("Mix Later lost "+route.title)}
        let old=target.grid
        target.grid=old-2*target.beat
        guard let regridded=route.plan(source,target),abs(regridded.hit-e.hit)<0.001
        else{throw BuildFailure("New grid origin changed the landing")}
        target.grid=old+0.25*target.beat
        guard route.plan(source,target)==nil else{throw BuildFailure("Wrong phase accepted")}
        target.grid=old;target.manualCue=true
        guard route.plan(source,target)==nil else{throw BuildFailure("Manual cue ignored")}
        target.manualCue=false
        var late=a;late.position=later.start
        guard route.plan(late,b)==nil else{throw BuildFailure("Expired break reused")}
        print(route.title,"preview PCM, filters, page, Mix Now",e.start,"Later",later.start,"landing",e.hit)
    }

    /// A bounded batch shares the Metal pipeline. No network or speakers.
    /// The queue contains hashes and timings, never destination paths.
    func checkFilmClips()throws {
        struct Clip:Decodable {let fileKey:String,start:Double,frames:Int,wall:Bool?}
        let args=CommandLine.arguments
        let audition=args.contains("--make-preview")
        let directed=audition && args.contains("--directed")
        let root=LibraryFilm.root
        let clips=try JSONDecoder().decode([Clip].self,from:Data(contentsOf:root.appendingPathComponent("clips.json")))
        guard (1...(audition ? 1:16)).contains(clips.count),!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else{throw BuildFailure("Check the batch size and motion preference")}
        engine.mainMixerNode.outputVolume=0
        FilmLibrary.shared.refresh(wait:true)
        var tracks=[String:Track]()
        for t in availableTracks {if let path=t.file?.path {tracks[TrackAnalysis.hash(path)]=t}}
        let path=URL(fileURLWithPath:"Previews/Video Samples/Render",isDirectory:true)
        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
        let marker=dataRoot.appendingPathComponent("on-air")
        var failures=0
        for request in clips {
            let stamp=try? marker.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
            if let stamp,Date().timeIntervalSince(stamp)<6 {print("Stopped for live audio");break}
            do {
                try autoreleasepool {
                    let wall=request.wall==true
                    guard let row=tracks[request.fileKey],request.start>=0,(48...(audition ? 24*1800:720)).contains(request.frames),
                          wall || FilmLibrary.shared.contains(row) else{throw BuildFailure("Unavailable video")}
                    load(row,0);pumpFor(16){!self.loading.isEmpty}
                    guard decks[0].track.index==row.index,request.start+Double(request.frames)/24<=decks[0].duration+0.002
                    else{throw BuildFailure("Wrong recording for clip")}
                    stageScene=0;stageGroup = .musicVideo;stageTypography=0
                    stageMix=true;projectionMode=wall ? .led:directed ? .directed:.follow;cross=0;levels()
                    let lyrics = !args.contains("--no-ink")
                    stageWords=lyrics;allowStageSpeech=false;romanScript=true;refreshWords()
                    let tag="Video Samples/Render/"+request.fileKey+(audition ? "-reel":"")
                    let probe=try LiveStageProbe(self,tag,movie:true,lyrics:lyrics)
                    try probe.scene(request.start,frames:request.frames,custom:!wall && !directed,wall:wall)
                    guard lyrics || probe.letteredFrames==0 else{throw BuildFailure("Lyrics appeared on a clean export")}
                    print("Clip",request.fileKey,"captions",probe.letteredFrames)
                    fflush(stdout)
                }
            }catch{
                failures+=1;print("Clip failed",request.fileKey,error.localizedDescription)
            }
        }
        guard failures==0 else{throw BuildFailure("Clip batch needs review")}
    }

    /// Rehearse the receiving deck through the same tempo graph as the
    /// live pitch-locked player. Give the DSP its own real input on both
    /// sides of the splice. The first rendered frame maps to clip frame 0.
    private func recordedSpeed(_ printed:AVAudioPCMBuffer,edit e:Edit)throws->AVAudioPCMBuffer {
        let side=e.b
        // Leave room to hear the full answer after a two-bar pad quote.
        // This extends only the recording. The deck resumes at the same frame.
        let tail=e.kind==PitchArrange.style ? max(0,min(Int(side.pcm.frameLength)-e.resumeFrame,Int(8*side.beat*rate))):0
        var clip=printed
        if tail>0 {
            let count=Int(printed.frameLength)
            guard let full=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count+tail))
            else{throw BuildFailure("Cannot extend the pitch rehearsal")}
            full.frameLength=full.frameCapacity
            for c in 0...1 {
                let p=full.floatChannelData![c]
                p.update(from:printed.floatChannelData![c],count:count)
                (p+count).update(from:side.pcm.floatChannelData![c]+e.resumeFrame,count:tail)
            }
            clip=full
        }
        if e.onDeck || (abs(side.speed-1)<1e-6 && side.shift==0) {return clip}
        let speed=DeckTempo(),engine=AVAudioEngine(),player=AVAudioPlayerNode()
        engine.attach(player)
        speed.connect(engine,from:player,to:engine.mainMixerNode,format:stereo)
        speed.setLock(side.locked);speed.shift=side.shift;speed.rate=Float(side.speed)
        let block=1024,warm=8192
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:AVAudioFrameCount(block))
        try engine.start()
        defer{engine.stop()}
        let raw=Int(clip.frameLength)
        let silence=Int((speed.latency*rate).rounded())
        let head=Int((Double(warm)*side.speed).rounded())
        let n=Int((Double(raw)/side.speed).rounded()),extra=min(12288,Int(side.pcm.frameLength)-e.resumeFrame-tail)
        guard n>0,extra>=0,head>0,
              let prepared=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(head+raw+12288)),
              let chunk=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(block)),
              let output=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(n)) else{
            throw BuildFailure("Cannot allocate tempo rehearsal")
        }
        prepared.frameLength=prepared.frameCapacity;output.frameLength=output.frameCapacity
        for c in 0...1 {
            let p=prepared.floatChannelData![c]
            for i in 0..<head {p[i]=clip.floatChannelData![c][min(raw-1,head-i)]}
            (p+head).update(from:clip.floatChannelData![c],count:raw)
            (p+head+raw).update(from:side.pcm.floatChannelData![c]+e.resumeFrame+tail,count:extra)
            (p+head+raw+extra).update(repeating:0,count:12288-extra)
        }
        player.scheduleBuffer(prepared);player.play()
        var cursor = -warm-silence,retries=0
        while cursor<n {
            let amount=min(n-cursor,block)
            let status=try engine.renderOffline(AVAudioFrameCount(amount),to:chunk)
            if status == .cannotDoInCurrentContext && retries<3 {retries+=1;continue}
            let actual=Int(chunk.frameLength),skip=max(0,-cursor)
            guard status == .success,actual>0,actual<=amount else{throw BuildFailure("Unable to print the incoming deck")}
            if actual>skip {
                for c in 0...1 {
                    (output.floatChannelData![c]+(cursor+skip)).update(from:chunk.floatChannelData![c]+skip,count:actual-skip)
                }
            }
            cursor+=actual;retries=0
        }
        return output
    }

    /// Record the desk planner's actual two-channel mix, including any
    /// stretched loop and the receiving deck's tempo-locked release.
    private func opticalRehearsal(_ target:Track,move:Int,name:String,fraction:Double)throws {
        guard moveNames.indices.contains(move),!name.isEmpty,name.allSatisfy({$0.isLetter || $0.isNumber || $0=="-"}),
              (0.05...0.85).contains(fraction),target.index != decks[0].track.index
        else{throw BuildFailure("Invalid projector rehearsal")}
        load(target,1)
        pumpFor(15){!self.loading.isEmpty}
        guard decks[1].track.index==target.index,
              decks.allSatisfy({ FilmLibrary.shared.contains($0.track) })
        else{throw BuildFailure("Two matching video edits required")}
        cross=0;levels();refreshWords()
        stageScene=0;stageGroup = .musicVideo;stageMix=true;stageTypography=0
        projectionMode = .follow;allowStageSpeech=false
        var a=SongSide(decks[0]),b=SongSide(decks[1])
        a.position=a.length*fraction
        let match=DeckMatch(decks[0],decks[1])
        // The two kits carry a tempo change themselves. Forcing beat sync
        // here made it impossible to rehearse the exact live ramp or pivot.
        let changingTempo=move==25 || move==19
        guard (changingTempo ? !match.synced:match.synced),abs(a.speed-1)<0.0001
        else{throw BuildFailure("Use a compatible tempo pair")}
        b.speed=match.rate;b.shift=match.shift;b.locked=true
        let hints=CueLibrary.shared.hints(target)
        b.position=hints.drop ?? b.position
        func vocal(_ i:Int)->[Word] {displayLines(decks[i].track.index)?.flatMap(\.words) ?? []}
        var request=EditRequest(source:a,incoming:b,style:move,match:match,entries:hints,wordsA:vocal(0),wordsB:vocal(1))
        guard var edit=request.plan(),edit.kind==move
        else{throw BuildFailure("No safe matching edit. "+request.message)}
        let printed=try edit.onDeck ? edit.renderExchange():edit.render()
        let clip=try recordedSpeed(printed,edit:edit)
        if changingTempo {
            guard let kit=DrumSource.read(printed) else{throw BuildFailure("No prepared drum transfer for the selected points")}
            edit.drumSource=kit
            print("Incoming kit",kit,"exit BPM",decks[0].track.bpm,"entry BPM",target.bpm)
        }
        if move==PitchArrange.style {
            guard let score=PitchPerformance.read(printed),score.valid,score.measured else{
                throw BuildFailure("The pitch rehearsal needs a measured melody")
            }
            edit.pitchPerformance=score
            print("Pitch score",score.lead ?? "saved",score.taps.count,"notes",score.span ?? 4,
                  "beats on B",edit.hit,"at",60*b.speed/b.beat,"BPM",b.shift,"semitones")
        }
        let lead=Int(6*rate),point=Int((edit.start*rate).rounded()),size=Int(clip.frameLength)
        guard point>lead,point+1024<Int(a.pcm.frameLength),
              let output=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(lead+size))
        else{throw BuildFailure("No room for the rehearsal lead-in")}
        output.frameLength=output.frameCapacity
        for c in 0...1 {
            let samples=output.floatChannelData![c],old=a.pcm.floatChannelData![c]
            samples.advanced(by:lead).update(from:clip.floatChannelData![c],count:size)
            for i in 0..<lead {samples[i]=old[point-lead+i]*Float(a.level)}
            for i in 0..<768 {
                let f=Float(i)/767
                samples[lead+i]=old[point+i]*Float(a.level)*(1-f)+f*samples[lead+i]
            }
            for i in 0..<Int(rate/6) {
                let f=Float(i)/Float(rate/6)
                samples[i]*=f;samples[lead+size-1-i]*=f
            }
        }
        let peak=stereoPeak(output)
        guard peak>0.0001,peak<=1 else{throw BuildFailure("Unsafe output level")}
        print("Optical rehearsal",edit.label,"start",edit.start,"arrival",edit.hit,"beats",edit.beats,"peak",peak)
        try testWave(output,name+"Mix")
        let probe=try LiveStageProbe(self,name,movie:true)
        try probe.scene(edit.start-6,frames:Int(Double(lead+size)*24/rate),custom:true,pair:edit)
    }

    func checkLyricReel()throws {
        FilmLibrary.shared.refresh(wait:true)
        let args=CommandLine.arguments
        func argument(_ flag:String)->String? {
            guard let n=args.firstIndex(of:flag),args.indices.contains(n+1) else{return nil}
            return args[n+1]
        }
        guard let title=argument("--lyric-reel"),!title.isEmpty else{throw BuildFailure("Supply a recording title")}
        let found=availableTracks.filter{$0.file != nil && $0.title.range(of:title,options:[.caseInsensitive,.diacriticInsensitive]) != nil}
        guard found.count==1,let track=found.first else{throw BuildFailure("Title must match exactly one playable track")}
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else{throw BuildFailure("Reduce Motion is enabled")}
        engine.mainMixerNode.outputVolume=0
        let rehearsal=args.contains("--check-pin") || args.contains("--tunak-pivot") || args.contains("--holi-break")
        load(rehearsal ? try rehearsalTrack(track):track,0);pumpFor(15){!self.loading.isEmpty}
        if let into=argument("--into") {
            let found=availableTracks.filter{$0.file != nil && $0.title.range(of:into,options:[.caseInsensitive,.diacriticInsensitive]) != nil}
            guard found.count==1,let next=found.first,decks[0].track.index==track.index
            else{throw BuildFailure("Choose a unique second recording")}
            return try opticalRehearsal(next,move:argument("--move").flatMap(Int.init) ?? 3,
                                        name:argument("--reel-name") ?? "FilmMix",
                                        fraction:argument("--fraction").flatMap(Double.init) ?? 0.34)
        }
        if args.contains("--check-pin") {
            // Preserve the old command for running the updated regression.
            try checkPartySelection()
            for route in AlbumRoute.allCases {try checkAlbumRoute(route)}
            return
        }
        if args.contains("--scene-only") {
            let duration=decks[0].duration
            guard decks[0].track.key==track.key,
                  let film=VideoCue.resolve(decks[0].track,duration:duration).film
            else{throw BuildFailure("No custom film for this cut")}
            if args.contains("--tunak-pivot") || args.contains("--holi-break") {
                let holi=args.contains("--holi-break")
                let name=argument("--reel-name") ?? (holi ? "Focus":"Tunak")
                guard !name.isEmpty,name.allSatisfy({ $0.isLetter || $0.isNumber || $0=="-" }) else{throw BuildFailure("Invalid clip name")}
                let record=holi ? HoliBreak.record:TunakPivot.record
                guard film == -5,DakitiFootage.installed,holi ? DakitiFootage.holiInstalled:DakitiFootage.tunakInstalled else{throw BuildFailure("Need both videos")}
                let (pick,slot)=try pairSuggestion(holi ? .holi:.tunak)
                loadPick(pick.track.index,style:pick.style,row:slot);pumpFor(15){!self.loading.isEmpty}
                guard decks[1].track.song.record==record,style==pick.style else{throw BuildFailure("Wrong suggestion loaded")}
                refreshWords()
                stageScene=0;stageGroup = .musicVideo;stageWords=true;stageTypography=0;stageMix=true
                cross=0;levels()
                decks[0].seek(31,play:false)
                guard let e=makeEdit(forPreview:true),holi ? e.holi:e.tunak else{throw BuildFailure("Pair did not choose "+name+" "+message)}
                let plan=holi ? HoliBreak.plan:TunakPivot.plan
                guard abs(e.start-50.534)<0.04,abs(e.hit-(holi ? 77.28125:36.30))<0.04,
                      plan(decks[1],decks[0])==nil else{throw BuildFailure("Wrong direction or cue")}
                decks[1].manualCue=true
                guard plan(decks[0],decks[1])==nil else{throw BuildFailure("Manual cue override")}
                decks[1].manualCue=false
                let clip=try e.render()
                let count=Int(35*rate),lead=Int(12*rate),start=Int((e.start*rate).rounded())-lead
                let n=Int(clip.frameLength)
                guard start>0,e.resumeFrame+count-lead-n<Int(e.b.pcm.frameLength),
                    let mix=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)) else{throw BuildFailure("Test range")}
                mix.frameLength=mix.frameCapacity
                for c in 0...1 {
                    let x=mix.floatChannelData![c]
                    x.update(from:e.a.pcm.floatChannelData![c].advanced(by:start),count:lead)
                    x.advanced(by:lead).update(from:clip.floatChannelData![c],count:n)
                    x.advanced(by:lead+n).update(from:e.b.pcm.floatChannelData![c].advanced(by:e.resumeFrame),count:count-lead-n)
                    for i in 0..<Int(rate/3) {
                        let f=Float(i)/Float(rate/3)
                        x[i]*=f;x[count-1-i]*=f
                    }
                    print("Splice deltas",abs(x[lead]-x[lead-1]),abs(x[lead+n]-x[lead+n-1]))
                }
                print(e.label,e.start,e.hit,"peak",stereoPeak(mix))
                guard stereoPeak(mix)<1 else{throw BuildFailure("Clipped rehearsal")}
                try testWave(mix,name+"Mix")
                let probe=try LiveStageProbe(self,name,movie:true)
                try probe.scene(e.start-12,frames:840,custom:true,pair:e)
                return
            }
            let dive=args.contains("--dakiti-dive")
            if dive {
                guard DakitiFootage.installed,film == -5,
                      let next=availableTracks.first(where:{$0.file != nil && $0.song.record=="badshah|players"})
                else{throw BuildFailure("Need the DÁKITI video and Players")}
                load(next,1);pumpFor(15){!self.loading.isEmpty}
                guard decks[1].track.key==next.key,abs(decks[0].beat-decks[1].beat)<0.0001
                else{throw BuildFailure("Players edit differs from rehearsal")}
                print("DÁKITI pivot",decks[0].grid+96*decks[0].beat,"Players landing",decks[1].grid+128*decks[1].beat)
            }
            let start=argument("--start").flatMap(Double.init) ?? (dive ? decks[0].grid+48*decks[0].beat:0)
            let length=argument("--length").flatMap(Double.init) ?? (dive ? 68*decks[0].beat:duration-start)
            guard start.isFinite,start>=0,length.isFinite,length>0.05,start+length<=duration+0.001 else{throw BuildFailure("Bad movie range")}
            stageScene=0;stageGroup = .musicVideo;cross=0;levels()
            let titles=args.contains("--film-lyrics")
            if titles {
                refreshWords()
                allowStageSpeech=false
                guard projectorLines(track.index)?.isEmpty==false else{throw BuildFailure("Missing aligned film lyrics")}
                if let rows=stagePassages[track.index] {
                    print("Showing",rows.count,"matched passages")
                }
                stageTypography=0
            }
            if dive,args.contains("--check-bank") {
                let original=style
                bankTips.update(self,force:true)
                pumpFor(8){self.bankTips.evaluating}
                guard !bankTips.evaluating,style==original else{throw BuildFailure("Ranking changed the selection")}
                var count=0
                for j in MoveBank.banks.indices {
                    style=MoveBank.banks[j].indices.lowerBound
                    let tips=bankTips.visible(self)
                    guard tips.count<=2,tips.allSatisfy({bankRange.contains($0.style)}) else{throw BuildFailure("Wrong bank")}
                    count+=tips.count
                    if let top=tips.first {
                        style=top.style
                        captureMixer("bank-fit-\(j)")
                    }
                    print(bankTitle,tips.map{moveNames[$0.style]})
                }
                guard count>0 else{throw BuildFailure("Expected a playable suggestion for this pair")}
                style=original
            }
            let name=argument("--reel-name") ?? (film == -7 ? "GulalSolo":titles ? "Lettered":(dive ? "Dive":"Custom"))
            guard !name.isEmpty,name.allSatisfy({ $0.isLetter || $0.isNumber || $0=="-" }) else{throw BuildFailure("Invalid clip name")}
            let probe=try LiveStageProbe(self,name,movie:true)
            stageWords=titles
            let projected=args.contains("--led") || args.contains("--directed")
            if projected {projectionMode=args.contains("--led") ? .led:.directed}
            print("Rehearsal start",start,"duration",length,"film",film);fflush(stdout)
            try probe.scene(start,frames:Int(length*24),custom:!projected,dive:dive)
            if titles {
                guard probe.letteredFrames>0 else{throw BuildFailure("Missing lyric plates")}
                print("Lettered frames",probe.letteredFrames)
            }
            return
        }
        refreshWords()
        guard decks[0].track.key==track.key,let lines=displayLines(track.index),
              let source=lyricSources[track.index],["SYNC","VDJ","LRC"].contains(source)
        else{throw BuildFailure("No trusted lyric source for this recording")}
        let cues=LyricMoment.score(lines)
        let near=argument("--near").flatMap(Double.init) ?? 0
        guard near.isFinite,let cue=cues.min(by:{abs($0.hit-near)<abs($1.hit-near)}) else{throw BuildFailure("No matched phrase")}
        stageWords=true;stageMoments=true;stageScene=0;stageGroup = .musicVideo
        cross=0;levels()
        let start=max(0,cue.start-0.65)
        let length=min(decks[0].duration,cue.end+0.75)-start
        guard length>0.5 else{throw BuildFailure("Insufficient audio around cue")}
        let probe=try LiveStageProbe(self,"LyricCue",movie:true)
        print("Rehearsing",source,cues.count,"cues",cue.act.rawValue,cue.marks.map{String(format:"%.3f",$0)})
        print("Rehearsal start",String(format:"%.6f",start),"hit",String(format:"%.6f",cue.hit))
        try probe.rehearse(cue,source:track.key,lines:lines,start:start,frames:Int(length*24))
    }
    func checkFullAuto(_ shot:(NSView,String)->Void)throws {
        func check(_ value:Bool,_ label:String)throws {
            if !value {throw BuildFailure("Full Auto • "+label+" • "+message)}
        }
        guard ready() else{throw BuildFailure("No audio engine")}
        engine.mainMixerNode.outputVolume=0
        played.removeAll()
        changeRecords(.party)
        func press(_ on:Bool){
            pad.handle(PadCommand(action:"fullAuto",deck:0,value:on ? 1:0))
        }
        func armed()throws->QueuedMix {
            pumpFor(18){self.later==nil && self.fullAuto != nil}
            guard let q=later else{throw BuildFailure("Auto queue unavailable • "+message)}
            try check(fullAuto != nil && decks[q.from].running && !decks[1-q.from].running,"one live deck")
            try check(suggestionCrate.contains{$0.key==decks[1-q.from].track.key},"ignored crate")
            try check(q.start>decks[q.from].position+QueuedMix.scheduleLead,"late cue")
            print("Armed",decks[q.from].track.title,"→",decks[1-q.from].track.title,moveNames[q.kind],Int((q.ending.at-q.source.position)/q.source.speed),"s");fflush(stdout)
            return q
        }
        let saved=decks.map{$0.track.key}
        try check(!VideoCue.catalog.isEmpty,"missing stage catalog")
        for cue in VideoCue.catalog.values {
            let first=cue.scene(.musicVideo,phrase:0,excluding:-1,ordinary:25)
            let next=cue.scene(.musicVideo,phrase:2,excluding:first,ordinary:28)
            if let film=cue.film {
                try check(first==film && next==film && cue.scenes.isEmpty,"custom film routing")
                try check(cue.scene(.film,phrase:2,excluding:26,ordinary:33,landed:true)==film,"lost film on drop")
                try check(cue.forCut(205.1).film==film && cue.forCut(242).film==nil,"wrong edit")
                try check(cue.scene(.lasers,phrase:0,excluding:-1,ordinary:41)==41,"custom film escaped bank")
                continue
            }
            if cue.scenes.isEmpty {
                try check(first==26 && next==26,"unrelated fallback location")
                try check(cue.scene(.film,phrase:0,excluding:-1,ordinary:28)==28,"interfered with cinema")
            } else {
                try check(first==cue.scenes.first && next==cue.scenes.last,"theme scene order")
                try check((0..<32).allSatisfy{cue.scenes.contains(cue.scene(.musicVideo,phrase:$0,excluding:first,ordinary:27))},"filler scene")
            }
            try check(cue.scene(.lasers,phrase:0,excluding:-1,ordinary:41)==41,"video escaped laser bank")
            try check(cue.scene(.musicVideo,phrase:0,excluding:-1,ordinary:25,landed:true)==(cue.scenes.isEmpty ? 26:cue.scenes[cue.hook]),"video drop")
        }
        let tracks=availableTracks.filter{$0.file != nil}
        let evidence=Dictionary(grouping:tracks,by:{VideoCue.lookup($0.song)?.basis ?? "Audio"}).mapValues{$0.count}
        print("Catalog",VideoCue.catalog.count,videoCoverage(),evidence)
        changeAutoPace(.medium)
        press(true);press(false)
        pumpFor(12){!self.loading.isEmpty || self.hasLater}
        try check(fullAuto==nil && !hasLater && decks.map{$0.track.key}==saved,"stale decoder replaced a song")
        press(true);press(true)
        var q=try armed()
        try check(pad.snapshot(self).fullAuto==true,"missing iPad light")
        let mid=q.exitTime
        func retime(_ pace:AutoPace)throws->QueuedMix {
            let old=laterToken,receiver=decks[1-q.from].track.key
            let cmd=PadCommand(action:"autoPace",deck:0,value:Double(pace.rawValue))
            pad.handle(cmd)
            let stamp=paceRevision
            pad.handle(cmd)
            try check(later != nil && laterToken==old && paceRevision==stamp,"lost queue or repeated iPad pace")
            pumpFor(12){self.laterToken==old && self.fullAuto != nil}
            let plan=try armed()
            try check(laterToken != old && plan.source.pcm===q.source.pcm &&
                      decks[1-plan.from].track.key==receiver && pad.snapshot(self).autoPace==pace.rawValue,
                      "retime changed the song or lost its clock")
            return plan
        }
        let last=try retime(.nearEnd)
        let fast=try retime(.fast)
        if last.exitTime-q.source.position>90*q.source.speed {
            try check(fast.exitTime<mid && mid<last.exitTime,"pace windows out of order")
        }
        print("Exit points in seconds",Int(fast.exitTime),Int(mid),Int(last.exitTime))
        q=fast
        shot(self,"FullAuto")
        let live=decks[q.from],p=live.position
        setMixerKnob(q.from,2,-0.3)
        pumpFor(0.35){true}
        try check(later != nil && live.position>p && fullAuto != nil,"lost plan after EQ")
        press(false)
        try check(live.running && !hasLater && fullAuto==nil && abs(live.knobs[2])<0.001,"cancelled playback or stuck EQ")
        toggleFullAuto()
        var records=Set([live.track.song.record])
        for n in 0..<3 {
            q=try armed()
            let from=decks[q.from],to=decks[1-q.from]
            try check(records.insert(to.track.song.record).inserted,"repeat")
            let destination=to.track.key
            // Skip only the long idle lead-in. Leave real render, host
            // scheduling, envelope, deck swap and next load untouched.
            from.seek(q.start-2.65*q.source.speed,play:true)
            pumpFor(6){self.auto==nil && self.fullAuto != nil}
            try check(auto != nil && fullAuto != nil,"no scheduled move")
            if let event=auto {
                pumpFor(8){self.clock<event.at+event.len*0.23}
                if n==2 {
                    press(false)
                    try check(fullAuto==nil && auto != nil,"interrupted audio on Auto off")
                }
            }
            pumpFor(50){self.isBusy}
            try check(!isBusy && to.running && !from.running && to.track.key==destination,"unfinished handoff")
            try check(to.programGain>0.01,"silent receiver")
            if n==2 {try check(!hasLater && fullAuto==nil,"automatic restart")}
        }
        toggleFullAuto()
        _=try armed()
        toggleLater()
        pumpFor(0.45){true}
        try check(fullAuto==nil && !hasLater && decks[programSide].running,"Cancel Later rearmed")
        played=Set(library.map(\.key))
        toggleFullAuto();pumpFor(1){true}
        try check(fullAuto==nil && !hasLater && decks[programSide].running,"exhausted crate repeated")
        print("Full Auto passed 3 live handoffs, 4 unique songs, duplicate iPad messages, EQ, manual cancellation, in-flight off and exhaustion")
    }
}
