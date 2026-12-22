import AVFoundation

// Keep the original handoff until a DJ explicitly takes a prepared extension.
// Neither planning nor deferring the handoff moves a transport.
struct QueuedMix {
    static let scheduleLead=1.65
    let from:Int,choice:Int,kind:Int
    let source:SongSide,target:SongSide
    let start:Double,ending:Ending
    let edit:Edit?,loop:LoopSignal?,clip:AVAudioPCMBuffer?
    var hold:PhraseHold = .checking
    var desk:DeskTiming?
    var pinned=false

    enum Timing {case wait,submit,missed,findNext}
    static func timing(_ delay:Double,pinned:Bool)->Timing {
        guard delay.isFinite else{return .missed}
        if delay>scheduleLead {return .wait}
        if delay>0.08 {return .submit}
        return pinned ? .missed:.findNext
    }

    struct Request {
        let side:Int,style:Int,a:SongSide,b:SongSide,match:DeckMatch,manual:Bool
        let trackA:Track,trackB:Track,left:[Word],right:[Word]
        let hints:EntryHints,words:Wordplay
        var routine:PairRoutine?
        var keepStemMix=false
        var autoPace:AutoWindow?,autoDrop:Double?

        func prepare()->QueuedMix? {
            let soon=a.position+QueuedMix.scheduleLead*a.speed
            guard let ending=Ending.find(a,words:left,earliest:soon+2*a.beat) else{return nil}
            let end=autoPace.map{ending.livePhrase(a,words:left,window:$0,drop:autoDrop)} ?? ending
            // Preserve the scored break, the incoming pickup and native
            // playback rates. A generic phrase pass would move those cuts.
            if !manual,!keepStemMix,let album=AlbumRoute.match(trackA,trackB),album.style==style,
               let e=album.plan(a,b,near:end.at,window:autoPace),e.start>soon,
               let clip=try? e.render() {
                let finish=Ending(beat:a.beat,at:e.start+e.beats*a.beat,reason:album.title)
                return QueuedMix(from:side,choice:style,kind:style,source:a,target:b,
                    start:e.start,ending:finish,edit:e,loop:nil,clip:clip,hold:.blocked("FIXED CUE"))
            }
            var other=b
            if match.synced && style != 25 {
                other.speed=match.rate;other.locked=true;other.shift=match.shift
            }
            let limit=b.length-4*b.beat-0.15
            guard limit>0 else{return nil}
            func landing(_ lead:Int)->Double? {
                if manual {return b.position<=limit ? b.position:nil}
                let first=Double(lead)*b.beat
                guard first<=limit else{return nil}
                let hit=hints.select(other,right,lead:lead,limit:limit)
                    ?? other.map?.entry(near:b.position,leadBeats:lead)
                    ?? max(b.position,first)
                return hit<=limit ? hit:nil
            }
            func printMix(_ candidate:Edit?)->QueuedMix? {
                guard let original=candidate,original.start>soon else{return nil}
                let window=max(soon+original.beats*a.beat,end.at-9)...max(soon+original.beats*a.beat,min(a.length-0.08,end.at+7))
                var e=original.phrased(VocalPhrases(a,left),VocalPhrases(other,right),
                                      manual:manual || original.kind==PitchArrange.style,window:window,
                                      saved:hints.saved,limit:limit)
                guard e.start>soon else{return nil}
                if e.kind==PitchArrange.style {
                    guard let plan=PitchArrange.confirmed(e,automatic:!manual) else{return nil}
                    e.pitchPlan=plan
                }
                if let pace=autoPace {
                    let arrival=e.start+e.beats*a.beat
                    guard arrival<=pace.high+3*a.speed,
                          arrival>=min(pace.low,end.at)-3*a.speed else{return nil}
                }
                let loop=e.isLoopExchange ? LoopSignal(e):nil
                let clip=e.onDeck ? nil:try? e.render()
                guard (!e.isLoopExchange || loop != nil),(e.onDeck || clip != nil) else{return nil}
                return QueuedMix(from:side,choice:style,kind:e.kind,source:a,target:b,
                                 start:e.start,ending:end,edit:e,loop:loop,clip:clip)
            }
            func desk(_ kind:Int)->QueuedMix? {
                let original=end.at-DeskMotion.length(kind,pulse:a.beat/a.speed)*a.speed
                let receiver=DeskTiming.lead(kind)==0 ? b:other
                let request=EditRequest(source:a,incoming:receiver,style:kind,match:match,
                    entries:hints,wordsA:left,wordsB:right,manual:manual)
                guard let timing=request.deskTiming(near:original),timing.start>=soon else{return nil}
                return QueuedMix(from:side,choice:style,kind:kind,source:a,target:b,
                                 start:timing.start,ending:Ending(beat:a.beat,at:timing.end,reason:end.reason),
                                 edit:nil,loop:nil,clip:nil,desk:timing)
            }
            func fallback()->QueuedMix? {
                if !keepStemMix,let hit=landing(0),let mix=printMix(Edit(prepared:a,next:other,style:18,exit:end.at,hit:hit)) {return mix}
                return desk(1)
            }
            if !renderedMove(style) {
                if (style==0 || style>=10) && !match.synced {return fallback()}
                return desk(style) ?? fallback()
            }
            let earliest=max(soon+4*a.beat,end.at-10)
            let latest=min(end.at+6,a.length-0.12)
            guard earliest<latest else{return fallback()}
            if let routine,!manual,routine.style==style,match.synced,match.compatible,
               PairRoutine.find(trackA,trackB)?.id==routine.id,
               let plan=printMix(routine.make(a,other,near:end.at,limit:limit)) {return plan}
            if style==16,match.synced,let x=BassSource(a),let y=BassSource(other) {
                let length=Double(BassPlan.bars*4)*a.beat
                let lower=max(soon,end.at-length-14),upper=min(end.at-length+4,a.length-length-0.12)
                if lower<=upper,
                   let p=BassPlan.choose(x,y,start:lower...upper,preferred:end.at-length,entry:b.position,
                        limit:limit,hints:hints,manual:manual ? b.position:nil),
                   var e=Edit(prepared:a,next:other,style:16,exit:p.start+length,hit:p.hit,bars:BassPlan.bars) {
                    e.bassMatch=p.match
                    if let mix=printMix(e) {return mix}
                }
            } else if liveExchange(style),match.synced {
                if !manual,let p=PairPlan.choose(a,other,voiceA:left,voiceB:right,preferredExit:end.at,
                      limit:limit,allowLong:match.compatible || style==23,hints:hints,preferredStyle:style),
                   let mix=printMix(Edit(prepared:a,next:other,style:style,exit:p.exit,hit:p.hit,bars:p.bars)) {
                    return mix
                }
                if manual {
                    let bars=editBars(style),prior=Double(2*bars)*b.beat
                    if b.position>=prior,let mix=printMix(Edit(prepared:a,next:other,style:style,
                       exit:end.at,hit:b.position+prior,bars:bars)) {return mix}
                }
            } else if style==PitchArrange.style {
                guard match.synced,let preferred=landing(0) else{return fallback()}
                let bars=end.at-soon>16*a.beat ? 4:2
                let cues=PitchArrange.source(a,start:end.at-Double(4*bars)*a.beat,part:other.pitchPart,
                                             from:a.cents,to:other.cents)
                guard (manual || match.compatible),
                      let riff=PitchArrange.choose(other,cues:cues,preferred:preferred,hints:hints,words:right,
                          limit:manual ? limit:min(limit,b.length*0.60,b.length-35),fixed:manual,
                          bars:bars,automatic:!manual) else{return fallback()}
                if let mix=printMix(Edit(prepared:a,next:other,style:style,exit:end.at,
                                         hit:riff.hit,bars:bars)) {return mix}
            } else if stemMove(style) {
                if let p=VocalPlan.choose(style,a,other,exits:earliest...latest,preferred:end.at,
                                         limit:limit,hints:hints,manual:manual ? b.position:nil,wordsA:left,wordsB:right),
                   let mix=printMix(Edit(prepared:a,next:other,style:style,exit:p.exit,hit:p.hit)) {return mix}
            } else if style==9 {
                if let x=a.map,let y=other.map,
                   let word=words.best(trackA,trackB,gridA:a.grid,gridB:b.grid,match:match,
                                       after:earliest,before:latest,limit:limit,hints:hints),
                   Wordplay.balanced(x,y,word,beat:a.beat),
                   let mix=printMix(Edit(prepared:a,next:other,style:9,exit:word.outTime,hit:word.inTime)) {
                    return mix
                }
            } else if style != 16 && !liveExchange(style) {
                let ratio=a.beat*other.speed/a.speed/b.beat
                if style==19 && (!a.known || !b.known || MetricPivot(1/ratio)==nil) {return fallback()}
                if style==25 && (!a.known || !b.known || !(0.62...1.58).contains(ratio) || abs(ratio-1)<=0.012) {return fallback()}
                if let hit=landing(leadBeats(style)),let mix=printMix(Edit(prepared:a,next:other,style:style,
                   exit:end.at,hit:hit)) {return mix}
            }
            return fallback()
        }
    }
}

