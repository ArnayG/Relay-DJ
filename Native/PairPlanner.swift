import Foundation

/// A switch is the musical event in the middle of a blend. The legacy edit
/// timeline names the *end* of the blend exit/hit. Convert only at this boundary.
struct PairPlan:Equatable {
    let exit:Double,hit:Double,bars:Int,score:Double,clash:Double
    let outgoingSwitch:Double,incomingSwitch:Double
    private struct Window {
        let at:Double,weight:Double,rise:Double,levels:[Double],voices:[Bool]
        let before:Double,after:Double,lowBefore:Double,lowAfter:Double,trust:Double
        // Estimate the weakest two-beat segment on the side actually heard
        // at that point. A loud, fully closed deck cannot fill a breakdown.
        // The attack and rest within an isolated beat remain free.
        func gapCost(with other:Window,kit:[Double]?=nil)->Double {
            let middle=levels.count/2
            var previous=0.0,worst=0.0,area=0.0
            for j in levels.indices {
                let a=levels[j],b=other.levels[j]
                let x=(Double(j)+0.5)/Double(middle)
                let old=clamp((1.20-x)*2.50)
                let pickup=clamp((x-0.80)*2.50)
                var amount=max(a*old,b*pickup)
                if j<middle,let kit {
                    // During a drum relay the incoming vocal and harmony
                    // are still closed. Count only the new percussion.
                    let turn=clamp(x*1.34)
                    amount=max(a*(1-0.34*turn),kit[j]*turn*0.92)
                }
                let power=amount*amount
                if j>0 {
                    let missing=max(0,0.26-0.5*(previous+power))
                    area+=missing
                    worst=max(worst,missing)
                }
                previous=power
            }
            return min(1.82,worst*4.30+area*0.52)
        }
    }
    private static func windows(_ side:ScoredSide,_ words:[Word],_ range:ClosedRange<Double>,_ half:Int,force:Bool=false)->[Window] {
        guard let map=side.map else{return []}
        let beat=side.beat
        let lines=words.filter{$0.end>=range.lowerBound-Double(half+1)*beat && $0.start<=range.upperBound+Double(half+1)*beat && $0.confidence>=0.5}
        var candidates=map.boundaries(from:range.lowerBound,through:range.upperBound)
        if force && candidates.isEmpty {
            let at=range.lowerBound
            candidates.append(.init(at:at,weight:0.24,rise:map.density(at:at,beats:8)-map.density(at:at-8*beat,beats:8)))
        }
        return candidates.map{mark in
            var voice=[Bool](),level=[Double]()
            for j in -half..<half {
                let left=mark.at+Double(j)*beat
                level.append(map.density(at:left,beats:1))
                voice.append((side.stem?.voiced(left,left+beat) ?? 0)>0.35)
            }
            for word in lines {
                let first=max(0,Int(floor((word.start-mark.at)/beat))+half)
                let end=min(voice.count,Int(ceil((word.end-mark.at)/beat))+half)
                if first<end {for j in first..<end {voice[j]=true}}
            }
            // Close brief spaces between words within the same sung line.
            for i in 1..<(voice.count-1) where voice[i-1] && voice[i+1] {voice[i]=true}
            return Window(at:mark.at,weight:mark.weight,rise:mark.rise,levels:level,voices:voice,
                          before:level.prefix(half).reduce(0,+)/Double(half),after:level.suffix(half).reduce(0,+)/Double(half),
                          lowBefore:map.bass(at:mark.at-4*beat),lowAfter:map.bass(at:mark.at),trust:map.timingTrust(at:mark.at,half:half))
        }
    }

