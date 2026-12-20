import AppKit
import AVFoundation

extension Booth {
    var isBusy:Bool {auto != nil || rendering || mashup != nil}
    func stopListen(){
        listening=false;previewSetIndex=nil;cueMix=nil;previewJob &+= 1;trials.clear()
        audition.stop()
    }
    func listen(rehearse:Bool){
        if audition.isPlaying || listening {stopListen();listening=false;return}
        guard assist,!isBusy,loading.isEmpty,!performingSet else {message="Finish the current mix first";return}
        if rehearse && decks.contains(where:{$0.running}) {message="Pause both decks before rehearsing";return}
        if !rehearse && audition.deviceName==nil {audition.selectOutput();guard audition.deviceName != nil else{message="Connect a second output for private preview";return}}
        if !renderedMove(style) {startTrial(nil,rehearse ? .main:trialOutput);return}
        if let e=makeEdit(forPreview:true,prepared:{ [weak self] e in self?.renderPreview(e,rehearse:rehearse) }) {
            renderPreview(e,rehearse:rehearse)
        }
    }
    private func renderPreview(_ e:Edit,rehearse:Bool){
        let ticket=previewJob,to=1-programSide
        listening=true
        message="Rendering "+e.label
        work.async {
            let result=Result{try e.render()}
            DispatchQueue.main.async { [weak self] in
                guard let self,ticket==self.previewJob else{return}
                self.listening=false
                if rehearse && self.decks.contains(where:{$0.running}) {return}
                guard self.allowAssist(to:to,route:.preview) else{return}
                do {
                    try self.audition.play(result.get(),rehearsalOnMain:rehearse,side:e.onDeck ? nil:e.b)
                    self.message=(rehearse ? "Rehearsal • main":"Preview • headphones")+" / "+e.label
                    if rehearse && e.onDeck {
                        self.cueMix=PreviewMix(curve:ExchangeCurve(e),to:to,duration:e.overlap)
                    }
                    self.lastHeard=e
                }catch{self.message=error.localizedDescription}
            }
        }
    }
    func attachedRoutine(_ cue:PairRoutine,near:Double?=nil)->Edit? {
        let i=programSide,a=decks[i],b=decks[1-i],match=DeckMatch(a,b)
        guard !b.manualCue,abs(b.position-b.cue)<0.02,a.stems.ready,b.stems.ready,
              !a.stems.changed,!b.stems.changed,match.synced,match.compatible,
              PairRoutine.find(a.track,b.track)?.id==cue.id else{return nil}
        var target=SongSide(b)
        target.speed=match.rate;target.shift=match.shift;target.locked=true
        return cue.make(SongSide(a),target,near:near,limit:b.duration)
    }
    func makeEdit(forPreview:Bool=false,prepared:((Edit)->Void)?=nil)->Edit? {
        let i=programSide,a=decks[i],b=decks[1-i]
        guard allowAssist(to:1-i,route:forPreview ? .preview:.move(style)) else{return nil}
        guard !b.running,a.loopStart==nil,b.loopStart==nil else {
            message="Pause the incoming deck and exit loops first";return nil
        }
        var target=SongSide(b)
        let match=DeckMatch(a,b)
        if match.synced && style != 25 {target.speed=match.rate;target.shift=match.shift;target.locked=true}
        if splitMove(style) {
            guard a.track.bassMap?.stereoReady==true,b.track.bassMap?.stereoReady==true,
                  a.track.stem != nil,b.track.stem != nil else {
                message="Performance menu • Prepare Library on both tracks";return nil
            }
            guard match.synced else{message="Stem blends need similar tempos • try Tempo Ramp";return nil}
        }
        if style==HoliBreak.style,let holi=HoliBreak.plan(a,b) {return holi}
        if style==19,let pivot=TunakPivot.plan(a,b) {return pivot}
        if style==19 {
            guard a.track.bpm>0,b.track.bpm>0,MetricPivot(target.beat*Double(a.speed.rate)/target.speed/a.beat) != nil else{
                message="Pivot Loop needs a shared rhythm like 96 → 128 • try Tempo Ramp";return nil
            }
        }
        if style==25 {
            let ratio=a.beat*target.speed/Double(a.speed.rate)/target.beat
            guard a.track.bpm>0,b.track.bpm>0,(0.62...1.58).contains(ratio),abs(ratio-1)>0.012 else{
                message="Tempo Ramp needs different tempos within range";return nil
            }
        }
        if style==9,let old=chosenPair {
            let valid=verifiedBridge(a,b)
            if valid?.outTime != old.outTime || valid?.inTime != old.inTime || valid?.word != old.word {
                chosen=false;chosenPair=nil;lastHeard=nil
                style=match.compatible && match.synced ? 3:18
                suggested=style;rationale="Word cue changed • "+moveNames[style]
                message=rationale
            }
        }
        if let e=lastHeard,e.kind==style,e.a.pcm===a.buffer,e.b.pcm===b.buffer,
           abs(e.b.position-b.position)<0.001,e.a.speed==Double(a.speed.rate),e.b.speed==target.speed,e.b.shift==target.shift,e.b.locked==target.locked,
           e.a.shift==a.speed.shift,e.a.locked==a.keyLock,
           e.start>a.position+0.5,e.start-a.position<9 {return e}
        let manual=b.manualCue || abs(b.position-b.cue)>0.02
        if let cue=pairRoutine,cue.style==style,!manual {
            if let custom=attachedRoutine(cue) {return custom}
            pairRoutine=nil
            if chosen {message="This pair no longer lines up • change move or try Mix Later";return nil}
        }
        let link=style==9 ? chosenPair ?? (chosen ? bridge(a,b.track):verifiedBridge(a,b)):nil
        var request=EditRequest(source:SongSide(a),incoming:target,style:style,match:match,
            entries:CueLibrary.shared.hints(b.track),wordsA:transcripts[a.track.index] ?? [],wordsB:transcripts[b.track.index] ?? [],
            chosen:chosen,manual:manual,customStems:customStems,connection:link)
        // Capture immutable audio and analysis references on the main thread.
        // The expensive motif search and phrase scan run on the render queue.
        // A cancelled job can never arm a later selection or restart playback.
        if let prepared {
            let ticket=forPreview ? previewJob:job
            if forPreview {listening=true} else {rendering=true}
            let snapshot=request
            message="Finding the phrase • "+moveNames[style]
            work.async {
                var plan=snapshot
                let edit=plan.plan(),note=plan.message,expired=plan.expired
                DispatchQueue.main.async { [weak self] in
                    guard let self,ticket==(forPreview ? self.previewJob:self.job) else{return}
                    if forPreview {self.listening=false} else {self.rendering=false}
                    guard self.assist,self.style==snapshot.style,self.programSide==i,
                          self.decks[i].buffer===snapshot.source.pcm,
                          self.decks[1-i].buffer===snapshot.incoming.pcm else{return}
                    if expired {self.chosenPair=nil}
                    if !note.isEmpty {self.message=note}
                    guard let edit else{
                        if note.isEmpty {self.message="No clear entrance • try a different move"}
                        return
                    }
                    prepared(edit)
                }
            }
            return nil
        }
        let result=request.plan()
        if request.expired {chosenPair=nil}
        if !request.message.isEmpty {message=request.message}
        return result
    }
    func armRemix(_ i:Int){
        if let e=makeEdit(prepared:{ [weak self] e in self?.armResolved(e,from:i) }) {
            armResolved(e,from:i)
        }
    }
    private func armResolved(_ e:Edit,from i:Int){
        if e.isLoopExchange {
            let ticket=job
            rendering=true;message="Preparing the bassline bend…"
            work.async {
                let signal=LoopSignal(e)
                DispatchQueue.main.async { [weak self] in
                    guard let self,ticket==self.job else{return}
                    self.rendering=false
                    guard let signal else{self.message="Missing bass stem • prepare the library";return}
                    self.armExchange(e,to:1-i,banks:signal)
                }
            }
            return
        }
        if e.onDeck {armExchange(e,to:1-i);return}
        let ticket=job
        rendering=true
        message="Preparing "+e.label
        work.async {
            let result=Result{try e.render()}
            DispatchQueue.main.async { [weak self] in
                guard let self,ticket==self.job else{return}
                self.rendering=false
                let clip:AVAudioPCMBuffer
                do {clip=try result.get()}catch {self.message=error.localizedDescription;return}
                guard self.armPrinted(e,clip,to:1-i) else{return}
                self.message=e.label+" → "+timeString(e.hit)
            }
        }
    }
    // NOW, queued and set playback share a single host timestamp. AppKit
    // observes this handoff, but the source callbacks own its audio envelope.
    func armPrinted(_ e:Edit,_ clip:AVAudioPCMBuffer,to:Int)->Bool {
        let a=decks[1-to],b=decks[to]
        guard allowAssist(to:to,route:.move(e.kind)) else{return false}
        guard a.running,!b.running,e.a.pcm===a.buffer,e.b.pcm===b.buffer,
              a.loopStart==nil,b.loopStart==nil,!e.onDeck else{
            message="Decks changed • line up the next mix";return false
        }
        let now=mach_absolute_time(),anchor=clock
        let position=a.beatAtHost(now).map{a.grid+$0*a.beat} ?? a.position
        let delay=(e.start-position)/Double(a.speed.effectiveRate)
        guard delay>0.04 else{message="Window passed • press Return to line up the next mix";return false}
        let host=now+AVAudioTime.hostTime(forSeconds:delay)
        let old=a.programGain
        guard b.schedule(e,clip,host:host) else{message="Could not schedule "+e.label;return false}
        a.stems.trim.arm(host,incoming:false,level:old)
        auto=(anchor+delay,e.seconds,cross,to,e.kind)
        return true
    }
    func liveRemix(_ e:Edit,to:Int,from:Double){
        let a=decks[1-to],b=decks[to],t=b.renderPosition
        if t<=0 {return}
        let progress=clamp(t/e.duration)
        cross=from+(Double(to)-from)*progress
        guard progress>=1 else{return}
        b.edit=nil;b.printedOrigin=nil
        if chosen && fullAuto==nil && !CommandLine.arguments.contains("--check") {advisor.learn(a,b,style:e.kind)}
        a.seek(a.cue,play:false)
        active=to;auto=nil;cross=Double(to);levels()
        if performingSet {setArrived(setIndex+1);return}
        recommend()
        rank();lastHeard=nil;message="Completed "+e.label
    }
    func releaseRemix(){
        job &+= 1; rendering=false
        guard let a=auto,let e=decks[a.to].edit else{return}
        let incoming=decks[a.to],outgoing=decks[1-a.to],t=incoming.renderPosition
        // A brake, roll or echo may contain no B at all before the landing.
        // Only an actual two-song overlap trades ownership at the midpoint.
        let landing=e.beats*e.unit
        let pivot=longOverlap(e.kind) ? landing*0.5:landing
        let resume=t>=pivot || !outgoing.running
        if !resume {
            let original=incoming.printedOrigin
            incoming.seek(original?.position ?? e.b.position,play:false)
            if let original {
                incoming.keyLock=original.locked;incoming.speed.shift=original.shift
                incoming.speed.rate=original.rate
            }
            cross=a.from;active=1-a.to
        } else {
            // After the landing, B is already on its exact original timeline.
            // Keep the current source and its echo tail; a seek would replay
            // part of the most recent render quantum and reset the decoder.
            if t>=landing {incoming.edit=nil;incoming.printedOrigin=nil}
            else {incoming.seek(e.incoming(at:t),play:true)}
            cross=Double(a.to);active=a.to;outgoing.seek(outgoing.cue,play:false)
        }
        auto=nil;levels();message="Manual control"
    }
}
