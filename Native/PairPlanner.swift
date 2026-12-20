import Foundation

/// A switch is the musical event in the middle of a blend. The legacy edit
/// timeline names the *end* of the blend exit/hit. Convert only at this boundary.
struct PairPlan {
    let exit:Double,hit:Double,bars:Int,score:Double,clash:Double
    let outgoingSwitch:Double,incomingSwitch:Double
    private struct Window {
        let at:Double,weight:Double,rise:Double,levels:[Double],voices:[Bool],cutsVoice:Bool
        let lowBefore:Double,lowAfter:Double,trust:Double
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
            let cut=lines.contains{$0.start<mark.at-0.06 && $0.end>mark.at+0.06}
            return Window(at:mark.at,weight:mark.weight,rise:mark.rise,levels:level,voices:voice,cutsVoice:cut,
                          lowBefore:map.bass(at:mark.at-4*beat),lowAfter:map.bass(at:mark.at),trust:map.timingTrust(at:mark.at,half:half))
        }
    }

    static func choose(_ a:ScoredSide,_ b:ScoredSide,voiceA:[Word],voiceB:[Word],
                       preferredExit:Double?,limit:Double,allowLong:Bool,hints:EntryHints=EntryHints(),preferredStyle:Int?=nil)->PairPlan? {
        guard a.known,b.known,abs(a.beat/a.speed-b.beat/b.speed)<0.002 else{return nil}
        if let kind=preferredStyle,splitMove(kind) {
            return parts(a,b,voiceA:voiceA,voiceB:voiceB,preferredExit:preferredExit,limit:limit,hints:hints,only:kind).first?.plan
        }
        var best:PairPlan?
        let live=preferredExit==nil
        let guideA=VocalPhrases(a,voiceA),guideB=VocalPhrases(b,voiceB)
        let lengths:[Int]
        if preferredStyle==23 {lengths=[32,16]}
        else if allowLong && (preferredStyle==nil || preferredStyle==3) {lengths=[32,16,8]}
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
            let x=windows(a,voiceA,left...right,half)
            var y=windows(b,voiceB,begin...end,half)
            // Hot cues can be on a local downbeat outside the global phrase phase.
            for at in hints.pads where at>=begin && at<=end && !y.contains(where:{abs($0.at-at)<0.04}) {
                y+=windows(b,voiceB,at...at,half,force:true)
            }
            let shift=EnvelopeTiming.voiceOut(preferredStyle ?? 3,beats:Double(2*half))-Double(half)
            let entryCost=y.map {item -> Double in
                let seam=guideB.seam(item.at+shift*b.beat)
                return (seam.midLine ? 1.8:0)-0.065*min(4,seam.quality)
            }
            for out in x {
                let releaseSeam=guideA.seam(out.at+shift*a.beat)
                let vocalCost=(releaseSeam.midLine ? 2.4:0)-0.16*releaseSeam.quality
                let before=out.levels.prefix(half).reduce(0,+)/Double(half)
                let stacking=preferredStyle==20
                guard before>(stacking ? 0.18:0.36) else{continue}
                for (index,incoming) in y.enumerated() {
                    let after=incoming.levels.suffix(half).reduce(0,+)/Double(half)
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
                        if out.voices[j] && incoming.voices[j] {clash+=a.beat/a.speed}
                        if out.voices[j] || incoming.voices[j] {voiceCount+=1}
                        hole+=max(0,0.41-max(out.levels[j],incoming.levels[j]))
                    }
                    if clash>=2 || (stacking && clash>0) || (half>=16 && clash>0.30) ||
                       (half==32 && voiceCount>32) {continue}
                    let cut=vocalCost+entryCost[index]+(out.cutsVoice ? 0.72:0)+(incoming.cutsVoice ? 0.54:0)
                    let gap=abs(after-before)
                    let handoff=incoming.weight+0.78*incoming.rise+0.65*after+hints.bonus(incoming.at,b.beat)
                    let release=out.weight-0.46*out.rise+0.32*before
                    let distance=abs(out.at-center)*(live ? 0.16:0.06)+abs(incoming.at-b.position)*0.012
                    let bass=0.54*min(incoming.lowAfter,out.lowBefore)-0.28*abs(incoming.lowAfter-out.lowBefore)
                    let stacked=preferredStyle==20 ? out.lowAfter+out.rise+incoming.rise:0.0
                    let score=handoff+release+bass+stacked-1.1*(1-trust)-cut-1.7*clash-0.65*hole-0.75*gap-distance+(half==32 ? 1.0:half==16 ? 0.81:0)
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

extension PairPlan {
    struct PartPick {
        let kind:Int,plan:PairPlan,quality:Double,reason:String
    }
    // Measure each candidate once. Reuse it for all four moves and across
    // every partner window instead of scanning audio for every combination.
    private struct Section {
        let window:Window
        let kit,air,bass,body,earlyVoice,lateVoice,turnVoice:Double
        init(_ w:Window,_ side:ScoredSide,_ incoming:Bool) {
            window=w
            let half=w.voices.count/2
            let region=incoming ? w.levels.suffix(half):w.levels.prefix(half)
            body=region.reduce(0,+)/Double(half)
            earlyVoice=Double(w.voices[(half-4)..<half].filter{$0}.count)/4
            lateVoice=Double(w.voices[half..<(half+4)].filter{$0}.count)/4
            turnVoice=side.stem?.voiced(w.at-0.12,w.at+0.12) ?? 0
            var drums=0.0,tops=0.0,sub=0.0
            if let graph=side.bassMap {
                for k in -4..<0 {
                    var kick=0.0,hat=0.0,low=0.0
                    let mark=w.at+Double(k)*side.beat
                    for j in 0..<8 {
                        let p=graph.sample(mark+Double(j)*side.beat/8)
                        kick=max(kick,p.kick);hat=max(hat,p.hats);low=max(low,p.bass)
                    }
                    drums+=kick;tops+=hat;sub+=low
                }
            }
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
                .map{Section($0,a,false)}.filter{$0.body>0.43}
            if from.isEmpty {continue}
            var candidates=windows(b,voiceB,post...end,half)
            for at in hints.pads where at>=post && at<=end && !candidates.contains(where:{abs($0.at-at)<0.04}){
                candidates+=windows(b,voiceB,at...at,half,force:true)
            }
            let into=candidates.filter{$0.trust>=threshold && $0.lowAfter>0.36 && $0.levels[half]>0.28}
                .map{Section($0,b,true)}.filter{$0.body>0.53}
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
                    let pivot=half+shift
                    let splitA=out.voices[pivot-1] && out.voices[pivot]
                    let splitB=inc.voices[pivot-1] && inc.voices[pivot]
                    let seam=Double((splitA ? 1:0)+(splitB ? 1:0))
                    let cost=shift==0 ? 0.46*(x.turnVoice+y.turnVoice)+0.25*seam:0.58*seam
                    let score=base+bonus-cost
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
