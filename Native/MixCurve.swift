import AVFoundation

// The manual dials, live automation and the offline Listen button all drive
// these four Core Audio bands. Values use signed knob travel, -1 through 1.
enum MixerEQ {
    static func setup(_ unit:AVAudioUnitEQ) {
        for (i,band) in unit.bands.enumerated() {
            band.filterType=[.highShelf,.parametric,.lowShelf,.lowPass][i]
            band.frequency=[6500,1100,180,19000][i]
            band.bandwidth=1.5;band.bypass=i==3
        }
    }
    static func gainDB(_ value:Double)->Double {value*(value<0 ? 26:9)}
    static func frequency(_ v:Double)->Double {v>0 ? 30*pow(160,v):19000*pow(120,v)}
    // Switching a sounding high-pass directly to bypass drops its phase
    // history. Even below 35 Hz this made a two-channel pop on a kick.
    // For automatic sweeps that start and finish at centre, ease a shelf
    // to zero dB instead. Leave the DJ's manual pass filters intact.
    static func sweep(_ band:AVAudioUnitEQFilterParameters,_ v:Double) {
        if v==0 {
            if !band.bypass {band.gain=0}
            return
        }
        let type:AVAudioUnitEQFilterType=v>0 ? .lowShelf:.highShelf
        let depth=min(32,70*abs(v))
        let scale=exp2(max(0,depth-6)/36)
        let hz=frequency(v)*(v>0 ? 1/scale:scale)
        if band.filterType != type {band.filterType=type}
        band.frequency=Float(clamp(hz,20,20000))
        band.gain=Float(-depth)
        if band.bypass {band.bypass=false}
    }
    static func apply(_ band:AVAudioUnitEQFilterParameters,_ index:Int,_ v:Double) {
        if index<3 {
            band.gain=Float(gainDB(v))
        }else if abs(v)<0.025 {
            if !band.bypass {band.bypass=true}
        }else{
            let mode:AVAudioUnitEQFilterType=v>0 ? .highPass:.lowPass
            if mode != band.filterType {band.filterType=mode}
            band.frequency=Float(frequency(v))
            if band.bypass {band.bypass=false}
        }
    }
}

func liveExchange(_ kind:Int)->Bool {splitMove(kind) || [3,17,20,21,22,23].contains(kind)}

struct MixerFrame {
    typealias Knobs=SIMD4<Double>
    var x:Double
    var out:Knobs,into:Knobs
    var outLevel:Double,inLevel:Double
    var loopAmount=0.0
    var lanes:StemBlend?
    // Estimated incoming power by band for the stage only. Keep this out
    // of the audio timer. Low, singer/mids, kit/highs and an availability flag.
    var pictureMix:SIMD4<Float> {
        let a=cos(clamp(x)*Double.pi/2)*outLevel,b=sin(clamp(x)*Double.pi/2)*inLevel
        func share(_ dial:Int,_ lane:Int)->Float {
            let first=a*(lanes?.out[lane] ?? 1)*pow(10,MixerEQ.gainDB(out[dial])/20)
            let second=b*(lanes?.into[lane] ?? 1)*pow(10,MixerEQ.gainDB(into[dial])/20)
            let sum=first*first+second*second
            return Float(sum>0.0001 ? clamp(second*second/sum):clamp(x))
        }
        return SIMD4(share(2,2),share(1,0),share(0,1),1)
    }
    func write(to decks:[Deck],destination:Int) {
        for i in 0...1 {
            let values=i==destination ? into:out
            for k in 0...3 {decks[i].knobs[k]=values[k]}
            decks[i].volume=i==destination ? inLevel:outLevel
            if let lanes {decks[i].stems.reflect(i==destination ? lanes.into:lanes.out,lanes.gain)}
        }
    }
}

// x is the position from the outgoing deck toward the incoming deck.
// Shape the lead, air and low-end handoffs independently. Every move keeps
// its beat grid even when the user chooses a longer musical phrase.
struct ExchangeCurve {
    typealias Knobs=MixerFrame.Knobs
    let kind:Int,beats:Double
    var outgoing=Knobs.zero,incoming=Knobs.zero
    var levelA=1.0,levelB=1.0
    var from=0.0
    var bassMatch:BassMatch?
    var phrasing:StemPhrasing
    private var voices=0.0,sharedBass=0.0,kickConflict=0.0
    private var reply:BassReply?