    static func choose(_ a:ScoredSide,_ b:ScoredSide,voiceA:[Word],voiceB:[Word],
                       preferredExit:Double?,limit:Double,allowLong:Bool,hints:EntryHints=EntryHints(),preferredStyle:Int?=nil)->PairPlan? {
        guard a.known,b.known,abs(a.beat/a.speed-b.beat/b.speed)<0.002 else{return nil}
        if let kind=preferredStyle,splitMove(kind) {
            return parts(a,b,voiceA:voiceA,voiceB:voiceB,preferredExit:preferredExit,limit:limit,hints:hints,only:kind).first?.plan
        }
        var candidates=Comparison(a,b,voiceA:voiceA,voiceB:voiceB,preferredExit:preferredExit,
                                  limit:limit,allowLong:allowLong,hints:hints)
        return candidates.best(preferredStyle ?? 3)
    }

    // Keep the measurement cache inside this exact pair of immutable
    // snapshots. One bar window can serve several techniques. Each still
    // uses its own fader, vocal timing, beat count and collision score.
    static func alternatives(_ a:ScoredSide,_ b:ScoredSide,voiceA:[Word],voiceB:[Word],
                             hints:EntryHints)->[Int:PairPlan] {
        guard a.known,b.known,abs(a.beat/a.speed-b.beat/b.speed)<0.002 else{return [:]}
        var candidates=Comparison(a,b,voiceA:voiceA,voiceB:voiceB,preferredExit:nil,
                                  limit:b.length,allowLong:true,hints:hints)
        var result=[Int:PairPlan]()
        for k in [3,17,20,21,22,23] {result[k]=candidates.best(k)}
        return result
    }
    private struct Comparison {
        let a,b:ScoredSide
        let voiceA,voiceB:[Word],guideA,guideB:VocalPhrases
        let preferredExit:Double?,limit:Double,allowLong:Bool,hints:EntryHints
        var measured=[Int:([Window],[Window])]()
        init(_ a:ScoredSide,_ b:ScoredSide,voiceA:[Word],voiceB:[Word],preferredExit:Double?,
             limit:Double,allowLong:Bool,hints:EntryHints) {
            self.a=a;self.b=b;self.voiceA=voiceA;self.voiceB=voiceB
            guideA=VocalPhrases(a,voiceA);guideB=VocalPhrases(b,voiceB)
            self.preferredExit=preferredExit;self.limit=limit;self.allowLong=allowLong;self.hints=hints
        }
        mutating func best(_ preferredStyle:Int)->PairPlan? {
            let live=preferredExit==nil
            var best:PairPlan?
            let lengths:[Int]
            if preferredStyle==23 {lengths=[32,16]}
            else if allowLong && preferredStyle==3 {lengths=[32,16,8]}
            else {lengths=[8]}
            for half in lengths {
                let pre=Double(half)*a.beat,post=Double(half)*b.beat
                let first=a.position+(live ? 0.75:1.0)*a.speed+pre
                let center=preferredExit.map{$0-pre} ?? (first+2*a.beat)
                let left=max(first,center-(live ? 2*a.beat:9))
                let right=min(a.length-pre-0.05,center+(live ? 10*a.beat:9))
                let begin=post
                let end=min(b.length-post-4*b.beat-0.2,limit-post,b.length*0.6)
                guard left<=right,begin<=end else{continue}
                let x:[Window],y:[Window]
                if let pair=measured[half] {
                    (x,y)=pair
                }else{
                    x=PairPlan.windows(a,voiceA,left...right,half)
                    var entries=x.isEmpty ? []:PairPlan.windows(b,voiceB,begin...end,half)
                    // A saved cue can be on a different local phrase phase.
                    if !x.isEmpty {
                        for t in hints.pads where t>=begin && t<=end && !entries.contains(where:{abs($0.at-t)<0.04}) {
                            entries+=PairPlan.windows(b,voiceB,t...t,half,force:true)
                        }
                    }
                    y=entries
                    measured[half]=(x,y)
                }
                guard !x.isEmpty,!y.isEmpty else{continue}
                let kind=preferredStyle,beats=Double(2*half)
                let outBeat=EnvelopeTiming.voiceOut(kind,beats:beats)
                let inBeat=beats+EnvelopeTiming.voiceIn(kind,beats:beats)
                // On Offbeat Jabs the first jab can interrupt A several bars
                // before B takes the lead. Evaluate each audible edge separately.
                let entryCost=y.map {item -> Double in
                    let seam=guideB.seam(item.at+(inBeat-Double(half))*b.beat)
                    return (seam.midLine ? 3.45:0)-0.065*min(4,seam.quality)
                }
                let shoulder=kind==23 ? 0.42*beats:kind==3 ? 0.30*beats:3.0
                let weights=(0..<(2*half)).map { j -> Double in
                    let distance=abs(Double(j)+0.5-inBeat)
                    return kind==21 ? 1:clamp((shoulder-distance)/max(0.5,shoulder-1))
                }
                for out in x {
                    let releaseSeam=guideA.seam(out.at+(outBeat-Double(half))*a.beat)
                    let vocalCost=(releaseSeam.midLine ? 4.6:0)-0.16*releaseSeam.quality
                    let before=out.before
                    let stacking=preferredStyle==20
                    guard before>(stacking ? 0.18:0.36) else{continue}
                    for (index,incoming) in y.enumerated() {
                        let after=incoming.after
                        let trust=min(out.trust,incoming.trust)
                        guard trust >= (half>=16 ? 0.65:0.44) else{continue}
                        guard after>0.56,incoming.levels[half]>0.29 else{continue}
                        guard incoming.lowAfter>0.34,out.lowBefore>0.22 || stacking else{continue}
                        if stacking {
                            guard min(out.lowAfter,incoming.lowAfter)>0.62,
                                  out.lowAfter-out.lowBefore>0.24 || out.rise>0.24,
                                  incoming.lowAfter-incoming.lowBefore>0.24 || incoming.rise>0.24 else{continue}
                        }
                        var clash=0.0,hole=0.0,voiceCount=0
                        for j in 0..<(2*half) {
                            if out.voices[j] && incoming.voices[j] {
                                // A singer on a closed channel isn't a duet.
                                // Count both sides of the audible mid-EQ sweep.
                                clash+=weights[j]*a.beat/a.speed
                            }
                            if out.voices[j] || incoming.voices[j] {voiceCount+=1}
                            hole+=max(0,0.41-max(out.levels[j],incoming.levels[j]))
                        }
                        if clash>=2 || (stacking && clash>0) || (half>=16 && clash>0.30) ||
                           (half==32 && voiceCount>32) {continue}
                        if releaseSeam.midLine && (stacking || entryCost[index]>2) {continue}
                        let cut=vocalCost+entryCost[index]
                        let gap=abs(after-before)
                        let handoff=incoming.weight+0.78*incoming.rise+0.65*after+hints.bonus(incoming.at,b.beat)
                        let release=out.weight-0.46*out.rise+0.32*before
                        let distance=abs(out.at-center)*(live ? 0.16:0.06)+abs(incoming.at-b.position)*0.012
                        let bass=0.54*min(incoming.lowAfter,out.lowBefore)-0.28*abs(incoming.lowAfter-out.lowBefore)
                        let stacked=preferredStyle==20 ? out.lowAfter+out.rise+incoming.rise:0.0
                        let risk=stacking ? 0:out.gapCost(with:incoming)
                        let score=handoff+release+bass+stacked-1.1*(1-trust)-cut-1.7*clash-0.65*hole-0.75*gap-distance-risk+(half==32 ? 1.0:half==16 ? 0.81:0)
                        if score>(best?.score ?? -0.15) {
                            best=PairPlan(exit:out.at+pre,hit:incoming.at+post,bars:half/2,score:score,
                                          clash:clash,outgoingSwitch:out.at,incomingSwitch:incoming.at)
                        }
                    }
                }
            }
            return best
        }
    }
}

