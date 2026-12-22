import AVFoundation

// Plan against measured vocal activity, in each recording's original seconds.
// Speech recognition is not a prerequisite for a sung hook or rap verse.
struct VocalPlan {
    let exit:Double,hit:Double,score:Double
    var echo:WordEcho?
    func edit(_ a:SongSide,_ b:SongSide,kind:Int)->Edit? {
        guard var e=Edit(prepared:a,next:b,style:kind,exit:exit,hit:hit) else{return nil}
        e.wordEcho=echo
        return e
    }
    static func choose(_ style:Int,_ a:ScoredSide,_ b:ScoredSide,exits:ClosedRange<Double>,
                       preferred:Double,limit:Double,hints:EntryHints,manual:Double?=nil,
                       wordsA:[Word]=[],wordsB:[Word]=[],offerEcho:Bool=false)->Self? {
        guard stemMove(style),let sa=a.stem,sa.frames==a.frames,
              style==30 || b.stem?.frames==b.frames,
              a.known,b.known,let x=a.map,let y=b.map else{return nil}
        let bars=editBars(style),length=Double(bars*4)
        let vocalA=VocalPhrases(a,wordsA),vocalB=VocalPhrases(b,wordsB)
        func phrase(_ phrases:VocalPhrases,_ time:Double)->Double {
            guard !phrases.words.isEmpty else{return 0}
            let s=phrases.seam(time)
            if s.midLine {return -1.35}
            return (s.section ? 0.50:s.clear ? 0.25:0)+clamp(0.075*s.quality,-0.23,0.48)
        }
        if longOverlap(style) && abs(a.beat/a.speed-b.beat/b.speed)>0.002 {return nil}
        let lead=Double(leadBeats(style))*b.beat
        let top=min(limit,b.length-4*b.beat-0.2)
        guard top>lead else{return nil}
        var exitPoints=x.boundaries(from:exits.lowerBound,through:exits.upperBound)
        // When a boundary falls after the singer stops, audition earlier bars.
        var fallback=a.grid+ceil((exits.lowerBound-a.grid)/(4*a.beat))*4*a.beat
        while fallback<=exits.upperBound {
            if !exitPoints.contains(where:{abs($0.at-fallback)<0.02}) {
                exitPoints.append(.init(at:fallback,weight:0,rise:0))
            }
            fallback+=a.beat*4
        }
        // A release on beat three can preserve an entire sung line when
        // all the downbeats cut through it. Keep a bar anchor on a tie.
        if vocalA.available {
            let unit=2*a.beat
            var half=a.grid+ceil((exits.lowerBound-a.grid)/unit)*unit
            while half<=exits.upperBound {
                if !exitPoints.contains(where:{abs($0.at-half)<0.03}) {
                    exitPoints.append(.init(at:half,weight:-0.55,rise:0))
                }
                half+=unit
            }
        }
        if offerEcho,style==30,!vocalA.words.isEmpty,b.stem != nil {
            let goal=manual ?? hints.select(b,wordsB,lead:0,limit:top) ?? b.position
            let near=exitPoints.map(\.at).filter{exits.contains($0)}.sorted{abs($0-preferred)<abs($1-preferred)}
            if let echo=WordEcho.find(a,b,left:vocalA,right:vocalB,exits:Array(near.prefix(16)),
                    preferred:goal,hints:hints,maxHit:top,nearExit:preferred,fixed:manual != nil) {
                return Self(exit:echo.tail.exit,hit:echo.hit,score:3.6,echo:echo)
            }
        }
        var bestA:Double?,scoreA = -Double.infinity
        for anchor in exitPoints {
            let end=anchor.at,start=end-length*a.beat
            guard start>=a.position+0.55*a.speed,end<a.length-0.1 else{continue}
            let center=sa.voiced(start+3*a.beat,end-a.beat)
            let ending=sa.voiced(end-3*a.beat,end-0.1*a.beat)
            let presence=sa.voiced(start,end)
            let drums=x.bass(at:start,beats:8)
            // Score the point the old vocalist is actually removed. On a
            // hook tease that is near beat two, well before the landing.
            let handoff=start+EnvelopeTiming.voiceOut(style,beats:length)*a.beat
            guard !vocalA.seam(handoff).midLine else{continue}
            let severed=sa.voiced(handoff-0.18,handoff)*sa.voiced(handoff,handoff+0.18)
            let fit:Double
            switch style {
            case 28:
                guard center>=0.52,presence>0.46 else{continue}
                fit=center+0.55*ending
            case 29:
                let bed=x.density(at:start+2*a.beat,beats:5)
                guard bed>0.27 else{continue}
                fit=0.58*(1-presence)+0.42*drums+0.25*bed
            case 30:
                let last=sa.voiced(end-1.6*a.beat,end-0.15*a.beat)
                guard ending>0.40,center>0.25,last>0.21 else{continue}
                fit=0.72*ending+0.37*last+0.6*center
            default:
                guard drums>0.46 else{continue}
                fit=0.78*drums+0.34*(1-presence)
            }
            let quality=fit+0.4*anchor.weight-abs(end-preferred)*0.041-0.39*severed+phrase(vocalA,handoff)
            if quality>scoreA {bestA=end;scoreA=quality}
        }
        guard let exit=bestA else{return nil}
        let landings:[PhraseMap.Boundary]
        if let manual {landings=[.init(at:manual,weight:0,rise:0)]}
        else {
            var pool=y.boundaries(from:lead,through:min(top,max(b.position+45,b.length*0.55)))
            for cue in hints.pads where !pool.contains(where:{abs($0.at-cue)<0.05}) {
                pool.append(.init(at:cue,weight:0.14,rise:0))
            }
            landings=pool
        }
        var best:Self?
        for anchor in landings {
            let hit=anchor.at,begin=hit-lead
            guard hit>=lead,hit<=top,y.density(at:hit,beats:4)>0.45 else{continue}
            let presence=b.stem?.voiced(begin+1.5*b.beat,hit-b.beat) ?? 0
            let hook=b.stem?.voiced(hit,hit+2*b.beat) ?? 0
            let impact=y.bass(at:hit,beats:4)
            let take=hit+EnvelopeTiming.voiceIn(style,beats:length)*b.beat
            // A manually placed B cue is an explicit choice. Automatic
            // pickups must enter at a line boundary, even on vocal trades
            // where the lead arrives long before the backing track.
            if manual==nil && vocalB.lyricEdge(take).breaksLine {continue}
            let pickup=b.stem?.voiced(take-0.32*b.beat,take) ?? 0
            let attack=b.stem?.voiced(take,take+0.36*b.beat) ?? 0
            let fit:Double
            switch style {
            case 28:
                let drums=y.bass(at:begin+4*b.beat,beats:10)
                guard drums>0.48 else{continue}
                fit=drums+0.40*(1-presence)+0.28*hook-0.36*pickup*attack
            case 29:
                // A full two beats can test as sung while both half-beat
                // pads would contain nothing. Require a usable attack.
                guard hook>=0.64,attack>=0.25 else{continue}
                let gap=b.stem?.voiced(hit-0.75*b.beat,hit) ?? 0
                fit=hook+0.62*(1-gap)+0.27*attack
            case 30:fit=impact+0.38*(1-hook)
            default:
                guard presence>0.50,b.stem?.voiced(begin+2*b.beat,begin+7*b.beat) ?? 0 > 0.34 else{continue}
                fit=presence+0.4*impact+0.30*attack-0.5*pickup
            }
            let entry=manual==nil ? phrase(vocalB,take-0.075):0
            let quality=scoreA+fit+0.5*anchor.weight+0.3*anchor.rise+0.45*hints.bonus(hit,b.beat)-0.012*abs(hit-b.position)+entry
            if quality>(best?.score ?? -Double.infinity) {best=Self(exit:exit,hit:hit,score:quality)}
        }
        return best
    }
}