    // A two-beat hole can happen before or after the vocal handoff.
    // Let the opposite channel play a bass answer only when the cached
    // beat envelopes actually have weight there. No source seek, PCM
    // scan or vocal cue change is required to do this on the live desk.
    private struct BassReply {
        let start,end:Double
        let pickup:Bool
        init?(_ edit:Edit) {
            guard [3,17,23].contains(edit.kind),edit.beats>=16,
                  let a=edit.a.map,let b=edit.b.map else{return nil}
            let count=Int(edit.beats),mid=count/2
            if let gap=BassPickup(edit.a,start:edit.start,beats:count),
               gap.hasDownbeat(edit.b,at:edit.hit-Double(count-gap.start)*edit.b.beat) {
                start=Double(gap.start);end=Double(gap.end);pickup=true;return
            }
            pickup=false
            func body(_ map:PhraseMap,_ at:Double)->Double {
                0.58*map.bass(at:at,beats:2)+0.42*map.density(at:at,beats:2)
            }
            var best=0.0,beat=0
            for i in 2..<(count-3) where i+2<=mid || i>=mid+1 {
                let x=body(a,edit.start+Double(i)*edit.a.beat)
                let y=body(b,edit.hit+Double(i-count)*edit.b.beat)
                let (empty,full)=i<mid ? (x,y):(y,x)
                guard empty<0.43,full>=0.62,full-empty>0.24 else{continue}
                let score=(0.52-empty)*min(1,full)
                if score>best {best=score;beat=i}
            }
            guard best>0 else{return nil}
            start=Double(beat);end=Double(beat+2)
        }
    }
    init(kind:Int,beats:Double){self.kind=kind;self.beats=beats;phrasing=StemPhrasing(kind)}
    init(_ edit:Edit,from:Double=0) {
        self.init(kind:edit.kind,beats:edit.beats)
        bassMatch=edit.bassMatch
        reply=BassReply(edit)
        if splitMove(kind) {phrasing=StemPhrasing(edit)}
        if [3,17,20,23].contains(kind) {
            // Cached activity and bar envelopes only. Neither disk access nor
            // a PCM scan belongs in the live arm path or the 5 ms timer.
            let a=edit.a,b=edit.b
            let at=EnvelopeTiming.voiceOut(kind,beats:beats)
            let first=edit.start+at*a.beat,second=edit.hit+(at-beats)*b.beat
            let u=a.stem?.voiced(first-a.beat*2,first+a.beat*2) ?? 0
            let v=b.stem?.voiced(second-b.beat*2,second+b.beat*2) ?? 0
            voices=clamp(0.65*max(u,v)+0.85*min(u,v))
            let old=a.map?.bass(at:edit.start+(beats/2-2)*a.beat,beats:4) ?? 0
            let next=b.map?.bass(at:edit.hit-(beats/2+2)*b.beat,beats:4) ?? 0
            sharedBass=clamp(min(old,next))
            // The last old kick and the arriving kick determine how long
            // the subs can safely share space. Read cached envelopes once.
            kickConflict=sharedBass
            if kind==3,let left=a.bassMap,let right=b.bassMap {
                let x=edit.start+(beats/2-1)*a.beat,y=edit.hit-beats/2*b.beat
                var oldKick=0.0,newKick=0.0
                for n in 0..<4 {
                    let u=Double(n)/12
                    oldKick=max(oldKick,left.sample(x+u*a.beat).kick)
                    newKick=max(newKick,right.sample(y+u*b.beat).kick)
                }
                kickConflict=clamp(0.42*sharedBass+0.58*min(oldKick,newKick))
            }
        }
        outgoing=edit.a.knobs;incoming=edit.b.knobs
        levelA=edit.a.level;levelB=edit.b.level
        self.from=from
    }
    func frame(_ fraction:Double)->MixerFrame {
        let t=clamp(fraction),z=t*beats,mid=beats/2
        @inline(__always) func rise(_ left:Double,_ right:Double)->Double {
            let u=clamp((z-left)/(right-left))
            return u*u*(3-2*u)
        }
        if splitMove(kind) {
            let blend=StemBlend(kind,beats,t,phrasing,from:from)
            // A little space for the incoming line. The separated parts
            // already handle the bass and vocals, so avoid a second EQ kill.
            let layer=rise(0,mid-1)*(1-rise(mid,beats*0.82))
            let tail=rise(mid,beats*0.67)*(1-rise(beats*0.73,beats))
            let lead=(1-rise(0,mid))
            var a=outgoing,b=incoming
            a.x-=0.08*layer*(1+a.x)
            a.y-=(kind==33 ? 0.12:0.035)*layer*(1+a.y)
            a.w+=0.27*tail*(1-a.w)
            b.x-=(kind==35 ? 0.07:0.13)*lead*(1+b.x)
            return MixerFrame(x:blend.x,out:a,into:b,outLevel:levelA,inLevel:levelB,lanes:blend)
        }
        let first=rise(0,mid-0.5),second=rise(mid+0.1,beats*0.87)
        let swap=rise(mid-0.56,mid-0.025)
        var x=0.27*first+0.46*swap+0.27*second
        var highs=rise(0,mid*1.3),mids=rise(mid-1.2,mid+1.2),lows=swap
        var filterA=0.42*rise(mid,mid+1.65)
        var filterB=0.39*(1-rise(mid-2.15,mid-0.75))
        var gainA=1.0,gainB=1.0
        var lowCut=1.0
        switch kind {
        case 3,23:
            // A bass swap layers the hats, makes room for B over several
            // beats, then gives B the kick *before* its attack. A long blend
            // spreads the same handoff over bars unless the kicks conflict.
            let long=kind==23
            let air=rise(0,beats*0.36)
            let retire=rise(beats*0.54,beats*0.88)
            x=0.30*air+0.40*rise(beats*0.19,beats*0.81)+0.30*retire
            highs=0.55*air+0.45*rise(beats*0.34,beats*0.82)
            let span=long ? min(8,beats*0.21):min(6,beats*0.205)
            if long {
                let focus=0.08+0.58*sharedBass
                lows=(1-focus)*rise(mid-span,mid+span)+focus*swap
            }else{
                // A gradual setup is audible for at least three beats.
                // Two hard kicks require a tighter final handoff. Sparse
                // basslines trade across most of the bar. Finish just
                // before B's downbeat, so the incoming attack stays intact.
                let prepare=0.36-0.18*kickConflict
                let tail=min(span*0.84,2.68-1.72*kickConflict)
                lows=prepare*rise(mid-span,mid-0.48)+(1-prepare)*rise(mid-tail,mid-0.035)
            }
            // Busy sung sections get a concise handoff. Instrumentals can
            // trade harmony more gradually without masking a lyric.
            let width=0.48+(1-voices)*beats*(long ? 0.225:0.155)
            mids=rise(mid-width,mid+width)
            filterB=0.36*(1-rise(0.08*beats,mid-span))
            filterA=0.47*rise(mid+span*0.68,beats*0.84)
        case 16 where bassMatch != nil && beats >= 32:
            // 1–2: let A state the unbent motif twice. 3–4: answer with B's
            // hats in two-bar phrases. 5–6: let the isolated pitch glide
            // settle, then give B the whole kick on the seventh downbeat.
            // 7–8: open the new groove and release its loop into the record.
            let air=rise(5.5,12), reply=rise(12,18), carry=rise(18,22.5), resolve=rise(23,29.1)
            let breathe=rise(8,11)*(1-rise(19,22))*0.5*(1-cos(z*pi/2))
            x=0.19*air+0.16*reply+0.22*carry+0.43*resolve
            highs=0.43*air+0.26*reply+0.31*rise(18,26)+0.10*breathe
            mids=0.14*reply+0.56*rise(17.5,22.5)+0.30*rise(22.5,27)
            lows=0.14*rise(19.25,22.25)+0.86*rise(22.75,23.95)
            filterB=0.40*(1-rise(10.5,19.5))+0.045*breathe
            filterA=0.48*rise(24.0,28.25)
        case 16 where bassMatch != nil:
            // Preserve the capture and the measured pitch bend. B answers
            // with tops, then receives the kick on beat 13 of the four bars.
            let tops=rise(0.20*beats,0.65*beats)
            let fade=rise(0.48*beats,0.935*beats)
            x=0.29*tops+0.71*fade
            highs=0.54*tops+0.46*fade
            mids=rise(0.54*beats,0.855*beats)
            lows=0.18*rise(0.60*beats,0.71*beats)+0.82*rise(0.71*beats,0.749*beats)
            filterA=0.46*rise(0.75*beats,0.89*beats)
            filterB=0.39*(1-rise(0.36*beats,0.59*beats))
        case 16:
            let hats=rise(1.8,3.30)
            x=0.29*hats+0.26*swap+0.24*rise(3.68,4.78)+0.21*rise(4.35,7.25)
            highs=0.52*hats+0.48*rise(3.4,6.2)
            mids=rise(3.55,4.65)
            filterA=0.45*rise(4.04,6.0)
            filterB=0.42*(1-rise(2.8,3.32))
            gainA=1-0.22*rise(5.25,7.6)
            gainB=0.80+0.20*hats
        case 17:
            // B's hats carry the early movement. Leave only a short window
            // for a second voice when both isolated leads are active.
            let hats=rise(0,mid*0.60),width=0.32+(1-voices)*0.48
            x=0.36*hats+0.29*rise(mid-1.2,mid+0.66)+0.35*second
            mids=rise(mid-width,mid+width)
            highs=0.52*hats+0.48*rise(mid*0.62,mid+1.2)
            filterB=0.56*(1-rise(mid-2.4,mid-0.66))
        case 20:
            // The old lead stays in front for another bar after B's kick
            // takes over. A simultaneous full fader sweep would bury it.
            let impact=rise(mid-0.58,mid-0.02)
            let tail=rise(beats*0.695,beats*0.93)
            let turn=EnvelopeTiming.voiceOut(kind,beats:beats)
            let width=0.47+(1-voices)*1.11
            x=0.20*first+0.27*impact+0.53*tail
            mids=rise(turn-width,turn+width)
            highs=0.34*first+0.34*impact+0.32*tail
            filterA=0.39*rise(mid,mid+0.68)
        case 21: // Offbeat jabs tighten to eighths, with a clear pivot.
            let distance=abs(z-mid)
            let interval=distance>2 ? 1.0:0.5
            let phase=z.truncatingRemainder(dividingBy:interval)/interval
            let point=clamp(min((phase-0.39)/0.17,(0.98-phase)/0.17))
            let jab=point*point*(3-2*point)
            let amp=rise(0.28,1.04)*(1-rise(beats*0.73,beats*0.86))*clamp((distance-0.34)*4)
            let base=0.13*first+0.74*swap+0.13*second
            x=base+((z<mid ? 0.58:0.42)-base)*amp*jab
            // Avoid fading the same jab again in the high and mid EQ.
            highs=x;mids=x;lowCut=0.69
        case 22:
            // Short tension, then open the new channel before the transient.
            let pressure=rise(0,mid-0.11)
            filterA=0.57*pressure
            filterB = -0.58*(1-rise(mid-3.45,mid-0.49))
            x=0.30*pressure+0.52*swap+0.18*second
            mids=rise(mid-1.25,mid+0.35)
            highs=0.42*pressure+0.58*swap
        default:break
        }
        if let r=reply {
            let arm=rise(r.start-1.4,r.start-0.15)
            let on=rise(r.start-0.6,r.start-0.04)
            let off=rise(r.end-0.6,r.end-0.04)
            if r.start<mid {
                let amount=on*(r.end==mid ? 1:1-off)
                x=max(x,(r.pickup ? 0.50:0.45)*arm)
                lows+=(1-lows)*amount
                if r.pickup {
                    // Only B's low end answers under A. Keep its
                    // consonants out until the chosen vocal seam.
                    filterB = -0.82*(1-rise(mid-0.36,mid+0.14))
                    highs*=rise(mid-0.36,mid+0.55)
                    mids=rise(mid-0.30,mid+0.20)
                }else{filterB*=1-arm}
            } else {
                x=min(x,0.55+0.45*rise(r.end,r.end+1.4))
                lows*=1-on*(1-off)
                filterA*=rise(r.end-0.05,r.end+1.2)
            }
        }
        x=clamp(x)
        let shape=EnvelopeBands(position:x)
        let top=shape.pair(highs,limit:0.56,lift:0.68)
        let lead=shape.pair(mids,limit:0.81,lift:0.82)
        let bass=shape.pair(lows,limit:lowCut,lift:kind==3 ? 1.87:1.40)
        var a=Knobs(top.a,lead.a,bass.a,filterA)
        let b=Knobs(top.b,lead.b,bass.b,filterB)
        func adjust(_ base:Knobs,_ offsets:Knobs)->Knobs {
            var v=Knobs.zero
            for k in 0...3 {v[k]=EnvelopeBands.turn(base[k],offsets[k])}
            return v
        }
        // Close the outgoing channel before unwinding any of its EQ.
        // The same trajectory drives Core Audio, the booth, rehearsal and
        // the controller. Restore the DJ's starting values, including trims.
        let release=min(beats*(kind==16 ? 0.092:0.145),4.0)
        let silent=beats-release
        x+=(1-x)*rise(silent-release*0.80,silent)
        for k in 0...3 {
            let lag=[0.14,0.07,0.0,0.23][k]
            let end=[0.96,0.88,0.83,1.0][k]
            a[k]*=1-rise(silent+release*lag,silent+release*end)
        }
        gainA+=(1-gainA)*rise(silent,beats)
        return MixerFrame(x:from+(1-from)*x,out:adjust(outgoing,a),into:adjust(incoming,b),
                          outLevel:levelA*gainA,inLevel:levelB*gainB,loopAmount:kind==16 ? rise(Double(bassMatch?.period ?? 2)-0.09,Double(bassMatch?.period ?? 2)-0.03):0)
    }
}

