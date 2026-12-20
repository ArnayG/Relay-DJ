import AVFoundation

// A timer independent of AppKit drives both mixer strips against the same
// host clock used to schedule the second player. The main thread only reads
// back the last applied frame for the hardware views and iPad.
final class LiveExchange {
    let edit:Edit,to:Int,curve:ExchangeCurve
    private let host:UInt64,output:MixerOutput,readyIn:Double
    private let control=DispatchQueue(label:"local.booth.crossfade",qos:.userInteractive)
    private let prepareAt=mach_absolute_time()
    private var last:MixerFrame
    private var timer:DispatchSourceTimer?
    var duration:Double {edit.overlap}
    init(_ edit:Edit,decks:[Deck],to:Int,from:Double,host:UInt64) {
        self.edit=edit;self.to=to;self.host=host
        let a=decks[1-to],b=decks[to]
        var plan=ExchangeCurve(edit,from:abs(Double(1-to)-from))
        // Capture at arm time. A rehearsal may have happened with a
        // different trim, fader position or EQ on either side.
        plan.outgoing=MixerFrame.Knobs(a.knobs);plan.incoming=MixerFrame.Knobs(b.knobs)
        plan.levelA=a.volume;plan.levelB=b.volume
        curve=plan
        output=MixerOutput(a,b,insert:edit.isLoopExchange ? a.insert:nil)
        let now=mach_absolute_time()
        readyIn=host>now ? min(0.94,AVAudioTime.seconds(forHostTime:host-now)*0.86):0
        last=plan.frame(0)
        last.into=plan.incoming
        last.inLevel=plan.levelB
        output.apply(last)
        let timer=DispatchSource.makeTimerSource(flags:.strict,queue:control)
        self.timer=timer
        timer.schedule(deadline:.now(),
                       repeating:.milliseconds(5),leeway:.milliseconds(1))
        timer.setEventHandler { [weak self] in self?.advance() }
        timer.resume()
    }
    private var delay:Double {
        let now=mach_absolute_time()
        return now<host ? AVAudioTime.seconds(forHostTime:host-now):-AVAudioTime.seconds(forHostTime:now-host)
    }
    private func advance(){
        guard timer != nil else{return}
        let remaining=delay,t=clamp(-remaining/duration)
        var frame=curve.frame(t)
        if remaining>0,readyIn>0 {
            let time=host>mach_absolute_time() ? min(readyIn,max(0,AVAudioTime.seconds(forHostTime:mach_absolute_time()-prepareAt))):readyIn
            let u=clamp(time/readyIn),p=u*u*(3-2*u)
            frame.into=curve.incoming+(frame.into-curve.incoming)*p
            frame.inLevel=curve.levelB+(frame.inLevel-curve.levelB)*p
        }
        last=frame;output.apply(last)
        if t>=1 {timer?.cancel();timer=nil}
    }
    func read(stop:Bool=false,complete:Bool=false)->MixerFrame {
        control.sync {
            if stop {timer?.cancel();timer=nil}
            if complete {last=curve.frame(1);output.apply(last)}
            return last
        }
    }
    deinit {timer?.cancel()}
}

