import Foundation

/// A delay throw made from the complete final word. Keep the dry phrase
/// on A, then play only the isolated voice into actual gaps on B's grid.
/// All measurements are from the existing word, vocal and beat caches.
struct WordEcho:Equatable,Codable {
    struct Tail:Equatable,Codable {
        let attack,stop,exit:Double
        var pickup:Double?
        var length:Double {stop-attack}
        var fade:Double {min(0.055,(exit-stop)*0.76)}
        var release:Double {exit-fade*0.5}

        static func read(_ guide:VocalPhrases,at exit:Double)->Self? {
            if let whole=single(guide,at:exit) {return whole}
            // The singer can resolve a beat before the handoff. Let the
            // original word finish and play it once into that empty beat.
            // A pickup, breath, or second voice in the way vetoes the tap.
            let at=exit-guide.beat
            guard at>0,let earlier=single(guide,at:at),
                  earlier.length<=0.78*guide.beat,at-earlier.stop>=0.065,
                  !guide.active(at-0.018,exit+0.045),!guide.lyricEdge(exit).breaksLine else{return nil}
            return Self(attack:earlier.attack,stop:earlier.stop,exit:exit,pickup:at)
        }
        private static func single(_ guide:VocalPhrases,at exit:Double)->Self? {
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

    // A saved show keeps timings only. Check both recordings and the
    // complete pattern before replaying it or rebuilding a transition.
    func matches(exit:Double,entry:Double,beatA:Double,beatB:Double,
                 rateA:Double,rateB:Double,until:Double)->Bool {
        if let pickup=tail.pickup {
            guard pickup.isFinite,abs(exit-pickup-beatA)<0.002,
                  tail.length<=0.78*beatA,pickup-tail.stop>=0.065 else{return false}
        }
        let gap=(tail.pickup ?? tail.exit)-tail.stop
        guard [exit,entry,beatA,beatB,rateA,rateB,until,tail.attack,tail.stop,tail.exit,hit].allSatisfy(\.isFinite),
              beatA>0,beatB>0,rateA>0,rateB>0,tail.attack>=0,hit>=0,
              abs(exit-tail.exit)<0.002,abs(entry-hit)<0.002,hit+4*beatB<=until,
              (0.115...0.65).contains(tail.length),tail.length<=1.2*beatA,
              gap>=0.03199,gap<=min(0.42,0.82*beatA)+0.00001,
              tail.attack>=tail.exit-8*beatA,tail.length*rateB/rateA<beatB*0.88,
              (2...3).contains(taps.count),let first=taps.first,first==0.5 || first==1 else{return false}
        return taps.enumerated().allSatisfy{index,at in at==first+Double(index)}
    }

    /// A single piece of lettering stays up for the whole reply. The
    /// camera stays on B, and B's own lead always gets the screen back.
    /// Neither recording's lyric sheet needs to be copied or rewritten.
    struct Reply {
        let tail:Tail,first:Double,last:Double,accent:Double
        var onSource=false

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
        let accent=level(tap)*clamp(1-elapsed/(0.47*beat))
        return Reply(tail:tail,first:start,last:end,accent:accent)
    }
    func pickup(at now:Double)->Reply? {
        guard let at=tail.pickup,now>=at,now<at+tail.length else{return nil}
        return Reply(tail:tail,first:at,last:at+tail.length,accent:0.40*clamp(1-(now-at)/tail.length),onSource:true)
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
                     exits:[Double],preferred:Double,hints:EntryHints,maxHit:Double = .infinity,
                     nearExit:Double?=nil,fixed:Bool=false)->Self? {
        guard let voice=a.stem,let x=a.map,let y=b.map,b.stem != nil,
              a.known,b.known,voice.frames==a.frames,b.stem?.frames==b.frames else{return nil}
        let limit=min(maxHit,fixed ? b.length:min(b.length*0.60,b.length-35))
        var entries=[preferred]
        guard limit>=0 else{return nil}
        if !fixed {
            entries+=hints.saved+hints.pads
            for offset in [-4,-8,4,8,-16] {entries.append(preferred+Double(offset)*b.beat)}
            entries+=y.boundaries(from:0,through:limit).prefix(14).map(\.at)
        }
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
                let distance=nearExit.map{0.095*abs(exit-$0)} ?? (0.008*(exit-a.position))
                let merit=power+low*0.65+0.49*lift+0.4*hints.bonus(t,b.beat)+anchor
                    + 0.11*Double(taps.count)-0.015*abs(t-preferred)-distance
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
    func level(_ index:Int)->Double {
        if index<0 {return 0.5}
        return Self.gain(index)*(tail.pickup==nil ? 1:0.70)
    }
    // Elapsed is in the receiving file's seconds. Use the two measured
    // beat lengths so a tempo change doesn't move the board indicators.
    func step(elapsed:Double,landing:Double,beatA:Double,beatB:Double,
              rateA:Double,rateB:Double)->String {
        let since=elapsed-landing
        if since<0 {
            let at=tail.exit+since*rateA/rateB
            if let pickup=tail.pickup,at>=pickup {return "A · Pickup"}
            if at>=tail.attack {return "A · Last word"}
            return at<tail.exit-4*beatA ? "Keep A’s lead":"Catch the last word"
        }
        guard let final=taps.last,since<final*beatB+tail.length*rateB/rateA else{return "B · Release"}
        guard let index=taps.lastIndex(where:{since>=$0*beatB}) else{return "B · Downbeat"}
        return "B · Reply \(index+1) / \(taps.count)"
    }
}
