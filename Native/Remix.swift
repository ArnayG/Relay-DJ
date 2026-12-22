import AVFoundation

let moveNames=["Blend","Echo","Cut","Bass swap","Trade 4s","Roll","Fake drop","Brake","Rewind","Wordplay","EQ relay","Dub","Pulse","Fake out","Mid swap","Tunnel","Loop swap","Hat mix","Echo drop","Pivot loop",
               "Double drop","Fader cuts","Filter rise","Long blend","Spin out","Tempo ramp",
               "Echo freeze","Break fill","Vocal ride","Hook tease","Vocal echo","Vocal trade",
               "Drum relay","Hook reveal","Bass answer","Drum chase","Pitch Play"]
let moveSteps=[
    "Eight-beat fade","Echo on the beat","Cut on the beat",
    "Filter in → bass swap → peel away","A / B replies → layered drums → swap",
    "Loop → halve → reopen → wind down","Tease B → rewind → pause → impact",
    "Low-pass → tape stop → delay tail","Reverse swell → duck → release","Echo last word → matching word",
    "Trade lows → unmask mids → filter","High-pass → dub delay → takeover",
    "Alternating faders → bass swap","Tease → pull back → punch in",
    "Carve mids → swap bass → release","Filter tunnel → echo → open",
    "Match basslines → bend the loop → release","Blend hats → trade lows → open",
    "Echo last beat → land on the one","Loop old kit → new subdivision → trade kicks",
    "Stack two drops → split bass and lead","Crossfader jabs → double the cuts",
    "Hollow the build → open on impact","Layer tops → trade bass → trade lead",
    "Throw platter back → echo out","Isolate drums → change tempo → drop",
    "Freeze the last beat → stereo echoes","Trade drum pads → triplet fill → drop",
    "Keep the lead over new drums","Play the hook → pitch the reply → launch",
    "Lift last lyric → throw to delay","New vocal first → swap backing",
    "New drums → trade bass → release the old lead","Next hook over old chords → reveal the band",
    "Bassline answers → original groove → trade","Trade drum hits → eighth notes → full kit",
    "Sample A → hear B’s hook → answer on pads → land on B"
]

func renderedMove(_ n:Int)->Bool {(3...9).contains(n) || (16..<moveNames.count).contains(n)}
func editBars(_ kind:Int)->Int {
    switch kind {case 4,17,20,21,22,28,31,34,35,36:return 4;case 3,23,32,33:return 8;case 7,9,18,24,26:return 1;default:return 2}
}

func stemMove(_ n:Int)->Bool {(28...31).contains(n)}
func longOverlap(_ n:Int)->Bool {liveExchange(n) || [4,28,31].contains(n)}
func leadBeats(_ n:Int)->Int {longOverlap(n) ? editBars(n)*4:n==16 ? 2:0}

struct SongSide {
    let pcm:AVAudioPCMBuffer
    let beat,grid:Double
    var position:Double
    var speed:Double,shift=0,locked=false
    var preferredEntry:Double?
    // Freeze the target with the edit so changing the pad selector cannot
    // retune an armed handoff or alter the default of a saved print.
    var pitchPart=LeadPhrase.Part.selected
    var heardFrom=0.0
    var instrumentalOnly=false
    var musicalKey:String?
    var stem:VocalStem?
    var bassMap:BassMap?
    var knobs=MixerFrame.Knobs.zero,level=0.85
    var cents:Double {locked ? Double(shift)*100:1200*log2(speed)}
    let map:PhraseMap?
    let known:Bool
    var length:Double {Double(pcm.frameLength)/rate}
    init(_ buffer:AVAudioPCMBuffer,_ bpm:Double,_ phase:Double,_ cue:Double,_ phrases:PhraseMap?) {
        pcm=buffer;beat=bpm>0 ? 60/bpm:0.5;grid=phase;position=cue;speed=1;map=phrases;known=bpm>0
    }
    init(_ d:Deck){
        pcm=d.buffer;beat=d.beat;grid=d.grid;position=d.position
        heardFrom=max(0,d.running ? min(d.position,d.start):d.position)
        musicalKey=d.track.tags?.key
        stem=d.track.stem;bassMap=d.track.bassMap;knobs=MixerFrame.Knobs(d.knobs);level=d.volume
        speed=Double(d.speed.rate);locked=d.keyLock;shift=d.speed.shift;map=d.phrases;known=d.track.bpm>0
    }
}