extension PairPlan {
    struct PartPick {
        let kind:Int,plan:PairPlan,quality:Double,reason:String
    }
    // Measure each candidate once. Reuse it for all four moves and across
    // every partner window instead of scanning audio for every combination.
    private struct Section {
        let window:Window
        let kit,air,bass,body,earlyVoice,lateVoice,turnVoice:Double
        let rhythm:[Double]
        let turns:[Int:UInt16]
        init(_ w:Window,_ side:ScoredSide,_ incoming:Bool,_ guide:VocalPhrases) {
            window=w
            let half=w.voices.count/2
            // A shared bit means the singers can trade at the same half-beat
            // without losing text. Only compute this once per passage.
            var edges=[Int:UInt16]()
            for shift in half==16 ? [-4,4]:[0] {
                var mask:UInt16=0
                for j in 0...8 {
                    let step=Double(shift)+Double(j-4)*0.5+(incoming ? 0.015:-0.065)
                    if !guide.lyricEdge(w.at+step*side.beat).breaksLine {mask|=1<<j}
                }
                edges[shift]=mask
            }
            turns=edges
            let region=incoming ? w.levels.suffix(half):w.levels.prefix(half)
            body=region.reduce(0,+)/Double(half)
            earlyVoice=Double(w.voices[(half-4)..<half].filter{$0}.count)/4
            lateVoice=Double(w.voices[half..<(half+4)].filter{$0}.count)/4
            turnVoice=side.stem?.voiced(w.at-0.12,w.at+0.12) ?? 0
            var drums=0.0,tops=0.0,sub=0.0
            var bed=[Double]()
            if let graph=side.bassMap {
                for k in (incoming ? -half : -4)..<0 {
                    var kick=0.0,hat=0.0,low=0.0
                    let mark=w.at+Double(k)*side.beat
                    for j in 0..<8 {
                        let p=graph.sample(mark+Double(j)*side.beat/8)
                        kick=max(kick,p.kick);hat=max(hat,p.hats);low=max(low,p.bass)
                    }
                    if k >= -4 {drums+=kick;tops+=hat;sub+=low}
                    bed.append(min(1,kick*0.79+hat*0.28))
                }
            }
            rhythm=bed
            kit=drums/4;air=tops/4;bass=sub/4
        }
    }
    static func parts(_ a:ScoredSide,_ b:ScoredSide,voiceA:[Word],voiceB:[Word],
                      preferredExit:Double?,limit:Double,hints:EntryHints,only:Int?=nil)->[PartPick] {
        guard a.known,b.known,a.stem?.frames==a.frames,b.stem?.frames==b.frames,
              a.bassMap?.frames==a.frames,b.bassMap?.frames==b.frames,
              a.bassMap?.stereoReady==true,b.bassMap?.stereoReady==true,
              abs(a.beat/a.speed-b.beat/b.speed)<0.002 else{return []}
        let live=preferredExit==nil
        let guideA=VocalPhrases(a,voiceA),guideB=VocalPhrases(b,voiceB)
        var results=[Int:PartPick]()
        for half in [16,8] {
            if let only,editBars(only)*2 != half {continue}
            let pre=Double(half)*a.beat,post=Double(half)*b.beat
            let first=a.position+(live ? 0.8:3.0)*a.speed+pre
            let center=preferredExit.map{$0-pre} ?? (first+2*a.beat)
            let left=max(first,center-(live ? 2*a.beat:9))
            let right=min(a.length-pre-0.05,center+(live ? 10*a.beat:9))
            let end=min(b.length-post-4*b.beat-0.2,limit-post,b.length*0.60)
            guard left<=right,post<=end else{continue}
            let threshold=half==16 ? 0.68:0.55
            let from=windows(a,voiceA,left...right,half).filter{$0.trust>=threshold && $0.lowBefore>0.26}
                .map{Section($0,a,false,guideA)}.filter{$0.body>0.43}
            if from.isEmpty {continue}
            var candidates=windows(b,voiceB,post...end,half)
            for at in hints.pads where at>=post && at<=end && !candidates.contains(where:{abs($0.at-at)<0.04}){
                candidates+=windows(b,voiceB,at...at,half,force:true)
            }
            let into=candidates.filter{$0.trust>=threshold && $0.lowAfter>0.36 && $0.levels[half]>0.28}
                .map{Section($0,b,true,guideB)}.filter{$0.body>0.53}
            for x in from {for y in into {
                let out=x.window,inc=y.window
                let trust=min(out.trust,inc.trust),gap=abs(x.body-y.body)
                guard gap<0.36 else{continue}
                let level=0.44*min(out.lowBefore,inc.lowAfter)+0.5*min(x.body,y.body)
                let timing=out.weight+inc.weight+0.5*inc.rise-0.6*out.rise+hints.bonus(inc.at,b.beat)
                let distance=abs(out.at-center)*(live ? 0.14:0.07)+abs(inc.at-b.position)*0.012
                let base=level+timing-distance-1.15*gap-1.50*(1-trust)
                // Separate the lead lanes even in a pair that would clash
                // with ordinary EQ. Prefer a breath nearest the actual turn.
                func offer(_ k:Int,_ bonus:Double,_ why:String) {
                    if let only,k != only {return}
                    let shift=k==32 ? 4:k==33 ? -4:0
                    guard let left=x.turns[shift],let right=y.turns[shift],(left & right) != 0 else{return}
                    let pivot=half+shift
                    let splitA=out.voices[pivot-1] && out.voices[pivot]
                    let splitB=inc.voices[pivot-1] && inc.voices[pivot]
                    let seam=Double((splitA ? 1:0)+(splitB ? 1:0))
                    let cost=shift==0 ? 0.46*(x.turnVoice+y.turnVoice)+0.25*seam:0.58*seam
                    let risk=k==32 && y.rhythm.count==half ? out.gapCost(with:inc,kit:y.rhythm):0
                    let score=base+bonus-cost-risk
                    guard score>0.40,score>(results[k]?.plan.score ?? -1) else{return}
                    let p=PairPlan(exit:out.at+pre,hit:inc.at+post,bars:half/2,score:score,
                                   clash:0,outgoingSwitch:out.at,incomingSwitch:inc.at)
                    let quality=4.00+0.79*clamp(score/4.0)+min(0.84,bonus*0.62)-0.28*cost
                    results[k]=PartPick(kind:k,plan:p,quality:quality,reason:why)
                }
                if half==16 {
                    let drums=max(y.kit,0.83*y.air)
                    if drums>0.30 && max(x.earlyVoice,x.lateVoice)>0.22 {
                        offer(32,0.7*drums+0.47*x.lateVoice+0.35*y.earlyVoice,"New drums under the old lead")
                    }
                    if y.earlyVoice>=0.50 && x.kit>0.23 && out.lowAfter>0.27 {
                        offer(33,0.87*y.earlyVoice+0.41*x.kit+0.23*(1-x.lateVoice),"Reveal the hook over this groove")
                    }
                }else{
                    let body=min(x.bass,y.bass)
                    if body>0.36,min(out.lowBefore,inc.lowAfter)>0.40 {
                        offer(34,0.74*body+0.35*max(x.kit,y.kit)+0.15,"Answer with the incoming bass")
                    }
                    if min(max(x.kit,x.air),max(y.kit,y.air))>0.35 && min(x.air,y.air)>0.14 {
                        let contrast=abs(x.air-y.air)+abs(x.kit-y.kit)
                        offer(35,0.72*max(x.air,y.air)+min(0.40,contrast)+0.24*(1-y.earlyVoice),"Trade drum hits, tighten to eighths")
                    }
                }
            }}
        }
        return results.values.sorted{$0.kind<$1.kind}
    }
}