extension Booth {
    var hasLater:Bool {later != nil || searchingLater}
    var canQueue:Bool {
        guard assist,!performingSet,!isBusy,loading.isEmpty,!transportHeld else{return false}
        let i=programSide
        guard assistIssue(to:1-i,route:.move(style))==nil else{return false}
        if splitMove(style) && !decks.allSatisfy({$0.stems.ready}) {return false}
        return !decks[1-i].running && decks.allSatisfy{$0.loopStart==nil}
    }
    var laterCountdown:String? {
        if searchingLater {return "Scanning…"}
        guard let q=later else{return nil}
        return timeString(ceil(max(0,(q.start-decks[q.from].position)/q.source.speed)))
    }
    func queuedStart(_ i:Int)->Double? {
        guard let q=later else{return nil}
        if i==q.from {return q.start}
        if let loop=q.loop {return loop.startB}
        if let e=q.edit {return e.incoming(at:0)}
        if let desk=q.desk {return desk.entry}
        return nil
    }
    func clearLater() {
        guard hasLater else{return}
        laterToken &+= 1;later=nil;searchingLater=false;mixerReturn=nil
        message="Mix Later cancelled"
    }
    func toggleLater(automatic:Bool=false,replacing:Bool=false) {
        if hasLater && !replacing {stopFullAuto();clearLater();return}
        if replacing && (!automatic || fullAuto?.armed != true) {return}
        if !automatic {stopFullAuto()}
        let i=programSide,a=decks[i],b=decks[1-i]
        guard allowAssist(to:1-i,route:.move(style)) else{return}
        if splitMove(style) && !decks.allSatisfy({$0.stems.ready}) {
            message="Prepare stems on both decks first";return
        }
        guard canQueue else{message="Pause the next deck and exit loops first";return}
        guard ready() else{return}
        stopListen()
        if !a.running {a.toggle();active=i}
        var req=QueuedMix.Request(side:i,style:style,a:SongSide(a),b:SongSide(b),
            match:DeckMatch(a,b),manual:b.manualCue || abs(b.position-b.cue)>0.02,
            trackA:a.track,trackB:b.track,left:transcripts[a.track.index] ?? [],
            right:transcripts[b.track.index] ?? [],hints:CueLibrary.shared.hints(b.track),words:wordplay,
            routine:pairRoutine,keepStemMix:customStems)
        if automatic {
            let phase=Double((fullAuto?.seen.count ?? 1)%12)/12
            let ideal=SetPace(0).ideal(a.track,length:a.duration,phase:phase)
            req.autoPace=AutoWindow(autoPace,entry:fullAuto?.entryPosition ?? a.position,side:req.a,ideal:ideal)
            req.autoDrop=CueLibrary.shared.hints(a.track).drop
        }
        // An armed handoff keeps its public token and its Hold calculation
        // until the new plan wins. Rapid pace selections invalidate each
        // other independently of the plan that is still on the board.
        if !replacing || later==nil {laterToken &+= 1}
        paceRevision &+= 1
        let token=laterToken,revision=paceRevision
        searchingLater=later==nil
        message=automatic ? "Full Auto • "+autoPace.label+" • finding a phrase…":"Finding the last full phrase…"
        work.async { [req] in
            let plan=req.prepare()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.laterToken==token,self.paceRevision==revision else{return}
                self.searchingLater=false
                // Keep the original deadline audible and cancellable while
                // computing a new one. A late result cannot overwrite it.
                if replacing,let existing=self.later {
                    guard let plan,self.stillQueued(existing),
                          min(existing.start,plan.start)>self.decks[i].position+QueuedMix.scheduleLead*plan.source.speed
                    else{self.message=self.autoPace.label+" from the next song";return}
                    self.laterToken &+= 1
                }
                guard let plan else {self.message="Too little music left • use Mix Now";return}
                let installed=self.laterToken
                self.later=plan
                let name=plan.edit?.label ?? moveNames[plan.kind]
                self.message=(plan.kind==plan.choice ? name:"No clean match • "+name)+" at "+timeString(plan.start)
                self.driveLater()
                guard self.laterToken==installed,self.later != nil else{return}
                // Don't delay Mix Now, a track load or the original deadline
                // while checking the extra music and rendering any new clip.
                DispatchQueue.global(qos:.utility).async { [weak self] in
                    let option=plan.phraseHold(words:req.left,right:req.right)
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.laterToken==installed else{return}
                        self.later?.hold=option
                    }
                }
            }
        }
    }
    func stillQueued(_ q:QueuedMix)->Bool {
        let i=q.from,a=decks[i],b=decks[1-i]
        return canQueue && a.running && i==programSide && q.choice==style &&
            a.buffer===q.source.pcm && b.buffer===q.target.pcm &&
            a.grid==q.source.grid && b.grid==q.target.grid && a.beat==q.source.beat && b.beat==q.target.beat &&
            abs(b.position-q.target.position)<0.02 &&
            a.speed.shift==q.source.shift && b.speed.shift==q.target.shift &&
            a.keyLock==q.source.locked && b.keyLock==q.target.locked &&
            Double(a.speed.rate)==q.source.speed && Double(b.speed.rate)==q.target.speed
    }
    func driveLater() {
        guard let q=later else{return}
        driveMixerReturn(at:clock)
        let i=q.from,a=decks[i]
        // A fallback may be a different route from the requested move.
        if let issue=assistIssue(to:1-i,route:.move(q.kind)) ?? assistIssue(to:1-i,route:.move(q.choice)) {
            clearLater();message=issue;return
        }
        guard stillQueued(q) else{
            clearLater()
            if q.pinned {message="Deck timing changed • select a new phrase"}
            return
        }
        let host=mach_absolute_time()
        let pos=a.beatAtHost(host).map{a.grid+$0*a.beat} ?? a.position
        let delay=(q.start-pos)/q.source.speed
        let action=QueuedMix.timing(delay,pinned:q.pinned)
        if action == .wait {return}
        // A click on ARM consents to one specific exchange. A delayed
        // event loop must not turn that into a different, immediate move.
        if action == .missed {
            clearLater();loadedCue=nil
            message="That phrase passed • choose another cue"
            return
        }
        let marks=[mixMark(0),mixMark(1)]
        driveMixerReturn(at:.infinity)
        later=nil;laterToken &+= 1
        stopListen()
        if q.kind != style {style=q.kind;chosen=false;chosenPair=nil}
        if action == .findNext {
            message="Late phrase passed • mixing now";launch();return
        }
        // The audio host owns the last 1.65 seconds of countdown. Retain
        // the small display coordinates, never the preparation buffers.
        defer {if auto != nil {scheduledMarks=marks}}
        guard let e=q.edit else{launch(queuedDelay:delay,placement:q.desk);return}
        if e.onDeck {armExchange(e,to:1-i,banks:q.loop);return}
        guard let clip=q.clip else{message="Could not schedule "+e.label;return}
        guard armPrinted(e,clip,to:1-i) else{return}
        message=e.label+" • "+q.ending.reason
    }
}
