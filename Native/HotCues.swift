import AVFoundation
import Foundation

private struct CueBank:Codable {
    let stamp:String
    let bpm,grid:Double
    let bars:Int
    let points:[Double]
    let drop:Int?
    let kind:String?

    static func signature(_ track:Track)->String {
        guard let file=track.file else{return "demo.1"}
        let landing=track.analysis?.manualGrid==true ? "":LandingCue.stamp(file)
        return "4."+TrackAnalysis.stamp(file)+(track.analysis?.neuralStamp ?? "")+landing
    }

    // Estimate a drop from a change in arrangement. Compare two full bars on
    // each side and the first kick in isolation to reject fills and slow fades.
    private static func landing(_ b:AVAudioPCMBuffer,_ grid:Double,_ period:Double,_ n:Int,_ map:PhraseMap?)->Int? {
        guard n>=24,let p=b.floatChannelData else{return nil}
        let l=p[0],r=p[b.format.channelCount>1 ? 1:0],sr=b.format.sampleRate
        let skip=max(1,Int(sr/11025)),dt=Double(skip)/sr
        let bass=1-exp(-2*Double.pi*155*dt),body=1-exp(-2*Double.pi*2200*dt)
        var lo=0.0,sub=0.0,mid=0.0
        typealias Bands=SIMD4<Double> // bass, body, air and bass in the attack
        var power=[Bands]()
        power.reserveCapacity(n)
        for i in 0..<n {
            let first=Int((grid+Double(i)*period)*sr)
            let end=min(Int(b.frameLength),Int((grid+Double(i+1)*period)*sr))
            let attack=first+(end-first)/4
            var sum=Bands.zero
            for j in stride(from:first,to:end,by:skip) {
                let x=0.5*Double(l[j]+r[j])
                lo+=bass*(x-lo);sub+=bass*(lo-sub);mid+=body*(x-mid)
                let v=Bands(sub,mid-lo,x-mid,j<attack ? 2*sub:0)
                sum+=v*v
            }
            power.append((sum*(Double(skip)/Double(end-first))).squareRoot())
        }
        var ref=Bands.zero
        for k in 0..<4 {
            ref[k]=power.map{$0[k]}.sorted()[n*4/5]
            guard ref[k]>0.0001 else{return nil}
        }
        for i in power.indices {
            power[i] /= ref
            for k in 0..<4 {power[i][k]=min(1.45,power[i][k])}
        }
        var switches=[Int:Double]()
        for p in map?.changes ?? [] where p.rise>0 && p.salience>0.38 {
            switches[Int(((p.at-grid)/period).rounded())]=p.strength
        }
        let downbeats=(map?.confidence ?? 0)>0.50 && (map?.pulseAgreement ?? 0)>0.65
        var best=0.0,mark:Int?
        for i in 8...(n-8) {
            let hit=power[i]
            guard hit.x>0.54, hit.w>0.5 else{continue}
            let pre=power[(i-8)..<i].reduce(.zero,+)/8
            let post=power[i..<(i+8)].reduce(.zero,+)/8
            let jump=post.x-pre.x
            let impact=hit.x-(power[i-1].x+power[i-2].x)*0.5
            guard max(pre.y,pre.z)>0.14,post.x>0.59,post.y>0.53,post.z>0.36,
                  jump>0.23,impact>0.24,hit.w-pre.w>0.20,
                  power[i..<(i+8)].filter({$0.x>0.46 && $0.y>0.36}).count>=5 else{continue}
            let lift=0.5*(post.y+post.z-pre.y-pre.z)
            let score=jump+0.44*impact+0.24*(hit.w-pre.w)+0.34*lift+0.18*post.x
            // Prefer a strong early landing over its repeat in the last chorus.
            let bonus=(switches[i] ?? 0)*0.56+(downbeats && i%4==0 ? 0.24:0)
            let value=(score+bonus)/(1+0.55*Double(i)/Double(n))
            if value>best {best=value;mark=i}
        }
        return mark
    }