// Cache only the isolated phrases used by the edit. The outgoing stem goes
// through the same pitch correction as A before subtracting the voice from
// the backing. Incoming samples already run through B's key lock.
struct VocalExcerpts {
    let a:AVAudioPCMBuffer,b:AVAudioPCMBuffer?
    let offsetA:Double,offsetB:Double
    init(_ edit:Edit,offset:Int,amount:Int,correction:Double)throws {
        guard let a=edit.a.stem?.excerpt(edit.a.pcm,at:offset,count:amount) else{
            throw BuildFailure("Prepare the outgoing vocal in Library first")
        }
        offsetA=Double(offset)
        if abs(correction)>0.5 {
            guard let shifted=pitchedRegion(a,from:0,count:amount,cents:correction) else{throw BuildFailure("Unable to pitch the vocal")}
            self.a=shifted
        }else{self.a=a}
        if edit.kind==30 || !stemMove(edit.kind) {b=nil;offsetB=0;return}
        let pre=edit.kind==29 ? Int(0.055*edit.unit*rate)+48:48
        let first=max(0,Int((edit.hit-edit.lead*edit.b.beat)*rate)-pre)
        let end=min(Int(edit.b.pcm.frameLength),edit.resumeFrame+48)
        guard let b=edit.b.stem?.excerpt(edit.b.pcm,at:first,count:end-first) else{
            throw BuildFailure("Prepare the incoming vocal in Library first")
        }
        offsetB=Double(first);self.b=b
    }
}