// All edit points refer to source seconds. Rendered audio plays at the
// receiving deck's current rate and ends on an exact input sample.
struct Edit {
    let a,b:SongSide
    let kind:Int
    let start,hit,unit:Double
    let bars:Int
    var bassMatch:BassMatch?
    var loopVocalMask:LoopVocalMask?
    var singerTurn:Double?
    var routine:PairRoutine?
    var drumSource:DrumSource?
    var pitchPerformance:PitchPerformance?
    // A prepared choice freezes the exact attack and pad order even if the
    // performer changes the backing selector while this mix is armed.
    var pitchPlan:PitchFingering?
    var wordEcho:WordEcho?
    var tunak=false,holi=false
    var pivot:MetricPivot? {kind==19 ? MetricPivot(b.beat/unit):nil}
    var beats:Double {Double(bars*4)}
    var duration:Double {beats*unit+4*b.beat}
    var resumeFrame:Int {Int(((hit+4*b.beat)*rate).rounded())}
    var seconds:Double {duration/b.speed}
    var overlap:Double {beats*a.beat/a.speed}
    var lead:Double {longOverlap(kind) ? beats:kind==16 ? Double(bassMatch?.period ?? 2):0}
    var label:String {holi ? "Holi Break":tunak ? "Dhol pivot":wordEcho != nil ? "Word echo":(routine?.title ?? moveNames[kind])}
    // One B hot cue, with a second virtual pad tuned a fourth lower. Cue
    // starts are on A's grid. B's vocal still plays at its natural rate.
    @inline(__always) private func hookOffset(_ z:Double)->Double {
        if z<4.5 {return z-2}
        if z<5.47 {return (z-5)*0.7491535384383408}
        return z-5.5
    }
    func incoming(at t:Double)->Double {
        let before=t-beats*unit
        if holi {return hit+before}
        if kind==PitchArrange.style,before<0,let span=pitchPerformance?.span {
            let answer=before+Double(span)*unit
            if answer<0,let call=pitchPerformance?.call {return hit+max(0,t-call*unit)}
            return hit+max(0,answer)
        }
        if kind==29 && before<0 {
            let z=t/unit
            if (2..<4).contains(z) || (5..<6).contains(z) {return hit+max(0,hookOffset(z))*unit}
            return hit
        }
        if before<0,let drumSource,let pivot {
            let remaining=pivot.distance(min(16-pivot.start,-before/unit))
            return max(0,hit+drumSource.offset(remaining:remaining)*b.beat)
        }
        if before<0,let drumSource,let arc=TempoArc(unit/b.beat) {
            let remaining=arc.cycles-max(0,arc.phase(t/unit))
            return max(0,hit+drumSource.offset(remaining:remaining)*b.beat)
        }
        if kind==16 && before<0 {
            let period=Double(bassMatch?.period ?? 2)
            let base=hit>=period*b.beat ? hit-period*b.beat:hit
            return base+(t/unit).truncatingRemainder(dividingBy:period)*b.beat
        }
        return before<0 ? max(0,hit+max(-lead,before/unit)*b.beat):hit+before
    }
    init?(prepared a:SongSide,next b:SongSide,style:Int,exit:Double,hit:Double,bars overrideBars:Int?=nil){
        guard renderedMove(style) else{return nil}
        self.a=a;self.b=b;kind=style;self.hit=hit;unit=a.beat/a.speed*b.speed
        bars=overrideBars ?? ((style==25 || style==19) && DrumBridge.available(a,b) ? TempoArc.bars:editBars(style))
        start=exit-Double(bars*4)*a.beat
        guard start >= -0.00001,exit<=a.length,hit>=0,hit+4*b.beat<b.length-0.01,
              !longOverlap(style) || (hit+0.0001>=Double(bars*4)*b.beat && a.known && b.known && abs(b.beat/unit-1)<0.002) else{return nil}
    }
    init?(_ a:SongSide,_ b:SongSide,kind:Int,manualCue:Bool=false,quick:Bool=false,wordTimes:(Double,Double)?=nil) {
        guard renderedMove(kind) else{return nil}
        self.a=a;self.b=b;self.kind=kind
        let pulse=a.beat/a.speed
        unit=pulse*b.speed
        let together=longOverlap(kind)
        if together && (!a.known || !b.known || abs(b.beat/unit-1)>0.002){return nil}
        if kind==PitchArrange.style {
            let first=a.position+0.85*a.speed
            let bar=4*a.beat
            let downbeat=a.grid+ceil((first-a.grid)/bar)*bar
            bars=downbeat+16*a.beat<=a.length-0.05 ? 4:2
        } else {
            bars=(kind==25 || kind==19) && DrumBridge.available(a,b) && a.length-a.position>19*a.beat+0.7*a.speed ? TempoArc.bars:editBars(kind)
        }
        let ahead=Double(bars*4)*a.beat
        let earliest=a.position+(kind==PitchArrange.style ? 0.85:0.65)*a.speed
        if kind==9 {
            guard let pair=wordTimes,pair.0-ahead>=earliest,pair.0<a.length,pair.1>=0,pair.1+4*b.beat+0.15<b.length else{return nil}
            start=pair.0-ahead;hit=pair.1;return
        }
        let quant=a.known ? a.beat*4:a.beat
        let next=a.grid+ceil((earliest-a.grid)/quant)*quant
        let end=a.length-ahead-0.05
        guard next<=end else{return nil}
        let window=min(end-earliest,quick ? quant:quant*2.5)
        // Prefer the handoff at a boundary. Extra bars may be skipped when launching live.
        let boundary=a.map?.exit(after:earliest+ahead,within:window)
        let anchor=kind==16 ? a.map?.loopAnchor(after:earliest,within:window):nil
        start=clamp(anchor ?? ((boundary ?? (next+ahead))-ahead),earliest,end)
        let leadCount=liveExchange(kind) ? bars*2:together ? bars*4:kind==16 && !manualCue ? 2:0
        let minimum=Double(leadCount)*b.beat
        let maximum=b.length-4*b.beat-0.15
        guard maximum>=minimum,b.position<=maximum else{return nil}
        let proposed=manualCue ? nil:b.preferredEntry ?? b.map?.entry(near:b.position,leadBeats:leadCount)
        if liveExchange(kind) {
            // A cue denotes the actual swap, half way through the overlap.
            // Store the landing at the end of the blend like a prepared set.
            let pivot=max(minimum,proposed ?? b.position)
            guard pivot+minimum<=maximum else{return nil}
            hit=pivot+minimum;return
        }
        if manualCue && b.position<minimum {return nil}
        let fallback=b.position>=minimum ? b.position:b.position+minimum
        hit=clamp(proposed ?? fallback,minimum,maximum)
    }
    func step(_ fraction:Double)->String{
        let x=fraction*(onDeck ? beats:duration/unit)
        if kind==30,let wordEcho {
            return wordEcho.step(elapsed:fraction*duration,landing:beats*unit,beatA:a.beat,beatB:b.beat,
                                 rateA:a.speed,rateB:b.speed)
        }
        if x>=beats{return "Release"}
        if holi {return x<4 ? "Finish the line":x<8.65 ? "Dhol answer":"Title pickup"}
        if tunak {
            if x<TunakPivot.vocalOut(self) {return "Finish the line"}
            if x<4 {return "Echo the last word"}
            if x<4+0.75*TunakPivot.response {return "3:4 • Dhol answer"}
            return x<10 ? "Bring in the chant":"Move the kick to B’s pulse"
        }
        if let routine {return routine.step(x)}
        switch kind {
        case 20:return x<beats/2 ? "Stack the builds":"B bass · A lead"
        case 21:return x<beats/2 ? "Punch in B":"Chop out A"
        case 22:return x<beats/2 ? "Close both filters":"Open into the drop"
        case 23:return x<beats/3 ? "Blend top end":x<beats*0.55 ? "Trade kick drums":"Release the lead"
        case 24:return x<2 ? "Catch the break":"Backspin"
        case 25:
            if drumSource != nil,let arc=TempoArc(unit/b.beat) {
                let bpm=60*a.speed/a.beat*arc.velocity(x)
                return x<4 ? "Catch the drums":String(format:"Drums • %.1f BPM",bpm)
            }
            return x<beats-6 ? "Catch the drums":"Bend the pulse"
        case 26:return x<2 ? "Capture beat":"Freeze the echo"
        case 27:return x<4 ? "Catch the drums":x<6 ? "Trade eighths":"Triplet pickup"
        case 28:return x<4 ? "Separate A":"A vocal · B drums"
        case 29:return x<2 ? "Clear the voice":x<4 ? "Incoming hook":x<5 ? "Leave space":x<5.5 ? "Fourth down":x<6 ? "Back to pitch":"Release the hook"
        case 30:return x<4 ? "Keep A’s lead":"Vocal delay"
        case 31:return x<beats/2 ? "B voice · A groove":"Trade the backing"
        case 32:return x<beats/2 ? "Bring in the new kit":x<beats/2+4 ? "Bass over the old hook":"Trade the voices"
        case 33:return x<beats/2-4 ? "Finish the line":x<beats/2 ? "Hook over the old groove":"Reveal the band"
        case 34:return x<beats/2 ? "Bass call and answer":"Keep the new bass"
        case 35:return x<beats/2-2 ? "Answer on drums":x<beats/2 ? "Eighth-note chase":"Full kit"
        case 36:
            if x<4 {return "Catch a note from A"}
            let phrase=Double(pitchPerformance?.span ?? 8)
            if x<beats-phrase {
                if let call=pitchPerformance?.call,x>=call {return "Hear B’s hook"}
                return "Bring in B’s drums"
            }
            switch pitchPerformance?.lead {
            case "riff":return "Play B’s synth riff"
            case "bass":return "Play B’s bassline"
            default:return "Play the saved pads"
            }
        case 16:
            if let bassMatch {
                if x<Double(bassMatch.period) {return "Catch \(bassMatch.period) beats • \(Int(bassMatch.rhythm*100))% rhythm"}
                let count=1+Int(x)/bassMatch.period
                if fraction<0.25 {return "Loop \(count) • bring in the hats"}
                if fraction<0.64 {
                    let bend=bassMatch.value(bassMatch.bends,at:x)*bassMatch.amount(fraction)
                    return String(format:"Loop %d • bend bass %+.1f st",count,bend)
                }
                return fraction<0.82 ? "Trade the basslines":"Release the next loop"
            }
            return x<2 ? "Capture A · 2 beats":x<4 ? "Layer B percussion":x<6 ? "Swap the bass":"Release the next loop"
        case 17:return x<beats/2 ? "Introduce hats":"Sweep to the new groove"
        case 18:return "Echo to the downbeat"
        case 19:
            if drumSource != nil,let pivot {
                if x<pivot.start {return "Isolate A drums"}
                return x<pivot.swap ? pivot.name+" • B percussion":pivot.name+" • B kick"
            }
            return x<beats-4 ? "Catch the break":"Release the pulse"
        case 3:return fraction<0.23 ? "Bring in the hats":fraction<0.40 ? "Trade mids":fraction<0.60 ? "Swap the bass":"Ease out the old groove"
        case 4:return x<8 ? "Call and response":"Trade shorter phrases"
        case 5:return x<4 ? "Catch loop":x<5 ? "Halve loop":x<6 ? "Reopen loop":x<7 ? "Sixteenths":"Vinyl release"
        case 6:return x<4 ? "Tease":x<7 ? "Pull back":"Suspense"
        case 9:return "Match the word"
        case 7:return x<2 ? "Low-pass":"Tape brake"
        default:return x<4 ? "Filter":"Reverse swell"
        }
    }