extension Booth {
    @discardableResult func armExchange(_ edit:Edit,to:Int,banks:LoopSignal?=nil)->Bool {
        let a=decks[1-to],b=decks[to]
        guard allowAssist(to:to,route:.move(edit.kind)) else{return false}
        if splitMove(edit.kind) {
            guard a.stems.ready,b.stems.ready else{message="Prepare stems on both decks first";return false}
        }
        guard checkSelectedPart(to,at:edit.hit) else{return false}
        let loops=banks ?? LoopSignal(edit)
        if edit.isLoopExchange && loops==nil {message="Missing loop audio • prepare the library";return false}
        let entry=loops?.startB ?? (edit.hit-edit.beats*edit.b.beat)
        let now=mach_absolute_time()
        let pos=a.beatAtHost(now).map{a.grid+$0*a.beat} ?? a.position
        let delay=(edit.start-pos)/edit.a.speed
        guard a.running,!b.running,a.buffer===edit.a.pcm,b.buffer===edit.b.pcm,
              edit.onDeck,entry >= -0.0001,delay>0.055,
              abs(edit.a.beat/edit.a.speed-edit.b.beat/edit.b.speed)<0.002 else {
            message="Needs matching grids and room before the downbeat";return false
        }
        let original=(b.position,b.speed.rate,b.speed.shift,b.keyLock)
        let host=now+AVAudioTime.hostTime(forSeconds:delay)
        strips=decks.map(Strip.init)
        var sounding=edit
        sounding.loopVocalMask=loops?.vocalMask
        let mix=LiveExchange(sounding,decks:decks,to:to,from:cross,host:host)
        exchange=mix
        publish(mix,mix.read())
        phaseLock=LivePhaseLock(to:to,host:host,original:original)
        armMatch(to,rate:edit.b.speed,shift:edit.b.shift,locked:edit.b.locked,delay:delay)
        if let loops {
            guard b.launchLoopLead(edit,signal:loops,host:host) else{
                releaseExchange();abortMatch();restoreDesk();return false
            }
            a.launchLoopReturn(edit,signal:loops,host:host)
        }else{b.seek(entry,play:true,at:AVAudioTime(hostTime:host))}
        auto=(clock+delay,edit.overlap,cross,to,edit.kind)
        message=edit.bassMatch?.description ?? ("\(edit.bars) bars • lows change at "+timeString(edit.hit-edit.beats*edit.b.beat/2))
        return true
    }
    private func publish(_ mix:LiveExchange,_ frame:MixerFrame) {
        frame.write(to:decks,destination:mix.to)
        cross=mix.to==1 ? frame.x:1-frame.x
    }
    func tickExchange(_ mix:LiveExchange) {
        guard let a=auto else{return}
        if clock>=a.at {finishMatch();followLivePhase()}
        let ended=clock>=a.at+a.len
        publish(mix,mix.read(stop:ended,complete:ended))
        guard ended else{return}
        let out=decks[1-mix.to],into=decks[mix.to]
        if chosen && fullAuto==nil && !CommandLine.arguments.contains("--check") {advisor.learn(out,into,style:a.kind)}
        out.seek(out.cue,play:false);into.mixLoop=nil
        exchange=nil;releaseLivePhase();active=mix.to;auto=nil;cross=Double(active)
        restoreDesk();chosenPair=nil;lastHeard=nil
        if performingSet {setArrived(setIndex+1);return}
        recommend();rank();message="Completed "+mix.edit.label
    }
    func releaseExchange(){
        guard let mix=exchange else{return}
        publish(mix,mix.read(stop:true));exchange=nil
        if let lock=phaseLock,mach_absolute_time()<lock.host {
            // Cancel before the first beat restores the exact quiet-deck cue.
            let a=decks[1-mix.to]
            if splitMove(mix.edit.kind) {for d in decks {d.stems.set(StemRack.all)}}
            a.insert.stop();a.insert.volume=0;a.mixLoop=nil
            releaseLivePhase(cancelled:true)
            return
        }
        // Mid-blend takeover must not reopen a killed bassline or snap
        // faders to unity. Hand off both sounding channels as they are.
        finishMatch();releaseLivePhase()
        if mix.edit.isLoopExchange {
            // Freeze both musical loops if a fader is grabbed mid-trade.
            for deck in decks {
                guard let bank=deck.mixLoop else{continue}
                let now=deck.position
                deck.loopStart=bank.point;deck.customLoop=bank.period
                deck.seek(now,play:true)
            }
        }
        active=audibleSide;strips=[]
        message="Manual handoff • both channels live"
    }
}

// The rehearsal engine plays the prepared stereo render. Display the exact
// curve that produced it without changing the DJ's live dials or deck gains.
struct PreviewMix {
    let curve:ExchangeCurve,to:Int,duration:Double
    struct Snapshot {
        let frame:MixerFrame,to:Int
        func knobs(_ i:Int)->MixerFrame.Knobs {i==to ? frame.into:frame.out}
        func level(_ i:Int)->Double {i==to ? frame.inLevel:frame.outLevel}
        var cross:Double {to==1 ? frame.x:1-frame.x}
    }
    func sample(_ elapsed:Double)->Snapshot {Snapshot(frame:curve.frame(elapsed/max(0.01,duration)),to:to)}
}
