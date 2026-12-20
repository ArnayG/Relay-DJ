import AppKit

/// All times are in the chosen vocal recording, including the caption offset.
/// A seek can reconstruct any moment directly. A loop replays the same action.
struct LyricMoment {
    enum Act:String, CaseIterable {
        case release, tumble, detonate, halo, disco, clink, dial, shutter, iris, tears
        case heart, split, pulse, ignite, lightning, rain, snow, moon, sunrise, stars
        case planet, flight, space, tide, bloom, rings, key, clock, coins, paper
        case crown, jewel, doors, dice, vinyl, radio, meters, bounce, fall, spin
        case stop, rewind, drive, city, neon, balloons, kiss, echo, butterflies, dream
    }
    let act:Act
    let start,hit,end:Double
    let marks:[Double]
    let seed:UInt32

    /// Word onsets are actual source marks. A long pause must never be
    /// inferred to be the next syllable of a hook from another verse.
    private struct Match {
        let act:Act,score:Int,first:Int,last:Int
    }

    static func score(_ lines:[Caption])->[LyricMoment] {
        let words=lines.flatMap(\.words).filter {
            $0.start.isFinite && $0.end.isFinite && $0.start>=0 && $0.end>$0.start
        }
        guard !words.isEmpty else{return []}
        let tokens=words.map {w in
            let token=LyricPhrases.token(w.word)
            return ["offoff","offoffoff","offoffoffoff"].contains(token) ? "off":token
        }
        var candidates=[Match]()
        let rules=LyricPhrases.rules
        for (i,word) in words.enumerated() {
            guard word.confidence>=0.4,let possible=rules[tokens[i]] else{continue}
            for rule in possible {
                let a=i+1-rule.pattern.count
                guard a>=0 else{continue}
                var ok=true
                for j in a...i {
                    if tokens[j] != rule.pattern[j-a] || words[j].confidence<0.4 ||
                        (j>a && (words[j].start-words[j-1].end>0.91 || words[j].start<words[j-1].start)) {
                        ok=false;break
                    }
                }
                if !ok || (a==i && word.confidence<0.53) {continue}
                if a==i && i>0 {
                    let before=tokens[i-1]
                    if rule.act == .stop && ["dont","cant","never","wont","non"].contains(before) {continue}
                    if rule.act == .fall && tokens[i]=="fall" && i+1<tokens.count && tokens[i+1]=="in" {continue}
                }
                var lead=a
                if rule.act == .release {
                    // Follow an arbitrary number of pickup repetitions across
                    // caption breaks. Keep the three most recent wind-ups.
                    while lead>0 && tokens[lead-1]=="off" && a-lead<2 &&
                            words[lead].start-words[lead-1].start<=1.05 &&
                            words[lead].start-words[lead-1].end<=0.91 {lead-=1}
                }
                let tail=i+1==words.count || words[i+1].start-word.end>=0.22
                var weight=rule.weight+(i-lead)*5+(tail ? 3:0)
                if rule.act == .release && a-lead==2 {
                    let x=words[a-1].start-words[lead].start,y=words[a].start-words[a-1].start
                    if min(x,y)>0.12 && abs(x-y)<0.15*max(x,y) {weight+=9}
                }
                if word.confidence>=0.75 {weight+=4}
                if word.end-word.start>0.38 {weight+=1}
                let repeated=lead>0 && tokens[lead-1]==tokens[i] && word.start-words[lead-1].end<0.58
                if repeated && a==i {weight-=4}
                candidates.append(Match(act:rule.act,score:weight,first:lead,last:i))
                break
            }
        }
        // Protect specific hooks before competing for space with generic
        // nouns. A long chorus has breathing room between scene changes.
        candidates.sort {a,b in a.score==b.score ? a.last<b.last:a.score>b.score}
        var chosen=[LyricMoment]()
        for cue in candidates {
            let w=words[cue.last],t=w.start
            let tooClose=chosen.contains{other in
                if other.act==cue.act {return abs(other.hit-t)<(cue.act == .release ? 12:38)}
                return abs(other.hit-t)<(cue.score>=16 ? 9:15)
            }
            if tooClose {continue}
            let stamps=words[cue.first...cue.last].map(\.start)
            let windup=cue.act == .release ? 3.75:2.65
            let begin=max(0,t-windup,min(t-1.85,stamps[0]-0.83))
            var seed=UInt32(truncatingIfNeeded:cue.last+1)
            for x in tokens[cue.last].utf8 { seed=(seed ^ UInt32(x)) &* 16777619 }
            let tail=cue.act == .release ? 4.28:3.42+min(w.end-t,0.58)
            chosen.append(LyricMoment(act:cue.act,start:begin,hit:t,end:t+tail,marks:stamps,seed:seed))
        }
        return chosen.sorted{$0.hit<$1.hit}
    }

