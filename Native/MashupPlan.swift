import Foundation

// The clocks are in source seconds until the two downbeats are aligned.
// From that point onward both decks share the same beat numbers.
struct MashupPlan {
    let start:Double,entry:Double
    let sections:[Section]
    let beats:Int,destination:Int

    struct Section {
        let beat:Int
        let a:[Double],b:[Double]  // vocals, drums, bass, remaining instruments
        let label:String

        func title(reversed:Bool)->String {
            guard reversed else{return label}
            // Only deck letters are capitalized in the generated labels.
            return String(label.map{ $0=="A" ? "B":$0=="B" ? "A":$0 })
        }
    }

    private static let group=8,minimum=32,tail=10

    // Short, beat-relative measurements, independent of the current faders.
    // An inactive singer gets no preference just for owning the vocal stem.
    private struct Phrase {
        let level:Double,voice:Double,drums:Double,bass:Double,body:Double
        let singingAcross:Bool
        init(_ side:SongSide,_ at:Double) {
            let end=at+Double(group)*side.beat
            let level=clamp(side.map?.density(at:at,beats:group) ?? 0)
            let voice=side.stem?.voiced(at,end) ?? 0
            let left=side.stem?.voiced(at-side.beat*0.7,at) ?? 0
            let right=side.stem?.voiced(at,at+side.beat*0.7) ?? 0
            singingAcross=min(left,right)>0.35
            let low=clamp(side.map?.bass(at:at,beats:group) ?? 0)
            var drums=0.65*level+0.35*low,bass=low
            if let map=side.bassMap {
                var kick=0.0,hats=0.0,notes=0.0
                for i in 0..<group {
                    var peak=0.0
                    for j in 0..<8 {
                        let t=at+(Double(i)+Double(j)/8)*side.beat
                        let point=map.sample(t)
                        peak=max(peak,point.kick)
                        hats+=point.hats
                        notes+=point.bass*(0.65+0.35*point.confidence)
                    }
                    kick+=peak
                }
                drums=clamp((0.78*kick+0.52*hats/8)/Double(group))
                bass=clamp(1.65*notes/Double(group*8))
            }
            self.level=level;self.voice=voice;self.drums=drums;self.bass=bass
            body=level*(1-0.19*voice-0.18*drums-0.10*bass)
        }
    }

    private struct Cue {
        let at:Double,score:Double,room:Double
        let opening:[Phrase]
    }

    // Prefer a nearby phrase change, but supply ordinary downbeats for
    // material with no detected arrangement changes (e.g. a drum intro).
    private static func cues(_ side:SongSide,hints:EntryHints?,manual:Bool=false)->[Cue] {
        guard let map=side.map else{return []}
        let lead=hints==nil
        let first=lead ? side.position+1.05*side.speed:0
        let last=side.length-Double(minimum+tail)*side.beat
        guard first<=last else{return []}
        let searchEnd=lead ? first+12*side.beat:max(side.position+32*side.beat,side.length*0.55)
        let end=min(last,searchEnd)
        var marks=[(Double,Double)]()
        if manual {
            guard side.position>=first,side.position<=last else{return []}
            marks=[(side.position,0)]
        }else{
            for mark in map.boundaries(from:first,through:end) {
                marks.append((mark.at,min(1,mark.weight)+0.32*(lead ? -mark.rise:mark.rise)))
            }
            if let hints {
                let saved=hints.saved+hints.pads+(hints.drop.map{[$0]} ?? [])
                for p in saved where p>=first && p<=last {marks.append((p,0.14))}
            }
            let bar=4*side.beat
            let origin=side.grid+ceil((first-side.grid)/bar)*bar
            let step=lead ? bar:4*bar
            for p in stride(from:origin,through:end,by:step) {marks.append((p,0))}
        }
        var candidates=[(Double,Double)]()
        for (at,weight) in marks {
            let distance=abs(at-side.position)/side.beat
            let preference=hints?.bonus(at,side.beat) ?? 0
            let room=(side.length-at)/side.beat
            let level=clamp(map.density(at:at,beats:16))
            let runway=min(1,(room-Double(minimum+tail))/112)
            let delay=lead ? 0.044*distance:min(0.42,0.003*distance)
            let arrival=0.39*weight+0.34*preference
            candidates.append((at,arrival+0.36*level+0.47*runway-delay))
        }
        candidates.sort { lhs,rhs in
            if lhs.1==rhs.1 {return lhs.0<rhs.0}
            return lhs.1>rhs.1
        }
        var result=[Cue]()
        for (at,score) in candidates {
            if result.contains(where:{abs($0.at-at)<0.2*side.beat}) {continue}
            let preview=(0..<4).map{Phrase(side,at+Double($0*group)*side.beat)}
            guard preview.contains(where:{$0.level>0.23}) else{continue}
            result.append(Cue(at:at,score:score,room:(side.length-at)/side.beat,opening:preview))
            if result.count >= (lead ? 6:24) {break}
        }
        return result
    }

