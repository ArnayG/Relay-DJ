import Foundation

/// A bar-by-bar forecast in the original recording's seconds. Sample the
/// outgoing record once per search. Each target adds just one two-bar read
/// of its actual entry and no extra decodes or complete transition searches.
struct HandoffForecast {
    struct Bar {
        let energy,low,voice:Double
    }
    struct Passage {
        let before:Bar,first:Bar,second:Bar
        let vocalEvidence:Bool,measured:Bool,trust:Double
        init(_ side:ScoredSide,_ guide:VocalPhrases,at t:Double) {
            let beat=side.beat
            func bar(_ at:Double)->Bar {
                var occupancy=0.0
                if let stem=guide.stem {
                    occupancy=stem.voiced(at,at+4*beat)
                } else if guide.available {
                    for i in 0..<8 {
                        let start=at+Double(i)*beat/2
                        if guide.active(start,start+beat/2) {occupancy+=0.125}
                    }
                }
                return Bar(energy:side.map?.density(at:at) ?? 0.5,
                    low:side.map?.bass(at:at) ?? 0.5,voice:clamp(occupancy))
            }
            before=bar(t-4*beat);first=bar(t);second=bar(t+4*beat)
            vocalEvidence=guide.available;measured=side.map != nil
            trust=side.map?.timingTrust(at:t,half:8) ?? 0
        }
    }
    struct Window {
        let at:Double,passage:Passage,merit:Double
    }
    struct Match {
        let at,quality:Double
        let reason:String?
    }
    let windows:[Window]
    private var loads=[Double:Int]()
    init(_ source:ScoredSide,_ words:[Word],enabled:Bool=true) {
        let beat=source.beat,rate=source.speed,now=source.position
        let lo=now+10*rate,normal=min(source.length-12*beat,now+60*rate)
        guard enabled,source.known,beat>0,rate>0,lo<normal else{windows=[];return}
        // Let a dense verse run to its next eight-bar answer. Additional
        // windows compete only when the first minute has very few exits.
        let extra=min(source.length-12*beat,normal+min(32*beat,22*rate))
        let limit=min(source.length-12*beat,normal+min(64*beat,32*rate))
        let guide=VocalPhrases(source,words)
        let marks=source.map?.boundaries(from:lo,through:limit) ?? []
        let bar=4*beat,first=source.grid+ceil((lo-source.grid)/bar)*bar
        var candidates=[Window]()
        func add(_ point:Double,_ weight:Double) {
            guard point>=lo,point<=limit else{return}
            let cue=point-max(beat,0.85*rate)
            guard cue>now+5*rate else{return}
            let seam=guide.seam(point)
            // Check after snapping. Moving even half a beat can put the
            // handoff back inside a word the original search avoided.
            guard !seam.midLine else{return}
            let p=Passage(source,guide,at:point)
            guard p.first.energy>0.20,p.before.energy>0.15 else{return}
            var merit=min(1.3,weight)*0.44+0.28*p.trust
            if guide.available {
                merit+=seam.section ? 0.52:seam.clear ? 0.29:0
            }
            merit-=max(0,16-(point-now)/rate)*0.075
            merit-=max(0,(point-normal)/rate)*0.035
            let next=Window(at:cue,passage:p,merit:merit)
            if let i=candidates.firstIndex(where:{abs($0.at-cue)<beat*0.38}) {
                if next.merit>candidates[i].merit {candidates[i]=next}
            }else{candidates.append(next)}
        }
        for mark in marks {add(mark.at,mark.weight)}
        if first<=limit {
            for t in stride(from:first,through:limit,by:bar) {add(t,0.12)}
        }
        // A syncopated vocal can sit on every one for a whole verse.
        // A complete line between bars still gives the DJ a scheduling
        // cue. The performance itself follows its measured beat grid.
        if candidates.count<5,guide.available {
            let t=guide.release(proposed:lo,starts:lo...limit,after:0,playingFrom:now,near:lo)
            add(t,0)
            let start=source.grid+ceil((lo-source.grid)/beat)*beat
            if start<=limit {
                for t in stride(from:start,through:limit,by:beat) {
                    let index=abs(((t-source.grid)/beat).rounded().truncatingRemainder(dividingBy:4))
                    if index != 0,guide.seam(t).clear {add(t,index==2 ? 0.06:0.01)}
                }
            }
            if candidates.count<5 {
                // If a syncopation lands between ticks, allow arming after
                // the previous line only when both the text and stem open up.
                for (current,next) in zip(words,words.dropFirst()) {
                    guard current.end>=lo,current.end<limit,next.start-current.end>=0.18,
                          current.line==nil || current.line != next.line else{continue}
                    let during=current.end+min(beat,(next.start-current.end)*0.48)
                    if guide.seam(during).clear {add(during,0)}
                }
            }
        }
        let nearby=candidates.filter{$0.at+max(beat,0.85*rate)<=normal+0.00001}
        let extended=candidates.filter{$0.at+max(beat,0.85*rate)<=extra+0.00001}
        // Only a near-continuous vocal warrants looking a second phrase
        // farther out. Prefer the early range as soon as it has a choice.
        windows=(nearby.count>=5 ? nearby:extended.count>=2 ? extended:candidates).sorted{$0.at<$1.at}
    }

    static func grade(_ w:Window,against b:Passage,inLine:Bool)->Match {
        let a=w.passage
        let measured=a.measured && b.measured,voices=a.vocalEvidence && b.vocalEvidence
        let clash=voices ? (a.first.voice*b.first.voice+a.second.voice*b.second.voice)*0.5:0
        var quality = -2.1*clash-(inLine ? 1.1:0)
        var reason:String?
        if measured {
            let density=abs(a.before.energy-b.first.energy)
            let hole=max(0,0.46-max(a.first.energy,b.first.energy))
            let release=clamp(a.before.low-a.first.low)
            let answer=release*clamp(b.first.low)
            quality+=0.34-0.94*density-2.6*hole+0.90*answer
            quality-=0.68*max(0,0.72-min(a.trust,b.trust))
            if answer>0.19 && !inLine {reason="Bass fills the break"}
        }
        if voices && !inLine && a.first.voice<0.12 && b.first.voice>0.32 {
            quality+=0.32;reason="Vocal gap for entry"
        } else if voices && !inLine && a.first.voice>0.4 && b.first.voice<0.1 && b.second.voice<0.1 {
            quality+=0.22;reason="Two bars under the vocal"
        }
        return Match(at:w.at,quality:quality,reason:reason)
    }

    func ranked(_ b:ScoredSide,words:[Word],at entry:Double)->[Match] {
        guard !windows.isEmpty else{return []}
        let guide=VocalPhrases(b,words),passage=Passage(b,guide,at:entry)
        let inLine=guide.seam(entry).midLine
        var grades=[(score:Double,fit:Match)]()
        grades.reserveCapacity(windows.count)
        for w in windows {
            let fit=Self.grade(w,against:passage,inLine:inLine)
            // Spread near ties so a dozen cards don't expire at once.
            // A clear vocal opportunity still takes priority over variety.
            let load=Double(loads[w.at,default:0])
            let crowd=0.37*load/(load+5)
            grades.append((w.merit+fit.quality-crowd,fit))
        }
        return grades.sorted{$0.score==$1.score ? $0.fit.at<$1.fit.at:$0.score>$1.score}.map(\.fit)
    }
    mutating func reserve(_ at:Double) {loads[at,default:0]+=1}
}
