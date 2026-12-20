import Foundation

struct SetPace {
    let lower,aim,upper:Double
    init(_ choice:Int) {
        switch choice {
        case 1:(lower,aim,upper)=(45,60,75)
        case 2:(lower,aim,upper)=(120,150,180)
        default:(lower,aim,upper)=(60,94,120)
        }
    }
    // Use longer sections for a developing groove, shorter cuts for a
    // densely sung hook. Round to full phrases later, against the audio.
    func ideal(_ t:Track,length:Double,phase:Double)->Double {
        let voice=(t.stem?.voicedSeconds ?? 0)/max(1,length)
        let rap=t.crates.contains("Hip-Hop")
        let club=t.crates.contains("House") || t.crates.contains("Electronic")
        let character=(club ? 0.10:0)-(rap ? 0.105:0)+0.20*(0.45-voice)
        let space=clamp((length-215)/850,-0.12,0.12)
        let breathing=0.07*sin(phase*6*pi)-0.03*sin(phase*2*pi)
        let wish=aim*(1+character+space+breathing)
        let beat=t.bpm>0 ? 60/t.bpm:0.5
        let phrase=beat*(aim<80 ? 16:32)
        let rounded=(wish/phrase).rounded()*phrase
        return min(max(25,length-3),clamp(rounded,lower,upper))
    }
}