    // Each bit selects the owner of a stem. Neither 0000 nor 1111 is a
    // duet. For unrelated keys, the vocal, bass and harmony stay together.
    private struct Parts {
        let mask:Int
        func fromB(_ lane:Int)->Bool {mask & (1 << lane) != 0}

        func quality(_ x:Phrase,_ y:Phrase)->Double {
            let voice=fromB(0) ? y.voice:x.voice
            let drums=fromB(1) ? y.drums:x.drums
            let bass=fromB(2) ? y.bass:x.bass
            let body=fromB(3) ? y.body:x.body
            var a=0.0,b=0.0
            for (i,power) in [voice,drums,bass,body].enumerated() {
                if fromB(i) {b+=power}else{a+=power}
            }
            let balance=min(1,min(a,b))
            // Soloing a silent vocalist (or a drumless breakdown) would
            // effectively put the listener back on a single deck.
            let missing=max(0,0.25-balance)*4
            let deficit=max(0,0.38-drums)+max(0,0.22-bass)
            let backing=fromB(1)==fromB(2) ? 0.11:0
            let lead=1.45*voice+body+0.78*balance
            let rhythm=1.15*drums+0.92*bass+backing
            return lead+rhythm-1.2*deficit-missing
        }

        func section(_ beat:Int,_ x:Phrase,_ y:Phrase)->Section {
            let b=(0..<4).map{fromB($0) ? 1.0:0.0}
            let a=b.map{1-$0}
            let singing=(fromB(0) ? y.voice:x.voice)>0.13
            let lead=fromB(singing ? 0:3)
            let front=(lead ? "B ":"A ")+(singing ? "vocal":"music")
            let other:String
            if fromB(1) != lead && fromB(2) != lead {other="rhythm"}
            else if fromB(1) != lead {other="drums"}
            else if fromB(2) != lead {other="bass"}
            else {other="music"}
            let label=front+" / "+(lead ? "A ":"B ")+other
            return Section(beat:beat,a:a,b:b,label:label)
        }
    }

    // Keep the strongest path to each stem assignment. A longer hold makes
    // a new answer more attractive at the next four- or eight-bar boundary.
    private struct Path {
        let score:Double,previous:Int,age:[Int]
        func moving(from:Parts,to:Parts,x:Phrase,y:Phrase,group index:Int,stagger:Bool)->Double {
            let flipped=from.mask ^ to.mask
            let down=index%4==0
            var value=score
            if flipped != 0 {
                value-=index%2==1 ? 0.78:down ? 0.04:0.27
                // Preserve a recognizable part across each handoff. For
                // unrelated keys a backing swap must travel with its lead.
                let changes=flipped.nonzeroBitCount
                if stagger && changes==4 {return -Double.infinity}
                if stagger && flipped==0b1110 && max(x.voice,y.voice)<0.13 {return -Double.infinity}
                if changes>2 {value-=stagger ? 0.75:0.36}
            }
            for lane in 0..<4 {
                if from.fromB(lane)==to.fromB(lane) {
                    if age[lane]>=4 {value-=0.065*Double(min(age[lane]-3,6))}
                    continue
                }
                let vocal=lane==0,bass=lane==2
                value-=age[lane]<2 ? 0.64:0.12
                if vocal && (x.singingAcross || y.singingAcross) {value-=1.22}
                if bass && !down {value-=0.20}
                if down && age[lane]>=4 {value+=vocal ? 0.47:0.23}
            }
            return value
        }
    }