    init(_ b:AVAudioPCMBuffer,_ bpm:Double,_ grid:Double,_ signature:String,_ phrases:PhraseMap?=nil, _ measured:LandingCue?=nil) {
        stamp=signature;self.bpm=bpm;self.grid=grid
        let duration=Double(b.frameLength)/b.format.sampleRate
        let period=bpm>0 ? 60/bpm:0
        if period==0,let measured,measured.bpm==bpm,measured.grid==grid,
           measured.localPeriod != nil,let at=measured.at,at>0,at<duration {
            // Time-only markers on tracks with no stable grid. Keep the
            // first pad at zero and the remaining cues in increasing order.
            let slot=max(1,min(3,Int((8*at/duration).rounded())))
            var times=[Double]()
            for j in 0..<8 {
                if j<slot {times.append(at*Double(j)/Double(slot))}
                else {times.append(at+(duration-at)*Double(j-slot)/Double(8-slot))}
            }
            bars=0;drop=slot;kind=measured.kind;points=times
            return
        }
        let n=period>0 ? Int((duration-grid)/period):0
        let landing:Int?
        var correction=0.0
        if let measured, measured.bpm==bpm, measured.grid==grid, period>0 {
            if let at=measured.at {
                let beat=Int(((at-grid)/period).rounded())
                landing=beat
                correction=at-grid-Double(beat)*period
            } else {
                // The local stems support neither a drop nor a clear hook.
                landing=nil
            }
            kind=measured.kind
        } else {
            landing=Self.landing(b,grid,period,n,phrases)
            kind=landing==nil ? nil : "drop"
        }
        // Keep at least one beat after the last cue. Anchor backward from
        // the drop only if the whole bank fits at that phrase length.
        for bars in [16,8,4,2,1] {
            let step=bars*4
            guard n>7*step else{continue}
            var anchor=0,index:Int?
            if let landing {
                let slot=min(3,landing/step)
                anchor=landing-slot*step
                guard anchor+7*step<n,grid+Double(anchor)*period+correction>=0 else{continue}
                index=slot
            } else {
                let start=entrance(b,bpm,grid)
                anchor=min(n-1-7*step,max(0,Int(((start-grid)/period).rounded())))
            }
            self.bars=bars;drop=index
            // A displaced attack is local to this bar. Do not push all seven
            // other pads late by the same amount. Keep equal musical bar
            // counts, using the same observed beat clock as the waveform.
            let clock=RulerPulses(origin:grid,beat:period,observed:phrases?.pulses)
            points=(0..<8).map{ j in
                let tick=anchor+j*step
                if index==j {return grid+Double(tick)*period+correction}
                return clock.time(tick)
            }
            return
        }
        // Very short clips or missing grids get usable free-time positions,
        // without claiming a drop or a musically meaningful bar interval.
        bars=0;drop=nil
        points=(0..<8).map{duration*Double($0)/8}
    }
}

// All cache mutation runs on the main thread. A serial worker holds at most
// one decoded track at a time and never touches a deck or its audio graph.
final class CueLibrary {
    static let shared=CueLibrary()
    private let queue=DispatchQueue(label:"local.hotcues",qos:.utility)
    private let file=dataRoot.appendingPathComponent("hot-cues.json")
    private var banks=[String:CueBank]()
    private var showBanks=[ObjectIdentifier:CueBank]()
    private var pending=Set<String>()
    private var overrides=UserDefaults.standard.dictionary(forKey:"booth.hotCues") as? [String:[String:Double]] ?? [:]
    // Store explicit drop corrections separately. Reverting a drop must
    // restore the analysed bank and leave every shift-saved pad alone.
    private var corrected=UserDefaults.standard.dictionary(forKey:"booth.savedDrops") as? [String:Double] ?? [:]
    private func correctionKey(_ t:Track)->String {
        t.key+"|"+(t.analysis?.stamp ?? "demo")
    }
    func correctedDrop(_ t:Track)->Double? {corrected[correctionKey(t)]}
    func setCorrection(_ t:Track,_ time:Double?) {
        corrected[correctionKey(t)]=time
        UserDefaults.standard.set(corrected,forKey:"booth.savedDrops")
    }

    private(set) var total=0,completed=0,failed=0
    var running:Bool {!pending.isEmpty}
    func isUpdating(_ key:String)->Bool {pending.contains(key)}

    private init(){
        if let data=try? Data(contentsOf:file),let saved=try? JSONDecoder().decode([String:CueBank].self,from:data) {
            banks=saved.filter{$0.value.points.count==8}
        }
    }
    private func write(){
        do {
            try JSONEncoder().encode(banks).write(to:file,options:.atomic)
        } catch {NSLog("Unable to cache cue analysis: %@",error.localizedDescription)}
    }

