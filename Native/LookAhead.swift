import AVFoundation

/// One source-time map for both overviews. Show the overlap before ARM,
/// then keep exactly the same endpoints as the queue changes state.
struct MixMark:Equatable {
    let start,stop,accent:Double
    let armed:Bool
    enum Pattern:Equatable {
        case pads([PitchFingering.Strike],Double)
        case sample(WordEcho.Tail)
        case answers(WordEcho,Double,Double)
    }
    var pattern:Pattern?
    init(start:Double,stop:Double,accent:Double,armed:Bool) {
        self.start=start;self.stop=max(start,stop)
        self.accent=clamp(accent,start,self.stop);self.armed=armed
    }
    init(_ move:DeskTiming,outgoing:Bool,armed:Bool) {
        self.init(start:outgoing ? move.start:move.entry,stop:outgoing ? move.end:move.until,
                  accent:outgoing ? move.release:move.entrance,armed:armed)
    }
    init(_ move:EditTiming,outgoing:Bool) {
        self.init(start:outgoing ? move.start:move.entry,stop:outgoing ? move.exit:move.hit,
                  accent:outgoing ? move.release:move.entrance,armed:false)
        if case .pads(let p)=move.part,outgoing {pattern = .pads(p.taps,move.beatA)}
        if case .echo(let e)=move.part {
            pattern=outgoing ? .sample(e.tail):.answers(e,move.beatB,move.rateB/move.rateA)
        }
    }
    // The fader overlap and the musical events are separate. Echo replies
    // occur after the handoff and a rest on the pads must stay empty.
    func gates(_ emit:(Double,Double,Int)->Void) {
        switch pattern {
        case .pads(let taps,let beat):
            for tap in taps {emit(start+tap.at*beat,tap.gate*beat,tap.pad)}
        case .sample(let tail):
            emit(tail.attack,tail.length,0)
            if let t=tail.pickup {emit(t,tail.length,0)}
        case .answers(let e,let beat,let scale):
            for tap in e.taps {emit(e.hit+tap*beat,e.tail.length*scale,0)}
        case nil:break
        }
    }
    var label:String {armed ? "MIX":"PLAN"}
}

extension Booth {
    func mixMark(_ side:Int)->MixMark? {
        if auto != nil,let scheduledMarks {return scheduledMarks[side]}
        if let q=later {
            let out=side==q.from
            if let f=q.desk {return MixMark(f,outgoing:out,armed:true)}
            if let e=q.edit {
                let start=out ? e.start:q.loop?.startB ?? e.incoming(at:0)
                var mark=MixMark(start:start,stop:out ? e.start+e.beats*e.a.beat:e.hit,
                                 accent:out ? e.voiceRelease:e.voiceEntry,armed:true)
                if out,let plan=e.pitchPlan {mark.pattern = .pads(plan.taps,e.a.beat)}
                if let echo=e.wordEcho {
                    mark.pattern=out ? .sample(echo.tail):.answers(echo,e.b.beat,e.b.speed/e.a.speed)
                }
                return mark
            }
            if out {return MixMark(start:q.start,stop:q.exitTime,accent:q.start,armed:true)}
            return nil
        }
        guard let cue=upcoming else{return nil}
        let out=side==programSide
        if let f=cue.desk {return MixMark(f,outgoing:out,armed:false)}
        if let e=cue.edit {return MixMark(e,outgoing:out)}
        if let named=cue.named {
            return out ? MixMark(start:named.start,stop:named.end,accent:named.outBeat,armed:false):
                MixMark(start:named.entry,stop:named.hit,accent:named.inBeat,armed:false)
        }
        return nil
    }
}

/// A recommendation owns one future *source* cue. Pausing or changing tempo
/// never turns the countdown into a wall-clock deadline. The actual edit
/// still has to qualify against both loaded recordings before it can run.
struct PickCue:Equatable {
    struct Named:Equatable {
        let start,end,entry,hit,outBeat,inBeat:Double
        func matches(_ edit:Edit)->Bool {
            abs(edit.start-start)<0.002 && abs(edit.hit-hit)<0.002 &&
            abs(edit.start+edit.beats*edit.a.beat-end)<0.002
        }
    }
    let from:String,to:String,at:Double,style:Int
    let tempo:Double,grid:Double,shift:Int,locked:Bool
    var album:AlbumRoute?
    var desk:DeskTiming?
    var edit:EditTiming?
    var named:Named?
    /// The moment used to start a search, the last safe click and the
    /// first sound are distinct. Count down to the sound and keep a row
    /// eligible until the equipment needs the handoff.
    var starts:Double {desk?.start ?? edit?.start ?? named?.start ?? at}
    var deadline:Double {
        if desk != nil {return starts-0.65*tempo}
        if edit != nil || named != nil {return starts-QueuedMix.scheduleLead*tempo}
        return at
    }
    var arrives:Double? {
        if let desk {return desk.end}
        if let edit {return edit.exit}
        return named?.end
    }
    var wordEcho:WordEcho? {
        if case .echo(let echo)=edit?.part {return echo}
        return nil
    }
    func matchesSource(_ a:Deck)->Bool {
        from==a.track.key && a.loopStart==nil && a.grid==grid &&
        Double(a.speed.rate)==tempo && a.speed.shift==shift && a.keyLock==locked && deadline>a.position &&
        (album==nil || (!a.stems.changed && a.track.bassMap?.stereoReady==true))
    }
    func fits(_ a:Deck,_ b:Deck,_ kind:Int)->Bool {
        guard matchesSource(a),to==b.track.key,style==kind,b.loopStart==nil,!b.running,
              !b.manualCue,abs(b.position-b.cue)<0.02 else{return false}
        if let desk,desk.gridB != b.grid || desk.beatB != b.beat ||
            (!desk.synced && abs(desk.speedB-Double(b.speed.rate))>0.000001) {return false}
        if let edit {
            if edit.originB != b.grid || edit.beatB != b.beat {return false}
            if case .pads(let pads)=edit.part,pads.phrase.part != LeadPhrase.Part.selected {return false}
        }
        return album==nil || album?.plan(a,b) != nil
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
                var desk:DeskTiming?
                if renderedMove(kind) {
                    let found:Edit?
                    if let album {found=album}
                    else if let routine {found=routine.make(req.source,req.incoming,limit:req.incoming.length)}
                    else if let exact=cue.edit {found=exact.resolve(req)}
                    else {found=req.plan()}
                    guard let e=found,e.kind==kind,cue.named?.matches(e) ?? true else{return nil}
                    edit=e;start=e.start;exit=start+e.beats*live.beat
                }else{
                    guard let placement=req.deskTiming(stored:cue.desk) else{return nil}
                    edit=nil;desk=placement
                    start=placement.start;exit=placement.end
                }
                let loop=edit.flatMap{$0.isLoopExchange ? LoopSignal($0):nil}
                let clip=edit.flatMap{$0.onDeck ? nil:try? $0.render()}
                if let e=edit,(e.isLoopExchange && loop==nil) || (!e.onDeck && clip==nil) {return nil}
                return QueuedMix(from:i,choice:kind,kind:kind,source:live,target:idle,start:start,
                    ending:Ending(beat:live.beat,at:exit,reason:"Suggested phrase"),edit:edit,loop:loop,clip:clip,
                    hold:.blocked("PICK CUE"),desk:desk,pinned:true)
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