    private static func arrange(_ parts:[Parts],_ a:[Phrase],_ b:[Phrase],destination:Int)->[Section] {
        var table=[[Path]]()
        for j in a.indices {
            let x=a[j],y=b[j]
            var paths=[Path]()
            for target in parts {
                let fit=target.quality(x,y)
                if j==0 {
                    let opener=(target.fromB(0) ? -0.64:0.35)+(target.fromB(1) ? 0.38:0)
                    paths.append(Path(score:fit+opener,previous:0,age:[1,1,1,1]))
                    continue
                }
                var best = -Double.infinity,previous=0
                for (i,path) in table[j-1].enumerated() {
                    let trial=path.moving(from:parts[i],to:target,x:x,y:y,group:j,stagger:parts.count>2)
                    if trial>best {best=trial;previous=i}
                }
                let old=table[j-1][previous],source=parts[previous]
                let age=(0..<4).map{ source.fromB($0)==target.fromB($0) ? old.age[$0]+1:1 }
                let landing=j==a.count-1 && target.fromB(0)==(destination==1) ? 0.48:0
                paths.append(Path(score:best+fit+landing,previous:previous,age:age))
            }
            table.append(paths)
        }
        guard let last=table.last,var state=last.indices.max(by:{last[$0].score<last[$1].score}) else{return []}
        var choices=[Int](repeating:0,count:a.count)
        for j in a.indices.reversed() {choices[j]=state;state=table[j][state].previous}
        var sections=[Section]()
        for j in choices.indices {
            let section=parts[choices[j]].section(j*group,a[j],b[j])
            if j==0 || choices[j] != choices[j-1] || section.label != sections.last?.label {
                sections.append(section)
            }
        }
        return sections
    }

    static func choose(_ a:SongSide,_ b:SongSide,hints:EntryHints,
                       manual:Bool=false,compatible:Bool=true)->Self? {
        for side in [a,b] {
            guard side.known,side.beat.isFinite,(0.25...1.5).contains(side.beat),
                  side.speed.isFinite,side.speed>0,side.grid.isFinite,side.position.isFinite,
                  side.position>=0,side.position<side.length,side.map != nil else{return nil}
        }
        guard abs(a.beat/a.speed-b.beat/b.speed)<0.002 else{return nil}
        let parts=(compatible ? Array(1...14):[2,13]).map{Parts(mask:$0)}
        let lead=cues(a,hints:nil),layer=cues(b,hints:hints,manual:manual)
        var best = -Double.infinity,choice:(Cue,Cue)?
        for first in lead {
            for second in layer {
                var score=first.score+second.score
                for j in first.opening.indices {
                    let x=first.opening[j],y=second.opening[j]
                    let mix=parts.reduce(0.0){max($0,$1.quality(x,y))}
                    score+=0.25*mix+0.08*abs(x.voice-y.voice)
                    if j==0 {score+=0.15*x.voice+0.24*y.drums}
                }
                if score>best {choice=(first,second);best=score}
            }
        }
        guard let (first,second)=choice else{return nil}
        let available=min(first.room,second.room)-Double(tail)
        let count=Int(floor(available/Double(group)))
        guard count*group>=minimum else{return nil}
        let destination=second.room+4>=first.room ? 1:0
        let x=(0..<count).map{Phrase(a,first.at+Double($0*group)*a.beat)}
        let y=(0..<count).map{Phrase(b,second.at+Double($0*group)*b.beat)}
        let plan=arrange(parts,x,y,destination:destination)
        guard !plan.isEmpty else{return nil}
        return Self(start:first.at,entry:second.at,sections:plan,beats:count*group,destination:destination)
    }
}