    fileprivate func prepare(_ tracks:[Track],updated:@escaping(Track)->Void){
        if !running {total=0;completed=0;failed=0}
        for t in tracks where t.file != nil {
            let key=t.key,stamp=CueBank.signature(t)
            let custom=t.analysis?.manualGrid==true
            let update = !custom && t.file.flatMap{MusicStructure.stamp($0,dataRoot)} != t.analysis?.neuralStamp
            guard banks[key]?.stamp != stamp || t.analysis==nil || update,pending.insert(key).inserted else{continue}
            total+=1
            queue.async {
                let prepared:(CueBank,Track)?=autoreleasepool {
                    guard let pcm=try? t.decode() else{return nil}
                    let selected=custom ? t.analysis:try? TrackAnalysis.prepare(t,pcm:pcm,under:dataRoot)
                    guard let profile=selected,let url=t.file,profile.stamp==TrackAnalysis.stamp(url),
                          CueBank.signature(t)==stamp,profile.frames==Int(pcm.frameLength) else{return nil}
                    var result=t.withBPM(profile.bpm);result.analysis=profile
                    return (CueBank(pcm,profile.bpm,profile.grid,CueBank.signature(result),profile.phrases,custom ? nil:LandingCue.read(result)),result)
                }
                DispatchQueue.main.async {
                    self.pending.remove(key);self.completed+=1
                    if let (bank,result)=prepared {self.banks[key]=bank;updated(result)}
                    else {self.failed+=1;NSLog("Could not analyze cues for %@",t.title)}
                    if !self.running || self.completed%8==0 {self.write()}
                }
            }
        }
    }
    private func layout(_ track:Track,_ bank:CueBank)->(points:[Double],index:Int?) {
        guard let mark=correctedDrop(track),let duration=track.analysis?.seconds,
              mark>=0,mark<duration else{return (bank.points,bank.drop)}
        let free=(0..<4).filter{overrides[track.key]?[String($0)]==nil}
        guard !free.isEmpty else{return (bank.points,nil)}
        if bank.bpm>0 {
            for bars in [16,8,4,2,1] {
                let span=Double(bars)*240/bank.bpm
                for j in free.reversed() {
                    let anchor=mark-Double(j)*span
                    if anchor>=0 && anchor+7*span<duration {
                        return ((0..<8).map{anchor+Double($0)*span},j)
                    }
                }
            }
        }
        // A late correction or a short clip may leave no room for eight
        // regular cues. Preserve the correction and the other seven pads.
        let slot=free.min{abs(bank.points[$0]-mark)<abs(bank.points[$1]-mark)}!
        var copy=bank.points
        copy[slot]=mark
        return (copy,slot)
    }
    fileprivate func points(_ deck:Deck,show:Bool)->[Double] {
        let t=deck.track!,key=t.key,stamp=CueBank.signature(t)
        let id=ObjectIdentifier(deck),bank:CueBank
        if let stored=banks[key],stored.stamp==stamp,stored.bpm==t.bpm,stored.grid==deck.grid {
            bank=stored
        } else {
            let sameClock=t.analysis?.bpm==t.bpm && t.analysis?.grid==deck.grid
            let landing=sameClock && t.analysis?.manualGrid != true ? LandingCue.read(t):nil
            bank=CueBank(deck.buffer,t.bpm,deck.grid,stamp,sameClock ? t.analysis?.phrases:nil,landing)
            if !show {
                banks[key]=bank
                if t.file != nil {write()}
            }
        }
        // Saved sets keep the grid used to render their transitions. Loading
        // one must never overwrite a newer correction in the library.
        showBanks[id]=show ? bank:nil
        var result=layout(t,bank).points
        for j in result.indices {
            if let edit=overrides[key]?[String(j)],edit>=0,edit<deck.duration {result[j]=edit}
        }
        return result
    }
    fileprivate func save(_ key:String,_ j:Int,_ time:Double){
        overrides[key,default:[:]][String(j)]=time
        UserDefaults.standard.set(overrides,forKey:"booth.hotCues")
    }
    fileprivate func label(_ deck:Deck)->String {
        let bank=showBanks[ObjectIdentifier(deck)] ?? banks[deck.track.key]
        if correctedDrop(deck.track)==nil {
            if bank?.kind=="entry" {return "ENTRY"}
            if bank?.kind=="hook" {return "HOOK"}
        }
        return "DROP"
    }
    fileprivate func drop(_ deck:Deck)->Int? {
        guard let bank=showBanks[ObjectIdentifier(deck)] ?? banks[deck.track.key] else{return nil}
        let applied=layout(deck.track,bank)
        guard let j=applied.index,deck.pads.indices.contains(j),
              abs(deck.pads[j]-applied.points[j])<0.001 else{return nil}
        return j
    }
}