    static func playing(_ score:[LyricMoment],at t:Double)->LyricMoment? {
        var i=0,j=score.count
        while i<j {
            let mid=(i+j)/2
            if score[mid].start<=t {i=mid+1} else {j=mid}
        }
        guard i>0,t<score[i-1].end else{return nil}
        return score[i-1]
    }
}

/// Only the caption source being sung is read. The future score is compiled
/// on a worker once per immutable array. An in-memory score retains its array
/// to keep the identity comparison valid while the lyric source is replaced.
final class LyricMoments {
    private let worker=DispatchQueue(label:"relay.moments",qos:.utility)
    private final class Book:@unchecked Sendable {
        let track:String,lines:[Caption]
        var score=[LyricMoment]()
        init(_ track:String,_ lines:[Caption]) {self.track=track;self.lines=lines}
        func matches(_ track:String,_ lines:[Caption])->Bool {
            guard track==self.track,lines.count==self.lines.count else{return false}
            return self.lines.withUnsafeBufferPointer{old in lines.withUnsafeBufferPointer{old.baseAddress==$0.baseAddress}}
        }
    }
    private var books=[Book]()

    func cue(lines:[Caption],at t:Double,track:String)->LyricMoment? {
        guard !lines.isEmpty,t.isFinite else{return nil}
        if let book=books.first(where:{$0.matches(track,lines)}) {
            return LyricMoment.playing(book.score,at:t)
        }
        let book=Book(track,lines)
        books.append(book)
        if books.count>4 {books.removeFirst()}
        worker.async {
            let score=LyricMoment.score(book.lines)
            DispatchQueue.main.async{book.score=score}
        }
        return nil
    }
}