// Search several competing show orders. Keep the actual running tempo and
// shifted key in each branch, so the next decision reflects the previous mix.
struct SetOrder {
    private struct Candidate {
        let track:Track,genres:Set<String>,length:Double,energy:Double,key:Int?,discovery:Bool
    }
    private struct Lane {
        var list=[Int](),used=Set<Int>(),score=0.0
        var bpm=0.0,key:Int?,lockedRun=0,discoveries=0
        var capacity=0.0,counts=[String:Int](),families=[Int:Int]()
    }
    private let options:[Candidate],wanted:Set<String>,pace:SetPace,seconds:Double
    private let seed:UInt64
    private let curve:SetCurve,pins:SetPins,recent:[[String]]
    init(_ tracks:[Track],lengths:[Int:Double],genres:Set<String>,pace:SetPace,seconds:Double,seed:UInt64,stars:Set<String>=[],arc:SetArc = .open,pins:SetPins=SetPins(),recent:[[String]]=[]){
        self.pins=pins;self.recent=recent
        options=tracks.compactMap{t in
            let tags=Set(t.crates)
            guard t.file != nil,let length=lengths[t.index],length>40,
                  genres.isEmpty || !genres.isDisjoint(with:tags) else{return nil}
            return Candidate(track:t,genres:tags.intersection(genres),length:length,energy:t.analysis?.energy ?? 0.64,key:t.tags?.pitch,discovery:t.discovery && !stars.contains(t.key))
        }
        curve=SetCurve(arc,tempos:options.map{$0.track.bpm})
        wanted=genres;self.pace=pace;self.seconds=seconds;self.seed=seed
    }
    private func noise(_ row:Int,_ track:Int)->Double {
        var x=seed &+ UInt64(row*4099+track) &* 0x9e3779b97f4a7c15
        x=(x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
        x=(x ^ (x >> 27)) &* 0x94d049bb133111eb
        return Double((x ^ (x >> 31)) & 0xFFFF)/65536
    }
    func plan(cancelled:()->Bool)throws->[Track] {
        let aim=max(2,Int((seconds/pace.aim).rounded()))
        let count=min(aim,options.count)
        guard count>0 else{return []}
        var lookup=[String:Int]()
        for j in options.indices {lookup[options[j].track.key]=j}
        let required=Set(pins.keys.compactMap{lookup[$0]})
        guard required.count==pins.keys.count else{throw BuildFailure("Must play • pick a genre that includes the pinned tracks")}
        guard required.count<=count else{throw BuildFailure("Choose a longer set or faster pace for \(required.count) pinned tracks")}
        let start=pins.opener.flatMap{lookup[$0]},end=pins.closer.flatMap{lookup[$0]}

        // Prefer a new route through a familiar crate. A saved set does not
        // mark songs played. Repeated openers or the same pair in order
        // simply cost more than a fresh combination.
        var reuse=[Double](repeating:0,count:options.count),firsts=Set<Int>(),lasts=Set<Int>()
        var repeated=Set<Int>()
        for (i,show) in recent.prefix(3).enumerated(){
            let keys=show.map{lookup[$0]}
            if let key=show.first,let j=lookup[key]{firsts.insert(j)}
            if let key=show.last,let j=lookup[key]{lasts.insert(j)}
            for j in keys.compactMap({$0}) {reuse[j]+=0.55/Double(i+1)}
            for (a,b) in zip(keys,keys.dropFirst()) {
                if let a,let b {repeated.insert(a*options.count+b)}
            }
        }
        // No forced genre can be a phantom left over from a missing source.
        let missing=wanted.subtracting(options.reduce(into:Set<String>()){$0.formUnion($1.genres)})
        if let name=missing.sorted().first {throw BuildFailure("No tracks available in "+name)}
        let familiar=options.filter{!$0.discovery}.count
        // Reserve familiar opening/closing records, then spread discoveries
        // through the set. Adapt when a genre has few personal recordings.
        let budget=min(options.count-familiar,max(count-familiar,Int((Double(count)*0.145).rounded())))
        // Balance an unfiltered crate by its own mix of familiar and
        // discovery material. A DJ's explicit genre request stays in charge.
        var groups=[String:Int](),family=[Int](),weights=[Double]()
        let unfamiliar=options.count-familiar
        for item in options {
            let tags=item.track.crates
            let name=tags.first(where:{$0 != "Dance" && $0 != "Electronic" && $0 != "Other"}) ?? tags.first ?? "Other"
            if groups[name]==nil {groups[name]=weights.count;weights.append(0)}
            let id=groups[name]!
            family.append(id)
            let target=item.discovery ? Double(budget)/Double(max(1,unfamiliar)):Double(count-budget)/Double(max(1,familiar))
            weights[id]+=target/Double(count)
        }
        let width=6
        let artistIDs=options.map{PairRoutine.lookup($0.track)}
        var lanes=[Lane()]
        for row in options.indices {
            if cancelled(){throw CancellationError()}
            let phase=min(1,Double(row)/Double(max(1,count-1)))
            let (target,desiredEnergy)=curve.target(phase)
            let maxRun=curve.arc.run
            var next=[Lane]()
            for line in lanes {
                var best=[(j:Int,score:Double,sync:Bool,shift:Int)]()
                let scarce=line.capacity+Double(count-row)*pace.aim<seconds*0.92
                let coverage=Set(line.counts.keys)
                let require=coverage.count<wanted.count && row>=count/2
                let must=required.subtracting(line.used)
                let availableSlots=count-row
                let choosePin = !must.isEmpty && must.count>=availableSlots
                let canClose=end.map{ k in
                    row>=count-1 && must.count==1 &&
                    wanted.isSubset(of:coverage.union(options[k].genres)) &&
                    (line.capacity+max(0,(options[k].length-5)*0.83)>=seconds || row==options.count-1)
                } ?? false
                let previous=line.list.last
                let priorFamily=previous.map{family[$0]}
                let sustained=priorFamily.map{ id in line.list.suffix(6).reversed().prefix(while:{family[$0]==id}).count } ?? 0
                for (j,item) in options.enumerated() where !line.used.contains(j) {
                    if row==0,let start,j != start {continue}
                    if let end,canClose != (j==end) {continue}
                    if choosePin,!must.contains(j),end==nil || must.count>1 {continue}
                    let t=item.track,bpm=t.bpm
                    let ratio=bpm>0 ? line.bpm/bpm:0
                    let close=(0.94...1.06).contains(ratio)
                    let reset=line.lockedRun>=maxRun && abs(line.bpm-target)>5
                    let sync=close
                    let keyStep=line.key.flatMap{a in item.key.flatMap{NoteKey.match(a,$0)}}
                    let compatible=keyStep.map{abs($0)<=1} ?? false
                    let effective=sync ? line.bpm:bpm
                    let distance=abs(effective-target)
                    let pull=curve.arc == .climb ? 6.5 : curve.arc == .steady ? 10.5:8.0
                    var value=1.47*noise(row,j)-min(5.8,distance/pull)
                    value+=0.70*item.energy-3.6*abs(item.energy-desiredEnergy)
                    if bpm==0 {value-=4.8}
                    value-=reuse[j]
                    if row==0 && firsts.contains(j) {value-=8}
                    if row==count-1 && lasts.contains(j) {value-=4}
                    if let previous,!repeated.isEmpty,repeated.contains(previous*options.count+j) {value-=3.9}
                    if must.contains(j) {
                        let due=Double(required.count)*Double(row+1)/Double(count)
                        value+=due>=Double(required.count-must.count+1) ? 9.0:0.8
                    }
                    if wanted.isEmpty && groups.count>1 {
                        let id=family[j],share=weights[id]
                        let ahead=Double(line.families[id,default:0]+1)-share*Double(row+1)
                        value-=min(5.0,max(0,ahead-1.6)*0.91)
                        if priorFamily==id,sustained>=2,share<0.55 {
                            value-=Double(sustained-1)*(curve.arc == .steady ? 0.72:1.12)
                        }
                    }
                    // Reward a written arrangement only when the pair can
                    // actually play together. The builder verifies the phrase.
                    if sync,compatible,let previous=line.list.last,
                       let a=artistIDs[previous],let b=artistIDs[j],
                       PairRoutine.catalog[a+">"+b] != nil,
                       options[previous].track.bassMap?.stereoReady==true,t.bassMap?.stereoReady==true {
                        value+=1.9
                    }
                    if item.discovery {
                        let fraction=Double(budget)/Double(max(1,count))
                        let due=Int((Double(row+1)*fraction).rounded(.down))
                        let early=Double(line.discoveries)-Double(row+1)*fraction
                        let spaced=line.list.suffix(max(1,min(4,count/max(1,budget)-2))).allSatisfy{!options[$0].discovery}
                        if line.discoveries>=budget {value-=13.5}
                        else if row<2 || row>=count-2 {value-=9.5}
                        else if !spaced && fraction<0.48 {value-=8}
                        else if line.discoveries<due {value+=2.8}
                        else {value-=max(0.45,3.4+early*4.1)}
                        // Prefer a discovery with a viable exit back to a hit.
                        if !close && fraction<0.48 {value-=1.25}
                    }
                    let uncovered=item.genres.subtracting(coverage).count
                    value+=Double(uncovered)*(require ? 40:3.0)
                    if !wanted.isEmpty {
                        let n=item.genres.map{line.counts[$0,default:0]}.min() ?? 0
                        value+=1.30*Double(row)/Double(1+n)/Double(max(1,wanted.count))
                    }
                    let artist=t.song.artist
                    if !artist.isEmpty && line.list.suffix(5).contains(where:{options[$0].track.song.artist==artist}) {value-=5.5}
                    if row>0 {
                        if sync {
                            value+=(reset ? -1.9:2.65)-abs(1-ratio)*22
                            if compatible {value += keyStep==0 ? 1.7:1.05}
                            if curve.arc == .steady {value+=0.8}
                            value-=Double(max(0,line.lockedRun-maxRun+1))*(curve.arc == .steady ? 0.24:0.91)
                        }else if MetricPivot(ratio) != nil || abs(ratio-0.5)<0.025 || abs(ratio-2)<0.08 {value+=1.28}
                        else if ratio>0 {value-=min(2.2,abs(log2(ratio))*3.2)}
                        if let last=line.list.last {
                            value-=1.38*abs(options[last].energy-item.energy)
                            if !artist.isEmpty && options[last].track.song.artist==artist {value-=8}
                            if curve.arc == .climb,bpm>0,line.bpm>0 {
                                value-=min(4.5,max(0,line.bpm-effective-3)*0.175)
                            }
                        }
                    }
                    if scarce {value+=min(4,item.length/100)}
                    if item.length<pace.lower+12 {value-=1.6}
                    if best.count==width && value<=best[width-1].score {continue}
                    let whereTo=best.firstIndex{$0.score<value} ?? best.count
                    best.insert((j,value,sync,sync && compatible ? keyStep ?? 0:0),at:whereTo)
                    if best.count>width {best.removeLast()}
                }
                for option in best {
                    var branch=line
                    let item=options[option.j]
                    branch.used.insert(option.j);branch.list.append(option.j)
                    branch.families[family[option.j],default:0]+=1
                    if item.discovery {branch.discoveries+=1}
                    branch.score+=option.score
                    branch.bpm=option.sync ? line.bpm:item.track.bpm
                    branch.key=item.key.map{($0+option.shift+12)%12}
                    branch.lockedRun=option.sync ? line.lockedRun+1:0
                    for g in item.genres {branch.counts[g,default:0]+=1}
                    branch.capacity+=max(0,(item.length-5)*0.83)
                    next.append(branch)
                }
            }
            lanes=Array(next.sorted{$0.score>$1.score}.prefix(width))
            guard let head=lanes.first else{break}
            if head.list.count>=count && head.capacity>=seconds && head.counts.count==wanted.count,
               required.isSubset(of:head.used),end==nil || head.list.last==end {break}
        }
        let order=lanes.first?.list ?? []
        guard required.isSubset(of:Set(order)),start==nil || order.first==start,end==nil || order.last==end
        else{throw BuildFailure("Add time or tracks to fit the pinned songs and genres")}
        return order.map{options[$0].track}
    }
}
