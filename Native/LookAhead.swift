import AVFoundation

/// A recommendation owns one future *source* cue. Pausing or changing tempo
/// never turns the countdown into a wall-clock deadline. The actual edit
/// still has to qualify against both loaded recordings before it can run.
struct PickCue:Equatable {
    let from:String,to:String,at:Double,style:Int
    let tempo:Double,grid:Double,shift:Int,locked:Bool
    var album:AlbumRoute?
    func matchesSource(_ a:Deck)->Bool {
        from==a.track.key && a.loopStart==nil && a.grid==grid &&
        Double(a.speed.rate)==tempo && a.speed.shift==shift && a.keyLock==locked && at>a.position &&
        (album==nil || (!a.stems.changed && a.track.bassMap?.stereoReady==true))
    }
    func fits(_ a:Deck,_ b:Deck,_ kind:Int)->Bool {
        matchesSource(a) && to==b.track.key && style==kind &&
        b.loopStart==nil && !b.running && !b.manualCue && abs(b.position-b.cue)<0.02 &&
        (album==nil || album?.plan(a,b) != nil)
    }
    static func opportunities(_ source:ScoredSide,_ words:[Word])->[Double] {
        let unit=source.beat,speed=source.speed,now=source.position
        let limit=min(source.length-12*unit,now+speed*60)
        guard source.known,unit>0,now+7*speed<limit else{return []}
        let guide=VocalPhrases(source,words)
        var cues=[Double]()
        // Hold suggestions through several complete phrases. Different
        // windows make the list turn over one group at a time.
        for distance in [16.0,23,30,37,44,51] {
            let base=now+distance*speed
            let lo=max(now+7*speed,base-3.5*speed),hi=min(limit,base+3.5*speed)
            guard lo<hi else{continue}
            let goal=guide.release(proposed:base,starts:lo...hi,after:0,playingFrom:now,near:base)
            let times=source.map?.boundaries(from:lo,through:hi) ?? []
            let t=times.max{ x,y in x.weight-0.55*abs(x.at-goal)<y.weight-0.55*abs(y.at-goal)}?.at
            let bar=4*unit
            let point=t ?? (source.grid+((goal-source.grid)/bar).rounded()*bar)
            // Planning begins one beat before the phrase, leaving scheduling
            // margin without touching a speaker at this position.
            let cue=point-max(unit,0.85*speed)
            if cue>now+5*speed && cue<limit && (source.map?.density(at:point) ?? 1)>0.20 {cues.append(cue)}
        }
        return cues
    }
}

extension Booth {
    var upcoming:PickCue? {
        let i=programSide
        guard let cue=loadedCue,assist,!performingSet,!hasLater,!isBusy,
              decks[i].running,cue.fits(decks[i],decks[1-i],style) else{return nil}
        return cue
    }
    /// Same value request as the preview. Pre-render while both decks are
    /// still free and submit a single host-timed handoff on the audio thread.
    func queueSuggestion(_ cue:PickCue) {
        let i=programSide,a=decks[i],b=decks[1-i]
        guard upcoming==cue,canQueue,allowAssist(to:1-i,route:.move(style)),ready() else{return}
        let live=SongSide(a),idle=SongSide(b),match=DeckMatch(a,b)
        var source=live,target=idle
        source.position=cue.at
        let album=cue.album?.plan(a,b)
        if cue.album != nil && (album==nil || album?.kind != style) {
            message="That break is no longer available • choose Mix Now";return
        }
        if match.synced && ![1,2,25].contains(style) {target.speed=match.rate;target.locked=true;target.shift=match.shift}
        let request=EditRequest(source:source,incoming:target,style:style,match:match,
            entries:CueLibrary.shared.hints(b.track),wordsA:transcripts[a.track.index] ?? [],
            wordsB:transcripts[b.track.index] ?? [],customStems:customStems)
        let routine=pairRoutine,kind=style
        laterToken &+= 1
        let token=laterToken
        stopListen();searchingLater=true;message="Preparing the suggested phrase"
        work.async { [weak self] in
            var req=request
            let plan:QueuedMix? = {
                let edit:Edit?,start:Double,exit:Double
                if renderedMove(kind) {
                    let found:Edit?
                    if let album {found=album}
                    else if let routine {found=routine.make(req.source,req.incoming,limit:req.incoming.length)}
                    else {found=req.plan()}
                    guard let e=found,e.kind==kind else{return nil}
                    edit=e;start=e.start;exit=start+e.beats*live.beat
                }else{
                    edit=nil
                    start=req.deskStart()
                    exit=start+DeskMotion.length(kind,pulse:live.beat/live.speed)*live.speed
                    if exit>=live.length {return nil}
                }
                let loop=edit.flatMap{$0.isLoopExchange ? LoopSignal($0):nil}
                let clip=edit.flatMap{$0.onDeck ? nil:try? $0.render()}
                if let e=edit,(e.isLoopExchange && loop==nil) || (!e.onDeck && clip==nil) {return nil}
                return QueuedMix(from:i,choice:kind,kind:kind,source:live,target:idle,start:start,
                    ending:Ending(beat:live.beat,at:exit,reason:"Suggested phrase"),edit:edit,loop:loop,clip:clip,
                    hold:.blocked("PICK CUE"))
            }()
            DispatchQueue.main.async { [weak self] in
                guard let self,self.laterToken==token else{return}
                self.searchingLater=false
                guard let plan,self.stillQueued(plan),plan.start>self.decks[i].position+0.12*live.speed else{
                    self.message="Cue unavailable • choose Mix Now";return
                }
                self.later=plan;self.message="Armed • "+timeString(plan.start);self.driveLater()
            }
        }
    }
}
extension EditRequest {
    func deskStart()->Double {
        let step=source.beat*(style==0 || style>=10 ? 4:1)
        let earliest=source.position+0.10*source.speed
        let base=source.known ? source.grid+ceil((earliest-source.grid)/step)*step:earliest
        return VocalPhrases(source,wordsA).desk(style,from:source.position,speed:source.speed,proposed:base)
    }
}