    // Two-way interpolation per channel. No file access, pitch engines or
    // allocations on the callback thread. Jobs run on a serial worker queue.
    func render()throws->AVAudioPCMBuffer {
        if let echo=wordEcho {
            guard kind==30,bars==2,echo.matches(exit:start+beats*a.beat,entry:hit,beatA:a.beat,beatB:b.beat,
                                               rateA:a.speed,rateB:b.speed,until:b.length) else{
                throw BuildFailure("Word echo no longer fits this cue")
            }
        }
        if holi {return try HoliBreak.render(self)}
        if tunak {return try TunakPivot.render(self)}
        if onDeck {return try renderExchange()}
        let count=Int((duration*rate).rounded())
        let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count))!
        clip.frameLength=clip.frameCapacity
        let landing=count-Int((4*b.beat*rate).rounded())
        let srcB=resumeFrame-(count-landing)
        let bridge=(kind==25 || kind==19) ? DrumBridge(self):nil
        let pads=EnvelopePercussion(self,landing:landing)
        let metric=pivot
        let timeA=start*rate, stepA=a.speed/b.speed
        let width=unit*rate
        let timeB=Double(srcB)
        let relative=b.beat/unit
        // The composite runs through B's time/pitch unit. Counteract its
        // effect on A only, including the sample-rate conversion below.
        let correction=a.cents-b.cents-1200*log2(stepA)
        let offset=max(0,Int(timeA)-1024)
        // The drum bridge replaces the mix completely after the first
        // group. Don't pitch-shift twelve more beats just to discard them.
        let dryEnd=bridge.map{min(landing,Int(ceil(width*($0.pivot?.start ?? TempoArc.pickup)))+1)} ?? landing
        let amount=min(Int(a.pcm.frameLength)-offset,Int(ceil(Double(dryEnd)*stepA))+2048)
        let region=abs(correction)>0.5 ? pitchedRegion(a.pcm,from:offset,count:amount,cents:correction):nil
        let fallback=(kind==25 || kind==19) && bridge==nil || kind==27 && pads==nil
        let protectVoice=(kind==6 || kind==PitchArrange.style || fallback) && a.stem != nil
        let voices=stemMove(kind) ? try VocalExcerpts(self,offset:offset,amount:amount,correction:correction):
            protectVoice ? try? VocalExcerpts(self,offset:offset,amount:amount,correction:correction):nil
        let pitch=kind==PitchArrange.style ? try PitchTransition(self,landing:landing):nil
        pitch?.performance.mark(clip)
        let cutoff=EnvelopeTiming.voiceOut(self)
        defer {withExtendedLifetime((region,voices,pads,pitch)){}}
        let base=region==nil ? 0.0:Double(offset)
        for channel in 0...1 {
            let raw=(region ?? a.pcm).floatChannelData![channel],other=b.pcm.floatChannelData![channel]
            let out=clip.floatChannelData![channel]
            let voxA=voices?.a.floatChannelData?[channel],voxB=voices?.b?.floatChannelData?[channel]
            let kit=pads?.pcm.floatChannelData?[channel],kitStart=pads?.first ?? landing
            let notes=pitch?.pcm.floatChannelData?[channel],noteStart=pitch?.first ?? landing
            let vaFirst=voices?.offsetA ?? 0,vbFirst=voices?.offsetB ?? 0
            let vaCount=Int(voices?.a.frameLength ?? 0)-1,vbCount=Int(voices?.b?.frameLength ?? 0)-1
            let lastA=Int((region ?? a.pcm).frameLength)-1,lastB=Int(b.pcm.frameLength)-1
            @inline(__always) func at(_ x:UnsafeMutablePointer<Float>,_ frame:Double,_ limit:Int)->Double{
                guard frame>=0,frame<Double(limit) else{return 0}
                let j=Int(frame)
                return Double(x[j])+(Double(x[j+1])-Double(x[j]))*(frame-Double(j))
            }
            @inline(__always) func smooth(_ t:Double)->Double{
                let r=min(1,max(0,t));return r*r*(3-2*r)
            }
            let join=min(0.006*rate,0.04*width)
            let canJoin=timeB>=join
            if bridge != nil {
                // Only the intro and B's native tail survive the isolated
                // drum pass. Skip two channels of per-sample EQ, delay,
                // envelope work and unnecessary source reads in between.
                for n in 0..<dryEnd {
                    let orig=timeA+Double(n)*stepA
                    var sample=at(raw,orig-base,lastA)
                    if region != nil && n<700 {
                        let dry=at(a.pcm.floatChannelData![channel],orig,Int(a.pcm.frameLength)-1)
                        sample=dry+(sample-dry)*smooth(Double(n)/700)
                    }
                    out[n]=Float(sample)
                }
                (out+dryEnd).update(repeating:0,count:landing-dryEnd)
                (out+landing).update(from:other+srcB,count:count-landing)
                if !canJoin {
                    for j in 0..<min(28,count-landing) {out[landing+j]*=Float(smooth(Double(j)/28))}
                }
                continue
            }
            var lowA=0.0,lowB=0.0,muffle=0.0,bodyA=0.0,bodyB=0.0
            let loopFrames=2*width
            let baseB=timeB >= 2*b.beat*rate ? timeB-2*b.beat*rate:timeB
            // Cross the last 7 ms into material just BEFORE the loop point.
            // Keep the downbeat transient intact and never shorten the period.
            func loopSample(_ src:UnsafeMutablePointer<Float>,_ base:Double,_ limit:Int,_ speed:Double,_ i:Int)->Double {
                let f=Double(i).truncatingRemainder(dividingBy:loopFrames)
                let sample=at(src,base+f*speed,limit)
                let left=loopFrames-f
                if left>=308 {return sample}
                let prev=at(src,max(0,base-left*speed),limit)
                return sample+(prev-sample)*smooth(1-left/308)
            }
            let off=max(1,Int((channel==0 && kind != 9 && kind != 18 && kind != 30 ? 0.75:0.5)*width))
            var feedback=[Double](repeating:0,count:off),feedbackLow=0.0
            let endRate=clamp(1/relative,0.62,1.58)
            let targetCycles=(3*(1+endRate)).rounded()
            let fill:[Double]=[1,0,1.5,0,1,1.5,1,0,1.5,1,1,1]
            let replyOff=min(2,2*relative)
            for n in 0..<count {
                let z=Double(n)/width,remaining=Double(landing-n)/width
                let orig=timeA+Double(n)*stepA
                var pa=orig,pb=timeB+Double(n-landing)*(n<landing ? relative:1)
                var ga=1.0,gb=0.0,hpA=0.0,hpB=0.0,wet=0.0,dull=0.0
                var midA=1.0,midB=1.0
                var vocalA=0.0,vocalB=0.0,minusA=0.0,minusB=0.0
                var feedbackGain=0.38,tailDamping=1.0
                var neighbor=0.0,splice=0.0
                switch kind {
                case 36:
                    let clear=smooth((z-3.85)/0.30)
                    let keep=n>=noteStart && n<landing ? Double(pitch?.retain[n-noteStart] ?? 1):1
                    minusA=clear
                    let padTime=remaining-Double(pitch?.performance.span ?? 8)
                    let solo=smooth((0.22-padTime)/0.37)*smooth(remaining/1.1)
                    midA=1-clear*(voxA==nil ? 0.56:0.23)-0.33*solo
                    hpA=0.055*clear+0.40*(1-keep)+0.23*smooth((0.72-remaining)/0.61)
                    if pitch?.performance.lead=="bass" {
                        // Leave the low end to the sampled bass during its solo.
                        let opening=pitch?.performance.call ?? (beats-Double(pitch?.performance.span ?? 8))
                        hpA=max(hpA,0.91*smooth((z-opening+0.42)/0.43))
                    }
                    ga=keep*smooth(remaining/0.105)
                case 24:
                    // A platter is pulled backwards in a single motion. Integrate
                    // its speed so there is no jump at the direction reversal.
                    let u=clamp(z-2,0,2)
                    if z>=2 {
                        pa=timeA+(2+u-1.15*u*u+0.10*u*u*u)*width*stepA
                        hpA=0.80*smooth(u/0.72)
                        ga=(1-0.20*smooth(u))*smooth(remaining/0.32)
                        wet=0.26*smooth(u/0.6)
                    }
                case 25:
                    // Catch a one-beat break. Interpolate phase, not samples of
                    // BPM, so both end speeds and the arrival beat are exact.
                    let entry=beats-6
                    if z>=entry && n<landing {
                        let u=z-entry
                        let phase=u+(endRate-1)*u*u/12+(targetCycles-3*(1+endRate))*smooth(u/6)
                        let f=phase.truncatingRemainder(dividingBy:1)
                        pa=timeA+(entry+f)*width*stepA
                        let edge=(1-f)*width
                        neighbor=timeA+entry*width*stepA-edge*stepA
                        splice=smooth(1-edge/join)
                        ga=smooth(remaining/0.13)
                        hpA=0.74*smooth(u/6);wet=0.17*smooth(u/4)
                    }
                case 26:
                    // A single gated throw into a short regenerating delay.
                    // Do not keep injecting the dry track as the repeats turn.
                    let capture=smooth((z-1.86)/0.14)*(1-smooth((z-2.50)/0.19))
                    wet=0.59*capture;ga=smooth((3.27-z)/0.59)
                    hpA=0.79*smooth((z-1.65)/1.55);midA=1-0.17*smooth((z-2.8)/0.48)
                    feedbackGain=0.76-0.38*smooth((z-beats)/1.4);tailDamping=0.38
                case 27:
                    if kit != nil {
                        // The isolated hits below replace the old phrase.
                        wet=0.26*smooth((z-3.25)/0.21)
                        hpA=0.54*smooth((z-3.45)/0.48)
                        ga=smooth((4-z)/0.09)
                    }else if z<4 {
                        // No kit. Cross into a slice selected from A itself.
                        let left=(4-z)*width
                        neighbor=timeA+3*width*stepA-left*stepA
                        splice=smooth(1-left/join)
                    }else if n<landing {
                        let step=z<6 ? 0.5:1.0/3,first=z<6 ? 4.0:6.0
                        let pulse=(z-first)/step,round=floor(pulse)
                        let k=min(9,(z<6 ? 0:4)+Int(round))
                        let within=(pulse-round)*step,left=(step-within)*width
                        pa=timeA+(2+fill[k]+within)*width*stepA
                        neighbor=timeA+(2+fill[k+1])*width*stepA-left*stepA
                        splice=smooth(1-left/join)
                        let level=k%2==0 ? 0.97:0.82
                        ga=(level+(1.79-2*level)*splice)*smooth(remaining/0.12)
                        hpA=0.72*smooth((z-4.8)/2.8)
                        wet=0.16*smooth((z-5)/1.6)
                    }
                case 28:
                    // Trade the backing independently. A's lead reaches
                    // the final syllable while B's lead remains closed.
                    let trade=smooth((z-1.25)/3.25)
                    let release=smooth((z-beats+0.36)/0.14),open=smooth((z-beats+0.22)/0.13)
                    vocalA=1-cos(trade*pi/2);minusB=1-open
                    ga=(1-0.045*trade)*(1-release)
                    gb=sin(trade*pi/2)*(0.97+0.03*open)
                case 29:
                    // Play B's unaltered pickup and answer it on two pads,
                    // down a fourth then at concert pitch. A's backing
                    // remains underneath. Do not reopen a stray lyric.
                    let call=smooth((z-1.965)/0.035)*smooth((2+replyOff-z)/0.12)
                    let down=smooth((z-4.965)/0.035)*smooth((5.45-z)/0.09)
                    let up=smooth((z-5.47)/0.03)*smooth((6-z)/0.09)
                    pb=timeB+hookOffset(z)*width
                    vocalB=1;gb=0.93*call+0.80*down+0.87*up
                    minusA=smooth((z-1.79)/0.175)
                    ga=smooth(remaining/0.21);hpA=0.85*smooth((z-6.25)/1.65)
                    wet=0.17*smooth((z-6.4)/0.46)
                case 30:
                    // Keep a little backing under a breath. Limit the delay
                    // to the last words so the whole phrase is never doubled.
                    vocalA=0.70*smooth((z-2.25)/2.60)
                    if let wordEcho {
                        // Finish the word. The post-roll below repeats the
                        // isolated syllable without any of A's drums.
                        ga=smooth(remaining*a.beat/wordEcho.tail.fade)
                    }else{
                        ga=smooth(remaining/0.30)
                        wet=0.53*smooth((z-6.25)/0.36)
                    }
                    feedbackGain=0.49;tailDamping=0.51
                case 31:
                    let reveal=smooth((z-1.08)/0.16),trade=smooth((z-beats*0.5+1.23)/2.46)
                    minusA=smooth((z-0.89)/0.19);vocalB=1-sin(trade*pi/2)
                    gb=reveal*(0.96+0.04*trade);ga=cos(trade*pi/2)
                case 4:
                    let reply=smooth((z-3.89)/0.105)-smooth((z-7.89)/0.105)+smooth((z-11.89)/0.105)
                    ga=cos(reply*pi/2)*smooth(remaining)
                    gb=sin(reply*pi/2)+0.13*smooth(z/3)*(1-reply)
                    hpA=reply;hpB=1-reply;midB=reply
                    wet=0.19*(smooth((z-3.55)/0.12)*(1-smooth((z-4)/0.1))+smooth((z-11.55)/0.12))
                    tailDamping=0.49
                case 16:
                    let open=smooth((z-1.85)/1.15)
                    let swap=smooth((z-3.83)/0.24)
                    let second=smooth((z-4.0)/1.6)
                    // A plays twice, the high end of B previews on repeat two.
                    // Switch the kick at beat five, then let B run out of the loop.
                    ga=1-0.12*open-0.88*smooth((z-4.1)/2.85)
                    gb=open*(0.52+0.48*swap)
                    hpA=swap;hpB=1-swap
                    midA=1-0.88*second;midB=0.10+0.90*second
                    wet=0.24*smooth((z-3.2)/0.6)*smooth((6-z)/1.4)
                    if abs(relative-1)>0.06 {
                        // At a tempo jump, keep the outgoing loop intact.
                        // Throw its last beat to delay, then launch B natively.
                        gb=0;ga=smooth(remaining/0.65);hpA=smooth((z-6)/2)
                        midA=1;wet=0.46*smooth((z-6.5)/0.5)
                    }
                case 18:
                    let release=smooth((z-3.44)/0.51)
                    ga=1-release;hpA=0.76*smooth((z-2.62)/1.16)
                    wet=0.41*smooth((z-2.77)/0.21)
                    midA=1-0.16*release
                    feedbackGain=0.38;tailDamping=0.48
                case 19:
                    // For unseparated sources, close one complete pivot
                    // group using A alone. Never force the old 3:4 stutter
                    // across a different time ratio or pretend it was a kit.
                    let old=Double(metric?.old ?? 3)
                    let groups=Int(min(6,beats-2)/old)
                    let entry=beats-old*Double(max(1,groups))
                    if z>=entry && n<landing {
                        let span=1/(metric?.pulses ?? (4.0/3))
                        let q=(z-entry).truncatingRemainder(dividingBy:span)
                        pa=timeA+(entry+q)*width*stepA
                        let left=(span-q)*width
                        neighbor=timeA+entry*width*stepA-left*stepA
                        splice=smooth(1-left/join)
                        ga=smooth(remaining/0.14)
                        hpA=0.85*smooth((z-entry)/(beats-entry))
                        wet=0.21*smooth((z-entry)/0.17)*smooth(remaining)
                    }
                case 5:
                    // One whole beat, two halves, the whole beat again,
                    // four sixteenths, then coast the platter to a stop.
                    // Every new slice keeps its own first transient.
                    if z>=2 && n<landing {
                        if z<7 {
                            let span=z<4 ? 1.0:z<5 ? 0.5:z<6 ? 1.0:0.25
                            let within=z.truncatingRemainder(dividingBy:span)
                            pa=timeA+(2+within)*width*stepA
                            let left=(span-within)*width
                            neighbor=timeA+2*width*stepA-left*stepA
                            splice=smooth(1-left/join)
                        }else{
                            let u=z-7
                            pa=timeA+(2+u-0.48*u*u)*width*stepA
                            dull=0.58*smooth(u)
                        }
                        ga=(1-0.13*smooth((z-4)/2.1))*smooth(remaining/0.29)
                        hpA=0.74*smooth((z-3.45)/3.7)
                        wet=0.23*smooth((z-4.1)/2.4)
                        feedbackGain=0.41;tailDamping=0.40
                    }
                case 6:
                    let tease=smooth((z-1.92)/0.08)*smooth((4-z)/0.21)
                    let reverse=smooth((z-4)/0.16)*smooth((6-z)/0.25)
                    if z<4 {pb=timeB+(z-2)*width}
                    else if z<6 {pb=timeB+(6-z)*width}
                    let weight=tease*0.81+0.36*reverse
                    gb=sin(weight*pi/2)
                    ga=cos(weight*pi/2)*smooth((remaining-0.08)/0.71)
                    if voxA != nil {minusA=smooth((z-1.78)/0.14)}
                    hpB=0.53-0.45*tease;hpA=0.82*smooth((z-5.25)/2.4)
                    wet=0.27*smooth((z-5)/1.67)*smooth(remaining)
                    tailDamping=0.42
                case 7:
                    let run=clamp(z-2,0,2)
                    pa=timeA+(min(z,2)+run-run*run/4)*width*stepA
                    dull=smooth(z/4);ga=smooth(remaining/0.48)
                    wet=0.30*smooth(z/3)
                case 9:
                    hpA=0.75*smooth((z-2)/2)
                    // Short, quiet throw. Duck the delay under the answering word.
                    wet=0.23*smooth((z-3.05)/0.35)
                    ga=smooth(remaining/0.065)
                default:
                    let rise=smooth((z-4)/4)
                    pb=timeB+max(0,remaining)*b.beat*rate
                    gb=sin(rise*pi/2)*smooth(remaining/0.07)
                    ga=cos(rise*pi/2)*smooth(remaining/0.5)
                    hpA=0.78*rise;hpB=0.79*smooth(remaining/3);wet=0.22*rise
                }
                if n>=landing {
                    vocalB=0;minusB=0
                    ga=0;gb=canJoin ? 1:smooth(Double(n-landing)/28)
                    hpB=0;midB=1;pb=timeB+Double(n-landing);wet=0
                }
                let looping=kind==16 && n<landing
                var sa=looping ? loopSample(raw,timeA-base,lastA,stepA,n):at(raw,pa-base,lastA)
                if splice>0 {sa+=(at(raw,neighbor-base,lastA)-sa)*splice}
                if region != nil && n<700 {
                    let dry=at(a.pcm.floatChannelData![channel],orig,Int(a.pcm.frameLength)-1)
                    sa=dry+(sa-dry)*smooth(Double(n)/700)
                }
                let wrap=looping && !(baseB<timeB && remaining<=2)
                var sb=wrap ? loopSample(other,baseB,lastB,relative,n):at(other,pb,lastB)
                if let voxA,n<landing {
                    // A tempo bridge can fall back to a loop when the
                    // isolated drum kit is weak. Keep the original lyric
                    // deadline even if the first loop will start later.
                    if fallback {minusA=smooth((z-cutoff+0.12)/0.24)}
                    var voice=at(voxA,pa-vaFirst,vaCount)
                    if splice>0 {voice+=(at(voxA,neighbor-vaFirst,vaCount)-voice)*splice}
                    sa+=(voice-sa)*vocalA-voice*minusA
                }
                if let voxB,n<landing {
                    let voice=at(voxB,pb-vbFirst,vbCount)
                    sb+=(voice-sb)*vocalB-voice*minusB
                }
                lowA+=0.022*(sa-lowA);lowB+=0.022*(sb-lowB)
                muffle+=(0.85-0.835*dull)*(sa-muffle)
                bodyA+=0.39*(sa-bodyA);bodyB+=0.39*(sb-bodyB)
                var left=(sa+(muffle-sa)*dull-lowA*hpA-(bodyA-lowA)*(1-midA))*ga
                var right=(sb-lowB*hpB-(bodyB-lowB)*(1-midB))*gb
                if let kit,n>=kitStart,n<landing {left+=Double(kit[n-kitStart])}
                if let notes,n>=noteStart,n<landing {left+=Double(notes[n-noteStart])}
                // Cross to the original B pre-roll *before* the downbeat.
                // A fade-in after landing would round off every new kick.
                if canJoin && n<landing && Double(landing-n)<join {
                    let edge=smooth(1-Double(landing-n)/join)
                    right+=(Double(other[srcB+n-landing])-right)*edge
                }
                let echo=feedback[n%off]
                feedbackLow+=tailDamping*(echo-feedbackLow)
                feedback[n%off]=left*wet+feedbackGain*feedbackLow
                let tail=smooth((Double(count-n)/rate)/b.beat)
                let stitch=kind==16 && !canJoin && baseB==timeB && n<landing ? smooth(Double(landing-n)/250):1.0
                let duck=kind==36 ? smooth((remaining-0.06)/0.38):
                    kind==9 ? 0.28+0.72*smooth(remaining/0.28):
                    kind==30 || kind==26 ? 0.48+0.52*smooth(remaining/0.26):
                    kind==18 ? 0.63+0.37*smooth(remaining/0.18):1
                let y=left+right*stitch+tail*echo*duck
                out[n]=Float(y)
            }
            if let answer=wordEcho,kind==30,let voxA {
                let first=answer.tail.attack*rate-vaFirst
                let length=answer.tail.length
                let ticks=Int((length*rate/stepA).rounded(.down))
                func tap(_ index:Int,_ to:Int) {
                    guard to>=0,ticks>1,to+ticks<count else{return}
                    let gain=answer.level(index)
                    for j in 0..<ticks {
                        let p=Double(j)*stepA
                        let envelope=WordEcho.edge(p/rate,duration:length)
                        out[to+j]+=Float(at(voxA,first+p,vaCount)*gain*envelope)
                    }
                }
                // Source and receiver can have different tempos. The last
                // pickup is one A beat early, then the delays follow B.
                if answer.tail.pickup != nil {tap(-1,landing-Int(width.rounded()))}
                for (index,beat) in answer.taps.enumerated() {
                    tap(index,landing+Int((beat*b.beat*rate).rounded()))
                }
            }
        }
        bridge?.print(into:clip,edit:self,landing:landing)
        pitch?.balance(clip,edit:self,landing:landing)
        levelVocalBlend(clip,landing:landing)
        EnvelopeSafety.apply(clip)
        return clip
    }
}
