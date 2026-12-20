import AVFoundation

/// Eight observations at eighth-note spacing. A rest is intentional. The
/// numbers are B's source MIDI notes, before its live rate/key correction.
struct PitchBar {
    let slots:[Int?],quality:Double
    let measured:Bool
    var notes:[Int] {slots.compactMap{$0}}
    var count:Int {Set(notes).count}

    // Ignore the initial kick. Vote over the body of each subdivision. A single
    // bright onset, a held root and octave-tracking errors are not melodies.
    static func measured(_ point:(Double)->(Double,Double)?)->Self? {
        var slots=[Int?](),certainty=0.0
        for i in 0..<8 {
            var votes=[Int:(hits:Int,weight:Double)]()
            for u in [0.075,0.147,0.22,0.29,0.37,0.44] {
                guard let (midi,weight)=point(Double(i)*0.5+u),
                      (25...84).contains(midi),abs(midi-midi.rounded())<=0.38,weight>0 else{continue}
                let id=Int(midi.rounded()),old=votes[id] ?? (0,0)
                votes[id]=(old.0+1,old.1+weight)
            }
            let best=votes.filter{$0.value.hits>=3}.max {
                $0.value.weight==$1.value.weight ? $0.key>$1.key:$0.value.weight<$1.value.weight
            }
            slots.append(best?.key)
            if let best {certainty+=Double(best.value.hits)/6}
        }
        let line=slots.compactMap{$0}
        guard line.count>=4,slots[0] != nil || slots[1] != nil,
              slots[4...].contains(where:{$0 != nil}),Set(line.map{$0%12}).count>=2,
              Set(line).count<=5,line.max()!-line.min()!<=11 else{return nil}
        let turns=zip(line,line.dropFirst()).filter{$0 != $1}.count
        guard turns>=2 else{return nil}
        let q=0.45*certainty/8+0.29*min(1,Double(turns)/4)+0.26*min(1,Double(Set(line).count-1)/3)
        return Self(slots:slots,quality:q,measured:true)
    }
    static func read(_ graph:BassMap?,at time:Double,beat:Double)->Self? {
        guard let graph,time>=0,beat>0,time+beat*4<graph.duration else{return nil}
        return measured { offset in
            let p=graph.sample(time+offset*beat)
            guard p.confidence>=0.52,p.bass>=0.145 else{return nil}
            return (p.pitch,p.confidence*p.bass)
        }
    }
    /// Explicit pad edits can also answer a key when the target has no
    /// repeating motif. This path is never used to qualify a recommendation.
    static func cadence(_ key:String?)->Self? {
        guard let key,let k=NoteKey(key) else{return nil}
        let root=48+k.root,third=root+(k.minor ? 3:4)
        return Self(slots:[root,nil,third,root+7,nil,third,root+2,root],quality:0,measured:false)
    }
}

/// Only compact cached measurements are accessed by the recommender, the
/// Mac's MIX NOW button and the set planner. Sample analysis is a render job.
struct PitchArrange {
    static let style=36
    let hit:Double,bar:PitchBar
    var why:String {"Play the \(bar.count)-note bass hook on pads at"}

    // Scan at most a few bars of A, never a decoded track. Prefer source
    // material the listener just heard, with a sustained pitch for sampling.
    static func source(_ graph:BassMap?,from:Double,until:Double)->Double? {
        guard let graph,from>=0,until-from>=0.16,until<=graph.duration+0.01 else{return nil}
        var best=0.0,at:Double?
        for t in stride(from:from,through:until-0.16,by:0.045) {
            let mid=graph.sample(t+0.08)
            guard mid.confidence>0.56,mid.bass>0.17,(26...70).contains(mid.pitch) else{continue}
            let a=graph.sample(t+0.022),b=graph.sample(t+0.143)
            guard min(a.confidence,b.confidence)>0.40,min(a.bass,b.bass)>0.10,
                  abs(a.pitch-mid.pitch)<=0.50,abs(b.pitch-mid.pitch)<=0.50 else{continue}
            let score=mid.confidence*mid.bass+min(a.confidence,b.confidence)*0.24+mid.brightness*0.12
            if score>best {best=score;at=t}
        }
        return at
    }
    static func ready(_ a:ScoredSide,exit:Double)->Bool {
        guard a.known,let map=a.map,a.stem?.frames==a.frames,
              let graph=a.bassMap,graph.frames==a.frames else{return false}
        let first=exit-16*a.beat
        guard first>=a.position+0.60*a.speed,exit<a.length,
              map.density(at:first+4*a.beat,beats:8)>0.36,
              map.density(at:first+12*a.beat,beats:4)>0.29 else{return false}
        return source(graph,from:max(0,first-4*a.beat),until:first+4*a.beat) != nil
    }

    static func choose(_ b:ScoredSide,preferred:Double,hints:EntryHints,words:[Word],
                       limit:Double,fixed:Bool=false)->Self? {
        guard b.known,let map=b.map,let graph=b.bassMap,graph.frames==b.frames else{return nil}
        let voice=VocalPhrases(b,words)
        let top=min(limit,b.length-4*b.beat-0.16)
        var times=[preferred]
        if !fixed {
            if let drop=hints.drop {times.append(drop)}
            times+=hints.saved+hints.pads
            times+=map.boundaries(from:0,through:max(0,min(top,b.position+52))).prefix(9).map(\.at)
            // A riff often answers a one-bar pickup. Only move to another
            // downbeat, and never alter a manually chosen entry.
            times+=times.prefix(5).map{$0+4*b.beat}
        }
        var seen=Set<Int>(),best=0.0,pick:Self?
        for at in times where at>=0 && at<=top {
            guard seen.insert(Int((at*100).rounded())).inserted,
                  map.density(at:at,beats:4)>0.47,map.density(at:at,beats:2)>0.38,
                  let bar=PitchBar.read(graph,at:at,beat:b.beat) else{continue}
            let seam=voice.seam(at)
            guard fixed || !seam.midLine else{continue}
            let score=bar.quality+min(0.20,seam.quality*0.05)+0.16*hints.bonus(at,b.beat)
                + (at==preferred ? 0.22:0)-min(0.23,0.003*abs(preferred-at))
            if score>best || fixed {best=score;pick=Self(hit:at,bar:bar)}
        }
        return pick
    }
}
