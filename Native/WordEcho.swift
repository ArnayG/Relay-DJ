import Foundation

/// A delay throw made from the complete final word. Keep the dry phrase
/// on A, then play only the isolated voice into actual gaps on B's grid.
/// All measurements are from the existing word, vocal and beat caches.
struct WordEcho:Equatable {
    struct Tail:Equatable {
        let attack,stop,exit:Double
        var length:Double {stop-attack}
        var fade:Double {min(0.055,(exit-stop)*0.76)}
        var release:Double {exit-fade*0.5}

        static func read(_ guide:VocalPhrases,at exit:Double)->Self? {
            let beat=guide.beat,edge=guide.lyricEdge(exit)
            guard exit.isFinite,beat>0,!edge.breaksLine,edge.pre>=0.032,
                  edge.pre<=min(0.42,0.82*beat),edge.post>=0.06,
                  let word=guide.words.last(where:{$0.start<exit && $0.confidence>=0.56}),
                  word.end<=exit-0.032,abs(exit-word.end-edge.pre)<0.012,
                  word.end-word.start>=0.115,word.end-word.start<=min(0.65,1.2*beat),
                  word.line != nil || edge.stop || edge.pre+edge.post>=max(0.30,0.68*beat) else{return nil}
            // A different sustained line beneath this ad-lib would also
            // come out of the isolated vocal. Do not sample a duet.
            guard !guide.words.contains(where:{
                $0.confidence>=0.45 && $0.start<word.start-0.015 && $0.end>word.start+0.04
            }) else{return nil}
            return Self(attack:word.start,stop:word.end,exit:exit)
        }
    }

    let tail:Tail,hit:Double
    /// Destination beats. Require a full answer and a quieter second reply.
    let taps:[Double]
    var startOfFade:Double {tail.exit-tail.fade}

    /// A single piece of lettering stays up for the whole reply. The
    /// camera stays on B, and B's own lead always gets the screen back.
    /// Neither recording's lyric sheet needs to be copied or rewritten.
    struct Reply {
        let tail:Tail,first:Double,last:Double,accent:Double

        func line(_ old:[Caption]?,over next:[Caption]?,at position:Double,sheetTime:Double?=nil)->Caption? {
            guard let old,first<=position,position<last else{return nil}
            let singer=sheetTime ?? position
            if let next,let current=Caption.current(next,at:singer,hold:0),
               next[current.index].words.contains(where:{$0.start<=singer && singer<$0.end}) {return nil}
            // Only reuse a word the DJ has allowed on the screens. Timed
            // passage fragments and newly shifted sheets may not match.
            let middle=(tail.attack+tail.stop)/2
            guard let row=Caption.current(old,at:middle,hold:0),
                  let w=old[row.index].words.first(where:{
                      abs($0.start-tail.attack)<0.035 && abs($0.end-tail.stop)<0.035
                  }) else{return nil}
            return Caption(words:[Word(word:w.word,start:first,end:last,confidence:w.confidence,line:w.line)])
        }
    }
    func reply(at now:Double,beat:Double,rateA:Double,rateB:Double)->Reply? {
        guard let first=taps.first,let last=taps.last,beat>0,rateA>0,rateB>0 else{return nil}
        let start=hit+first*beat,end=hit+last*beat+tail.length*rateB/rateA
        guard now>=start,now<end else{return nil}
        let tap=taps.lastIndex(where:{hit+$0*beat<=now}) ?? 0
        let elapsed=now-hit-taps[tap]*beat
        let accent=Self.gain(tap)*clamp(1-elapsed/(0.47*beat))
        return Reply(tail:tail,first:start,last:end,accent:accent)
    }

    static func pattern(_ tail:Tail,rateA:Double,guide:VocalPhrases,hit:Double,
                        rateB:Double)->[Double]? {
        let beat=guide.beat,span=tail.length/rateA*rateB
        guard span>0,span<beat*0.88,guide.available,guide.canEnter(hit),
              hit>=0,hit+4*beat+0.04<=guide.duration else{return nil}
        // Preserve the first kick. Prefer the offbeat. Move to beat two
        // only if a vocal pickup blocks the first offbeat on the new record.
        for first in [0.5,1.0] {
            var result=[Double]()
            for j in 0..<3 {
                let step=first+Double(j),at=hit+step*beat
                if guide.active(at-0.055,at+span+0.070) {break}
                result.append(step)
            }
            if result.count>=2 {return result}
        }
        return nil
    }

    static func find(_ a:ScoredSide,_ b:ScoredSide,left:VocalPhrases,right:VocalPhrases,
                     exits:[Double],preferred:Double,hints:EntryHints)->Self? {
        guard let voice=a.stem,let x=a.map,let y=b.map,b.stem != nil,
              a.known,b.known,voice.frames==a.frames,b.stem?.frames==b.frames else{return nil}
        let limit=min(b.length*0.60,b.length-35)
        var entries=[preferred]
        entries+=hints.saved+hints.pads
        for offset in [-4,-8,4,8,-16] {entries.append(preferred+Double(offset)*b.beat)}
        entries+=y.boundaries(from:0,through:limit).prefix(14).map(\.at)
        var best:Self?,high = -Double.infinity
        var checked=Set<Int>()
        entries=entries.filter{$0.isFinite && $0>=0 && $0<=limit && checked.insert(Int(($0*50).rounded())).inserted}
        for exit in exits {
            let start=exit-8*a.beat
            guard start>=a.position+2.0*a.speed,exit<a.length-0.05,
                  x.density(at:start,beats:8)>0.48,
                  let tail=Tail.read(left,at:exit),voice.voiced(tail.attack,tail.stop)>0.68,
                  voice.voiced(exit-0.025,exit+0.035)<0.67 else{continue}
            for t in entries {
                let power=y.density(at:t),low=y.bass(at:t)
                guard power>0.55,low>0.39,y.density(at:t,beats:1)>0.34,
                      let taps=pattern(tail,rateA:a.speed,guide:right,hit:t,rateB:b.speed) else{continue}
                let lift=clamp(low-y.bass(at:t-4*b.beat))
                let anchor=abs(t-preferred)<0.025 ? 0.42:0
                let merit=power+low*0.65+0.49*lift+0.4*hints.bonus(t,b.beat)+anchor
                    + 0.11*Double(taps.count)-0.015*abs(t-preferred)-0.008*(exit-a.position)
                if merit>high {high=merit;best=Self(tail:tail,hit:t,taps:taps)}
            }
        }
        return best
    }

    /// Fast, bounded fades at both edges of each excerpt. Never move the
    /// pitch or stretch a word just to make its length fit a subdivision.
    static func edge(_ time:Double,duration:Double)->Double {
        let f=clamp(min(time/0.007,(duration-time)/0.021))
        return f*f*(3-2*f)
    }
    static func gain(_ index:Int)->Double {index==0 ? 0.46:index==1 ? 0.23:0.105}
}