extension Booth {
    var analyzedCount:Int {library.filter{$0.analysis != nil}.count}
    func prepareCues(){
        CueLibrary.shared.prepare(library){[weak self] analyzed in
            guard let self,self.library.indices.contains(analyzed.index),self.library[analyzed.index].key==analyzed.key else{return}
            var t=analyzed;t.stem=self.library[analyzed.index].stem
            t.bassMap=self.library[analyzed.index].bassMap;t.classifications=self.library[analyzed.index].classifications
            self.library[t.index]=t
            self.lengths[t.index]=t.analysis?.seconds
            for (i,d) in self.decks.enumerated() where d.track.index==t.index && !d.running && !self.mixProtected {
                d.track=t;d.grid=t.analysis?.grid ?? d.grid;d.phrases=t.analysis?.phrases
                self.installCues(i)
            }
            if !CueLibrary.shared.running {self.rank();self.message="Analyzed \(self.analyzedCount) tracks"}
        }
    }
    func installCues(_ i:Int){
        let d=decks[i],t=decks[i].track!
        let current=library.indices.contains(t.index) ? library[t.index].analysis:nil
        let snapshot=performingSet || (current != nil && (current?.grid != d.grid || current?.bpm != t.bpm))
        let points=CueLibrary.shared.points(d,show:snapshot)
        d.alternate=snapshot ? nil:alternatives.find(t)
        d.pads=Array(points.prefix(4))
        manual[i].track=d.track.index
        manual[i].extra=points.suffix(4).map{Optional($0)}
    }
    func savePad(_ i:Int,_ j:Int,_ time:Double){
        guard decks.indices.contains(i),(0..<8).contains(j),time.isFinite else{return}
        let key=decks[i].track.key,at=clamp(time,0,max(0,decks[i].duration-1/rate))
        CueLibrary.shared.save(key,j,at)
        for side in decks.indices where decks[side].track.key==key {
            if j<4 {decks[side].pads[j]=at} else {manual[side].extra[j-4]=at}
        }
    }
    func landingName(_ i:Int)->String {CueLibrary.shared.label(decks[i])}
    func dropPad(_ i:Int)->Int? {CueLibrary.shared.drop(decks[i])}
}

// Value snapshots keep the background set builder off the mutable pad cache.
struct EntryHints {
    var pads=[Double](),saved=[Double](),drop:Double?
    func bonus(_ at:Double,_ beat:Double)->Double {
        let tolerance=beat*0.16
        if saved.contains(where:{abs(at-$0)<tolerance}) {return 1.85}
        if let drop,abs(at-drop)<tolerance {return 1.6}
        return pads.contains(where:{abs(at-$0)<tolerance}) ? 0.55:0
    }
    func select(_ side:ScoredSide,_ words:[Word],lead:Int,limit:Double)->Double? {
        guard side.known,let map=side.map else{return nil}
        let step=side.beat,earliest=Double(lead)*step,latest=min(limit,side.length-4*step-0.2)
        guard latest>earliest else{return nil}
        var options=map.boundaries(from:earliest,through:min(latest,side.position+45))
        for at in pads where at>=earliest && at<=latest {
            if options.contains(where:{abs($0.at-at)<0.04}) {continue}
            let body=map.density(at:at,beats:8)
            options.append(.init(at:at,weight:0.25,rise:body-map.density(at:at-8*step,beats:8)))
        }
        let phrasing=VocalPhrases(side,words)
        var best=0.0,result:Double?
        for item in options {
            let p=item.at,level=map.density(at:p,beats:8)
            guard level>0.50,map.density(at:p,beats:2)>0.34 else{continue}
            let edge=phrasing.lyricEdge(p)
            let cost=edge.cut ? 2.35:edge.joined ? 1.6:0
            let buildup=lead==0 ? 0:map.density(at:p-earliest,beats:lead)
            if lead>0 && buildup<0.23 {continue}
            let value=item.weight+0.9*item.rise+0.55*level+0.25*buildup
                + bonus(p,step)-abs(p-side.position)*0.012-cost
            if value>best {best=value;result=p}
        }
        // A detected drop often sits *inside* the chorus. For a direct
        // landing, look for the vocal pickup or the preceding drum bar
        // instead of losing the song entirely. Never modify the user's
        // hot cues, or move a multi-bar lead-in by changing its end here.
        guard lead==0,phrasing.available else{return result}
        let anchor=result ?? drop ?? side.position
        if let result,phrasing.canEnter(result) {return result}
        return cleanEntrance(side,phrasing,near:anchor,options:options,limit:latest) ?? result
    }