extension LyricMoment {
    // Verbs direct camera movement and light. Each family has a different
    // spatial construction. The final two values steer tilt and velocity.
    enum Film:Int,CaseIterable {case rift, gauze, eclipse, estuary, drift, corona, facets, undertow}
    var direction:(Film,Int,Int,Float,Float) {
        switch act {
        case .release:return (.rift,0x4864cb,0xffbd86,0.06,1)
        case .split:return (.rift,0x912858,0x9bd5fc,-0.55,0.72)
        case .shutter:return (.rift,0x677081,0xfff3dd,1.57,-1.48)
        case .doors:return (.rift,0x48605a,0xffaf66,1.45,0.53)
        case .stop:return (.rift,0x6c639e,0xdedfff,0,-0.36)
        case .lightning:return (.rift,0x485481,0xc6edff,1.09,1.75)
        case .dream:return (.gauze,0x6654bc,0xfdbeab,0.2,0.34)
        case .butterflies:return (.gauze,0x137c82,0xecc0ff,-0.34,0.83)
        case .paper:return (.gauze,0x436182,0xf2dbbb,0.9,-0.91)
        case .kiss:return (.gauze,0xb4416b,0xffcb88,-0.14,-0.54)
        case .flight:return (.gauze,0x426fc5,0xc9ebda,0.63,1.35)
        case .radio:return (.gauze,0x2d5b93,0xf09565,-0.44,1.6)
        case .moon:return (.eclipse,0x2b579f,0xc5e3f3,-0.24,0.4)
        case .planet:return (.eclipse,0x8a3c34,0xffc168,0.39,-0.73)
        case .halo:return (.eclipse,0x806353,0xeddbb3,0.1,0.61)
        case .sunrise:return (.eclipse,0xe5461d,0xffd6a1,-0.06,0.78)
        case .iris:return (.eclipse,0x337760,0x98d1ff,0.8,-1.34)
        case .crown:return (.eclipse,0xe86e2f,0xffecac,0.61,0.78)
        case .rain:return (.estuary,0x3660ab,0xa9ccc6,1.44,-1.25)
        case .tears:return (.estuary,0x238297,0xdad7ff,1.23,-0.56)
        case .tide:return (.estuary,0x006a84,0xa5f5ea,0.08,0.7)
        case .clink:return (.estuary,0x9c6829,0xffedad,-0.81,1.2)
        case .echo:return (.estuary,0x403989,0x79c4ff,-0.16,-0.74)
        case .vinyl:return (.estuary,0x795784,0x80d2c0,0.72,0.95)
        case .tumble:return (.drift,0x8f4461,0xffbe89,0.67,-1.53)
        case .snow:return (.drift,0x4f7792,0xb4d6ff,-0.27,-0.45)
        case .stars:return (.drift,0x4752a1,0xffdfb3,0.36,0.66)
        case .space:return (.drift,0x51338f,0x9fe7f0,1.03,1.05)
        case .fall:return (.drift,0x3a5271,0xe9b0a7,1.51,-1.28)
        case .balloons:return (.drift,0x933e72,0xf0cf8a,1.4,0.66)
        case .heart:return (.corona,0x901742,0xffac7a,0.34,0.6)
        case .detonate:return (.corona,0xec551c,0xffd8a6,0.75,1.85)
        case .pulse:return (.corona,0x4a39a8,0xffa4de,0.16,1.2)
        case .ignite:return (.corona,0xc82813,0xffb627,1.48,0.91)
        case .bloom:return (.corona,0xac357f,0xffdaa0,-0.38,-0.55)
        case .bounce:return (.corona,0x008e86,0xdce7aa,-0.68,1.52)
        case .disco:return (.facets,0x9c539c,0xffcb72,0.49,1.06)
        case .jewel:return (.facets,0x0e8a92,0xaeeafd,-0.2,0.64)
        case .coins:return (.facets,0xb68038,0xffdb8f,-1.18,-0.87)
        case .dice:return (.facets,0xa63543,0xeccea7,0.88,-1.44)
        case .meters:return (.facets,0x2e76b2,0x8fffda,1.43,1.68)
        case .city:return (.facets,0x37428c,0xeb8743,0.04,0.45)
        case .neon:return (.facets,0xb71570,0x74e3ff,-0.45,1.32)
        case .dial:return (.undertow,0x267969,0xb5e88d,0.67,0.6)
        case .rings:return (.undertow,0xb36631,0xffe3a5,-0.5,0.45)
        case .key:return (.undertow,0x4a6083,0xf9b96d,1.32,-0.77)
        case .clock:return (.undertow,0x354785,0x9fd1ec,0,-0.43)
        case .spin:return (.undertow,0x45489a,0xc889da,0.88,1.64)
        case .rewind:return (.undertow,0x975584,0x7ed3cf,0.14,-1.85)
        case .drive:return (.undertow,0x394991,0xfda572,0.2,1.22)
        }
    }

    func opacity(at t:Double)->Double {
        let x=max(0,min(1,(t-start)/0.98,(end-t)/1.4))
        return x*x*(3-2*x)
    }
    func exposure(at t:Double,tint:Int?)->StageFilm.Look {
        let (film,dark,light,angle,rate)=direction
        func linear(_ hex:Int)->SIMD4<Float> {
            let c=SIMD4<Float>(Float(hex>>16&255),Float(hex>>8&255),Float(hex&255),0)/255
            return c*c
        }
        let local=Float(t-hit)
        // Each syllable stores a pulse of tension. Integrate the completed
        // pickups for camera travel without discontinuities at word starts.
        var pressure=0.0,advance=0.0
        for mark in marks {
            let x=t-mark
            if x >= 0 {
                pressure+=exp(-x*5.5)*(1-exp(-x*55))
                advance+=1-exp(-x*6)
            }
        }
        let score=linear(dark)
        let key=score*0.82+linear(tint ?? dark)*0.18
        return StageFilm.Look(lens:.init(angle,rate,Float(min(1.3,pressure)),Float(advance)),
            key:key,fill:linear(light),air:.init(Float(film.rawValue),Float(seed&0xffffff)/16777216,local,Float(opacity(at:t))))
    }
}
