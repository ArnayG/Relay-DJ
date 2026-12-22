import AVFoundation

/// Match both sides before an offer is made. Use only cached measurements
/// and bound the cue search to keep it off the audio thread.
struct PitchArrange {
    static let style=36
    let plan:PitchFingering
    var hit:Double {plan.hit}
    var bar:LeadPhrase {plan.phrase}
    var why:String {"One "+(bar.part == .bass ? "bass":"key")+" hit • "+bar.description+" at"}
    static let unavailable="No clean one-cue fit here • try a different phrase"

    static func source(_ a:ScoredSide,start:Double,part:LeadPhrase.Part,
                       from aCents:Double,to bCents:Double,earliest:Double=0)->PitchCues {
        PitchCues(a.stem?.lead,at:start,beat:a.beat,part:part,aCents:aCents,bCents:bCents,
                  earliest:max(earliest,a.heardFrom))
    }
    static func ready(_ a:ScoredSide,exit:Double)->Bool {
        guard a.known,let map=a.map,a.stem?.frames==a.frames,a.stem?.lead != nil else{return false}
        let first=exit-16*a.beat
        return first>=a.position+0.60*a.speed && exit<a.length &&
            map.density(at:first+4*a.beat,beats:8)>0.36 && map.density(at:first+12*a.beat,beats:4)>0.29
    }
    /// Phrase protection can move A after the initial search. Validate the
    /// new window before promising anything or spending time preparing it.
    static func confirmed(_ e:Edit,automatic:Bool,earliest:Double=0)->PitchFingering? {
        guard e.kind==style,[2,4].contains(e.bars),abs(e.unit/e.b.beat-1)<0.002,
              let sheet=e.b.stem?.lead else{return nil}
        let cues=source(e.a,start:e.start,part:e.b.pitchPart,from:e.a.cents,to:e.b.cents,earliest:earliest)
        return cues.match(sheet,at:e.hit,beat:e.b.beat,bars:e.bars,fixed:true,automatic:automatic)
    }

    static func choose(_ b:ScoredSide,cues:PitchCues,preferred:Double,hints:EntryHints,words:[Word],
                       limit:Double,fixed:Bool=false,bars:Int=4,automatic:Bool=true)->Self? {
        guard !cues.empty,b.known,let sheet=b.stem?.lead,[2,4].contains(bars) else{return nil}
        let map=b.map
        let voice=VocalPhrases(b,words)
        let top=min(limit,b.length-4*b.beat-0.16)
        var times=[preferred]
        if !fixed,let map {
            if let drop=hints.drop {times.append(drop)}
            times+=hints.saved+hints.pads
            times+=map.boundaries(from:0,through:max(0,top)).prefix(16).map(\.at)
            // The hook may start on either side of a drop. A measured
            // musical cue can win, but never slide a user's pinned entry.
            let seeds=Array(times.prefix(4))
            for cue in seeds {
                for n in [-4,-2,-1,1,2,4,8] {times.append(cue+Double(n*4)*b.beat)}
            }
            // The clearest statement of a riff often precedes the busiest
            // drop. Check real bar starts while respecting lyric seams.
            if let pulses=map.barPulses,!pulses.isEmpty {
                times+=pulses.lazy.filter{$0>=0 && $0<=top}.prefix(84)
            }else if b.beat>0 && top>0 {
                let anchor=b.grid.truncatingRemainder(dividingBy:4*b.beat)
                times+=stride(from:anchor,through:top,by:4*b.beat).prefix(84)
            }
        }
        var seen=Set<Int>(),best=0.0,pick:Self?
        for at in times where at>=0 && at<=top {
            guard at.isFinite,seen.insert(Int((at*50).rounded())).inserted else{continue}
            if !fixed,let map {
                guard map.density(at:at,beats:4)>0.40,map.density(at:at,beats:2)>0.32 else{continue}
            }
            guard let plan=cues.match(sheet,at:at,beat:b.beat,bars:bars,fixed:fixed,automatic:automatic) else{continue}
            let hit=plan.hit,phrase=plan.phrase,seam=voice.seam(plan.hit)
            guard fixed || !seam.midLine else{continue}
            let score=1.16*phrase.quality+0.24*plan.merit+min(0.12,seam.quality*0.033)
                + 0.083*hints.bonus(hit,b.beat)+(at==preferred ? 0.080:0)-min(0.20,0.0025*abs(preferred-hit))
            if score>best || fixed {best=score;pick=Self(plan:plan)}
        }
        return pick
    }
}