// Only Core Audio controls are touched by the automation queue. The audio
// render thread never waits for UI drawing, disk I/O or deck snapshots.
final class MixerOutput {
    private let gainA:(Float)->Void,gainB:(Float)->Void,insert:AVAudioPlayerNode?
    private let aBands:[AVAudioUnitEQFilterParameters],bBands:[AVAudioUnitEQFilterParameters]
    private let glide:(Bool,Bool)
    private var previous:MixerFrame?
    private var masks:((StemBlend)->Void)?
    init(_ a:AVAudioPlayerNode,_ eqA:AVAudioUnitEQ,_ b:AVAudioPlayerNode,_ eqB:AVAudioUnitEQ,
         insert:AVAudioPlayerNode?=nil,glide:(Bool,Bool)=(false,false)){
        self.glide=glide
        gainA={a.volume=$0};gainB={b.volume=$0};self.insert=insert;aBands=eqA.bands;bBands=eqB.bands
    }
    init(_ a:Deck,_ b:Deck,insert:AVAudioPlayerNode?=nil){
        glide=(a.knobs[3]==0,b.knobs[3]==0)
        let left=a.stems.trim,right=b.stems.trim
        let rackA=a.stems,rackB=b.stems
        masks={v in rackA.automate(v.out);rackB.automate(v.into)}
        gainA={left.value=$0};gainB={right.value=$0}
        self.insert=insert;aBands=a.eq.bands;bBands=b.eq.bands
    }
    func apply(_ frame:MixerFrame){
        for k in 0...3 {
            if previous?.out[k] != frame.out[k] {
                if k==3 && glide.0 {MixerEQ.sweep(aBands[k],frame.out[k])}
                else {MixerEQ.apply(aBands[k],k,frame.out[k])}
            }
            if previous?.into[k] != frame.into[k] {
                if k==3 && glide.1 {MixerEQ.sweep(bBands[k],frame.into[k])}
                else {MixerEQ.apply(bBands[k],k,frame.into[k])}
            }
        }
        let gain=frame.lanes?.gain ?? 1
        if let lanes=frame.lanes {masks?(lanes)}
        let left=Float(frame.outLevel*gain*cos(frame.x*pi/2))
        if let insert {
            gainA(left*Float(1-frame.loopAmount));insert.volume=left*Float(frame.loopAmount)
        }else{gainA(left)}
        gainB(Float(frame.inLevel*gain*sin(frame.x*pi/2)))
        previous=frame
    }
}
