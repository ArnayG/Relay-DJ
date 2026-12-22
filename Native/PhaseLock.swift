import AVFoundation

// Only holds the quiet, incoming deck during a live handoff. Rendered clips
// already share a single timeline, so correcting their two player clocks
// against each other would introduce phase error.
struct LivePhaseLock {
    let to:Int,host:UInt64
    let original:(position:Double,rate:Float,shift:Int,locked:Bool)?
    var follow=true
    var error=0.0,updates=0
    var lastTime=0.0

    // Positive shortest-path error means B lags A. Low-pass block jitter
    // and limit acceleration so neither a timer stall nor an errant phase
    // measurement can turn a small correction into an audible pitch jump.
    mutating func correction(_ measured:Double,at now:Double)->Float {
        let dt=clamp(now-lastTime,0,0.075)
        lastTime=now
        guard abs(measured)<0.20 else{error=0;return 1}
        updates+=1
        error+=(measured-error)*(1-exp(-dt/0.105))
        let target=abs(error)<0.010 ? 0:clamp(error*0.44,-0.018,0.018)
        trim+=clamp(target-trim,-0.095*dt,0.095*dt)
        return Float(1+trim)
    }
    private(set) var trim=0.0
}

extension Deck {
    // A position and its host timestamp must come from the same render
    // quantum. Downstream time stretch can pull different blocks on A and B.
    func beatAtHost(_ host:UInt64)->Double? {
        guard running,track.bpm>0,loopStart==nil,edit==nil else{return nil}
        let t=stems.clock
        guard t.host != 0 else{return nil}
        let delta=host>=t.host ? AVAudioTime.seconds(forHostTime:host-t.host)
                               : -AVAudioTime.seconds(forHostTime:t.host-host)
        guard abs(delta)<0.12 else{return nil}
        let pos=start+t.elapsed+delta*Double(speed.effectiveRate)
        return (pos-grid)/beat
    }
}

extension Booth {
    /// Use the same host clock for the first sample and fader. Echo and
    /// Cut still run at B's own speed. A timer redraw can be a whole frame
    /// late on a busy projector and must not decide when B starts playing.
    func armDesk(_ timing:DeskTiming,to i:Int,match:DeckMatch)->Double? {
        let a=decks[1-i],b=decks[i]
        guard !b.running,a.loopStart==nil,b.loopStart==nil else{return nil}
        var next=SongSide(b)
        if timing.synced,match.synced {next.speed=match.rate}
        guard timing.synced==(match.synced && DeskTiming.lead(style)>0),
              timing.fits(SongSide(a),next,style:style) else{
            message="The beat grid changed • choose a new mix";return nil
        }
        guard checkSelectedPart(i,at:timing.until) else{return nil}
        let current=mach_absolute_time()
        let pos=a.beatAtHost(current).map{a.grid+$0*a.beat} ?? a.position
        let wait=(timing.start-pos)/timing.speedA
        guard wait>=0.04 else{message="That cue passed • choose the next phrase";return nil}
        let host=current+AVAudioTime.hostTime(forSeconds:wait)
        let original=(b.position,b.speed.rate,b.speed.shift,b.keyLock)
        phaseLock=LivePhaseLock(to:i,host:host,original:original,follow:timing.synced)
        if timing.synced {
            armMatch(i,rate:match.rate,shift:match.shift,locked:true,delay:wait)
        }
        b.seek(timing.entry,play:true,at:AVAudioTime(hostTime:host))
        let now=mach_absolute_time()
        return now<host ? AVAudioTime.seconds(forHostTime:host-now):0
    }

    func armLivePhase(to i:Int,match:DeckMatch,delay:Double,room:Double,fixed:Bool=false)->Double? {
        let a=decks[1-i],b=decks[i]
        guard match.synced,jog==nil,a.loopStart==nil,b.loopStart==nil else{return delay}
        let lead=(style==10 || style==14) ? 8:4
        let phrase=entryForMix(i,lead:lead).map{$0-Double(lead)*b.beat}
        let now=mach_absolute_time()
        if b.running {
            // Never relocate or abruptly retune an audible deck.
            if abs(Double(b.speed.rate)/match.rate-1)<0.003 {
                phaseLock=LivePhaseLock(to:i,host:now,original:nil)
            }
            return delay
        }
        let pulse=a.beat/Double(a.speed.rate)
        let beats=a.beatAtHost(now) ?? ((a.position-a.grid)/a.beat)
        // Leave time to queue at least one hardware block. If a downbeat
        // is too close to schedule, take the next bar when possible.
        let downbeat=4*(floor(beats/4)+1)
        var wait=fixed ? delay:(downbeat-beats)*pulse
        if wait<0.085 && wait+4*pulse<=room {wait+=4*pulse}
        guard wait>=0.04,wait<=room else{return delay}
        let original=(b.position,b.speed.rate,b.speed.shift,b.keyLock)
        let relative=((phrase ?? b.position)-b.grid)/b.beat
        let start=b.grid+max(0,relative.rounded())*b.beat
        guard start<b.duration else{return delay}
        guard checkSelectedPart(i,at:start+Double(lead*2)*b.beat) else{return nil}
        let host=now+AVAudioTime.hostTime(forSeconds:wait)
        phaseLock=LivePhaseLock(to:i,host:host,original:original)
        armMatch(i,rate:match.rate,shift:match.shift,locked:true,delay:wait)
        b.seek(start,play:true,at:AVAudioTime(hostTime:host))
        return wait
    }

    func followLivePhase(){
        guard var lock=phaseLock,lock.follow else{return}
        let host=mach_absolute_time(),a=decks[1-lock.to],b=decks[lock.to]
        guard host>lock.host,AVAudioTime.seconds(forHostTime:host-lock.host)>0.12,
              jog==nil,manual[lock.to].bendBase==nil,manual[1-lock.to].bendBase==nil,
              let lead=a.beatAtHost(host),let following=b.beatAtHost(host) else{
            b.speed.phaseTrim=1;return
        }
        b.speed.phaseTrim=lock.correction(beatCorrection(following,lead),at:clock)
        phaseLock=lock
    }

    func releaseLivePhase(cancelled:Bool=false){
        guard let lock=phaseLock else{return}
        phaseLock=nil
        let b=decks[lock.to]
        b.speed.phaseTrim=1
        if cancelled,let original=lock.original,mach_absolute_time()<lock.host {
            b.seek(original.position,play:false)
            b.keyLock=original.locked;b.speed.shift=original.shift;b.speed.rate=original.rate
        }
    }
}