    func cleanEntrance(_ side:ScoredSide,_ voice:VocalPhrases,near anchor:Double,
                       options:[PhraseMap.Boundary],limit:Double)->Double? {
        guard let map=side.map,side.beat>0,limit>0 else{return nil}
        let beat=side.beat
        var winner:Double?,high = -Double.infinity
        func test(_ t:Double,_ weight:Double) {
            guard t>=0,t<=limit,voice.canEnter(t) else{return}
            let sustained=map.density(at:t,beats:8),impact=map.density(at:t,beats:2)
            guard sustained>0.45,impact>0.30 else{return}
            let low=map.bass(at:t),before=map.bass(at:t-4*beat)
            let downbeat=(t-side.grid)/(4*beat)
            let aligned=abs(downbeat-downbeat.rounded())<0.07
            let mark=voice.lyricEdge(t)
            let pickup=mark.post<0.62*beat && mark.pre>0.09
            var value=min(weight,1.6)*0.58+bonus(t,beat)*0.76
            value+=0.55*sustained+0.43*impact+0.34*low+0.5*max(0,low-before)
            value+=(aligned ? 0.48:0)+(pickup ? 0.46:0)
            value-=abs(t-anchor)/beat*0.046
            // A few bars of momentum before the hook are preferable to
            // starting the record just after its best-known line.
            if t<anchor && anchor-t<=16*beat {value+=0.27}
            if value>high {winner=t;high=value}
        }
        for point in options where abs(point.at-anchor)<40*beat {test(point.at,point.weight)}
        let start=side.grid+ceil((min(anchor,limit)-side.grid)/beat)*beat
        for offset in -24...12 {test(start+Double(offset)*beat,0)}
        if winner==nil {
            for point in options {test(point.at,point.weight)}
        }
        return winner
    }
}
extension CueLibrary {
    private func currentBank(_ track:Track)->CueBank? {
        guard let bank=banks[track.key] else{return nil}
        if let a=track.analysis {
            guard bank.bpm==a.bpm,bank.grid==a.grid,bank.stamp.hasPrefix("4."+a.stamp+(a.neuralStamp ?? "")) else{return nil}
        }
        return bank
    }
    func analysisBank(_ track:Track)->String? {
        guard let bank=currentBank(track),bank.stamp==CueBank.signature(track) else{return nil}
        return bank.stamp
    }
    func hints(_ track:Track)->EntryHints {
        guard let bank=currentBank(track) else{return EntryHints()}
        let applied=layout(track,bank)
        var hints=EntryHints(pads:applied.points)
        if let j=applied.index {hints.drop=applied.points[j]}
        if let saved=correctedDrop(track){hints.saved.append(saved);hints.drop=saved}
        for (index,value) in overrides[track.key] ?? [:] {
            guard let i=Int(index),bank.points.indices.contains(i) else{continue}
            hints.pads[i]=value;hints.saved.append(value)
            if applied.index==i && correctedDrop(track)==nil {hints.drop=nil}
        }
        return hints
    }
}
extension Booth {
    func entryForMix(_ i:Int,lead:Int)->Double? {
        let d=decks[i]
        guard !d.running,!d.manualCue,abs(d.position-d.cue)<0.02 else{return nil}
        return CueLibrary.shared.hints(d.track).select(SongSide(d),transcripts[d.track.index] ?? [],
                                                      lead:lead,limit:min(d.duration*0.6,d.duration-35))
    }
}

extension CueLibrary {
    func measured(_ t:Track)->(Track,Double)? {
        guard let bank=currentBank(t),bank.bars>0,bank.bpm>0 else{return nil}
        return (t.withBPM(bank.bpm),bank.grid)
    }
}