extension Edit {
    // Measure an isolated lead and the new backing together over the phrase.
    // Only attenuate real summation peaks, using one slow stereo envelope.
    // A sparse word, a breath or a breakdown must never be boosted.
    func levelVocalBlend(_ clip:AVAudioPCMBuffer,landing:Int){
        guard [28,29,31].contains(kind),let signal=clip.floatChannelData,landing>0 else{return}
        let n=Int(clip.frameLength),hop=max(32,Int(unit*rate/4)),window=4*hop
        func energy(_ pcm:AVAudioPCMBuffer,_ center:Int,_ span:Int)->Double {
            let lo=max(0,center-span),hi=min(Int(pcm.frameLength),center+span)
            guard let p=pcm.floatChannelData,hi>lo else{return 0}
            var sum=0.0
            for j in stride(from:lo,to:hi,by:4) {sum+=Double(p[0][j]*p[0][j]+p[1][j]*p[1][j])}
            return sum*2/Double(hi-lo)
        }
        var trims=[Double]()
        for k in stride(from:0,to:landing+hop,by:hop) {
            let left=Int(start*rate+Double(k)*a.speed/b.speed)
            let right=kind==29 ? Int(hit*rate):Int(hit*rate+Double(k-landing)*b.beat/unit)
            let first=energy(a.pcm,left,Int(a.beat*rate)),second=energy(b.pcm,right,Int(b.beat*rate))
            let sum=energy(clip,k,window)
            // RMS target is based on the louder underlying source. Leave
            // a little lift for impact, and cap at 3.7 dB of reduction.
            let trim=clamp(sqrt(max(0.0036,max(first,second))*1.035/max(1e-8,sum)),0.65,1)
            let strength=clamp(Double(min(k,landing-k))/Double(window))
            trims.append((1-trim)*strength)
        }
        let gain=trims.indices.map{ i in
            var total=0.0
            for j in -2...2 {total+=trims[min(trims.count-1,max(0,i+j))]*Double(3-abs(j))}
            return 1-total/9
        }
        for j in 0..<min(n,landing) {
            let k=j/hop,f=Double(j%hop)/Double(hop)
            let q=gain[k]+(gain[min(gain.count-1,k+1)]-gain[k])*f
            let fade=clamp(Double(min(j,landing-j))/Double(hop))
            let scale=Float(1+(q-1)*fade)
            signal[0][j]*=scale;signal[1][j]*=scale
        }
    }
}
