import AppKit
import AVFoundation

// Phrase, vocal and cue selection need measured features, not audio buffers.
// Unloaded songs use the same planners as the decks without decoding a file.
protocol ScoredSide {
    var known:Bool {get}
    var beat:Double {get}
    var grid:Double {get}
    var position:Double {get}
    var speed:Double {get}
    var length:Double {get}
    var frames:Int {get}
    var map:PhraseMap? {get}
    var stem:VocalStem? {get}
    var bassMap:BassMap? {get}
}
extension SongSide:ScoredSide {
    var frames:Int {Int(pcm.frameLength)}
}

// The queue only receives value snapshots. It never reads a Deck, the audio
// engine, the mutable cue library or files. A new source cancels the old job.
final class PickWorker {
    fileprivate let queue=DispatchQueue(label:"local.suggestions",qos:.utility)
    fileprivate var pending:DispatchWorkItem?
    fileprivate var signature:Int?
    fileprivate var refreshAt=0.0,lastPosition=0.0
    fileprivate var source:Int?
    fileprivate var sourceKey:String?
    fileprivate var choices=[Int:[Pick]]()
    func invalidate(){
        // Fresh stem metadata invalidates the search, not the DJ's place
        // on the page. updatePicks clears the snapshot on a context change.
        signature=nil;pending?.cancel();pending=nil
    }
}

private struct RecordSide:ScoredSide {
    let track:Track,position:Double,speed:Double,length:Double,grid:Double
    let frames:Int,map:PhraseMap?,words:[Word],hints:EntryHints
    var known:Bool {track.bpm>0}
    var beat:Double {known ? 60/track.bpm:0.5}
    var stem:VocalStem? {track.stem?.frames==frames ? track.stem:nil}
    var bassMap:BassMap? {track.bassMap?.frames==frames ? track.bassMap:nil}
    var voiceKnown:Bool {stem != nil || !words.isEmpty}
    func voice(_ at:Double,_ beats:Int)->Double {
        let end=at+Double(beats)*beat
        if let stem {return stem.voiced(at,end)}
        // Don't confuse unavailable analysis with a confirmed instrumental.
        if words.isEmpty {return 0.42}
        var overlap=0.0
        for word in words where word.end>at && word.start<end && word.confidence>=0.5 {
            overlap+=max(0,min(end,word.end)-max(at,word.start))
        }
        return clamp(overlap/max(0.01,end-at))
    }
    func cutsWord(_ at:Double)->Bool {
        words.contains{$0.confidence>=0.55 && $0.start<at-0.065 && $0.end>at+0.055}
    }
    // Peak the isolated low and high drum envelopes within each beat. A
    // sustained synth can look loud in the full mix without a single hat.
    func drums(_ at:Double,_ beats:Int)->(kick:Double,tops:Double)? {
        guard let graph=bassMap else{return nil}
        var kick=0.0,tops=0.0
        for n in 0..<beats {
            var low=0.0,high=0.0
            for k in 0..<8 {
                let point=graph.sample(at+(Double(n)+Double(k)/8)*beat)
                low=max(low,point.kick);high=max(high,point.hats)
            }
            kick+=low;tops+=high
        }
        return (kick/Double(beats),tops/Double(beats))
    }
    func entry(_ lead:Int)->Double? {
        hints.select(self,words,lead:lead,limit:min(length*0.60,length-35))
    }
    // Match the quantization and search window used for short rendered edits.
    func exit(_ beats:Int)->Double? {
        let span=Double(beats)*beat,first=position+0.65*speed,last=length-span-0.05
        let bar=beat*(known ? 4:1)
        let next=grid+ceil((first-grid)/bar)*bar
        guard next<=last else{return nil}
        return map?.exit(after:first+span,within:min(last-first,bar*2.5)) ?? next+span
    }
}

private struct PickTarget {
    let track:Track,length:Double,grid:Double?,hints:EntryHints,words:[Word]
    let favorite:Bool
    var familiar:Bool {favorite || !track.discovery}
    func side(speed:Double,at:Double?=nil)->RecordSide {
        RecordSide(track:track,position:at ?? track.analysis?.opening ?? grid ?? 0,speed:speed,
            length:length,grid:grid ?? track.analysis?.grid ?? 0,frames:track.analysis?.frames ?? 0,
            map:track.analysis?.phrases,words:words,hints:hints)
    }
}

private struct PickFit {
    let a:RecordSide,b:RecordSide,match:DeckMatch,looping:Bool,bias:[Double]
    typealias Offer=(Int,Double,String,Double?)->Void
    var ratio:Double {b.track.bpm>0 ? a.track.bpm*a.speed/b.track.bpm:0}
    var harmonic:Bool {match.synced && match.compatible}

    func moves(favorite:Bool,full:Bool,bass:Bool,sourceCents:Double)->[Pick] {
        let t=b.track,known=a.known && b.known
        guard b.length>max(6,b.position+4*b.beat+0.2) else{return []}
        let familiar=favorite || !t.discovery
        var base=(familiar ? 4.8:0.0)+(favorite ? 1.35:0)
        if t.genre==a.track.genre && t.genre != "Local file" {base-=1.45}
        if match.synced {base+=1.10-abs(ratio-1)*11}
        else if known && (abs(ratio-0.5)<0.025 || abs(ratio-2)<0.065) {base+=0.65}
        if harmonic {base += match.shift==0 ? 0.83:0.45}
        if let left=a.track.analysis,let right=t.analysis {
            base+=0.6*right.energy-1.3*abs(left.energy-right.energy)
        }
        var result=[Pick]()
        let pulse=known ? String(format:"%+.1f BPM",t.bpm-a.track.bpm*a.speed):"Free timing"
        let key=match.shift==0 ? (t.tags?.key ?? ""):String(format:"Key sync %+d",match.shift)
        let offer:Offer={kind,value,reason,at in
            guard self.bias.indices.contains(kind),!self.looping || !renderedMove(kind) else{return}
            var why=reason
            if let at {why+=" "+timeString(at)}
            why+="   /   "+pulse
            if self.harmonic && ![1,2,25].contains(kind) {why+="   /   "+key}
            if favorite {why+="   /   ★"}
            let choice=Pick(track:t,style:kind,why:why,score:base+value+self.bias[kind],link:nil)
            // Multiple musical windows can qualify the same control. Keep
            // the strongest reason, with a single menu action for that move.
            if let existing=result.firstIndex(where:{$0.style==kind}) {
                if choice.score>result[existing].score {result[existing]=choice}
            }else{result.append(choice)}
        }
        let left=looping ? Double.infinity:a.length-a.position
        if left>2*a.beat && (!full || !known || a.map==nil || b.map==nil) {
            offer(1,known ? 1.72:2.6,known ? "Short echo into the new beat":"Echo out without a beat lock",nil)
        }
        // Lightweight fallback for unmeasured tracks and non-recommendation
        // smoke checks. Never manufacture a grid or claim a drop.
        guard full,known,let x=a.map,let y=b.map else{return result}
        let entry=b.entry(0) ?? y.entry(near:b.position,leadBeats:0) ?? b.position
        let energy=y.density(at:entry,beats:8),low=y.bass(at:entry)
        let strong=energy>0.60 && low>0.51 && !b.cutsWord(entry)
        let lift=max(energy-y.density(at:entry-8*b.beat,beats:8),low-y.bass(at:entry-4*b.beat))
        let gap=abs(1-ratio)
        let beat=a.grid+(floor((a.position-a.grid)/a.beat)+1)*a.beat
        if left>2*a.beat,energy>0.29,!b.cutsWord(entry),
           a.voice(beat,2)<0.35 || b.voice(entry,2)<0.35 || !a.voiceKnown || !b.voiceKnown {
            offer(1,2.65,"Echo across a short handoff",entry)
        }
        if strong,beat<a.length,!a.cutsWord(beat),a.voice(beat-a.beat,1)<0.28,
           b.voice(entry,1)<0.4,abs(x.density(at:beat-2*a.beat,beats:2)-energy)<0.31 {
            offer(2,2.8+max(0,lift),"Clean break into a strong beat",entry)
        }
        guard !looping else{return result}
        if harmonic {desk(x,y,offer)}
        if let end=a.exit(4),energy>0.32 {
            let tail=x.density(at:end-4*a.beat)
            let open = !a.cutsWord(end) && !b.cutsWord(entry)
            let room=b.voice(entry,2)<0.36
            if tail>0.18 && open {
                offer(18,3.17+(match.synced ? 0:0.65)+(room ? 0.34:0),"Clear the old melody before the downbeat",entry)
            }
            if tail>0.37,open,a.voice(end-3*a.beat,3)<0.46 {
                if gap>0.04 || lift>0.24 {offer(7,ratio>1.06 ? 4.0:3.27,"Brake into a new pulse",entry)}
                if strong && lift>0.15 {offer(24,3.66+min(0.6,lift),"Backspin into a bass lift",entry)}
                if room && x.density(at:end-2*a.beat,beats:1)>0.47 {
                    offer(26,3.72,"Freeze one beat in the vocal gap",entry)
                }
            }
        }
        if known,let end=a.exit(16),let l=a.bassMap,let r=b.bassMap,l.stereoReady,r.stereoReady,
           a.stem != nil,b.stem != nil,TempoArc(1/ratio) != nil,!b.cutsWord(entry) {
            let start=end-16*a.beat,turn=start+3.5*a.beat
            if !a.cutsWord(turn),a.voice(turn-0.2*a.beat,1)<0.48 {
                let drums=DrumBridge.score(l,r,start:start,hit:entry,a:a.beat,b:b.beat)
                if drums>=0.53 {
                    if let meter=MetricPivot(ratio),l.kitPresence(start+meter.start*a.beat,a.beat,meter.old)>0.53 {
                        offer(19,5.58+drums-12*meter.departure,"\(meter.name) • \(meter.old) old beats carry \(meter.new) new beats into",entry)
                    }
                    offer(25,4.82+drums,"Trade drums over 4 bars into",entry)
                }
            }
        }
        if let end=a.exit(8),energy>0.42,!b.cutsWord(entry) {
            let drum=end-6*a.beat
            let hits=a.drums(drum,2)
            let hasDrums=hits.map{max($0.kick,$0.tops)>0.40} ?? (x.bass(at:drum,beats:2)>0.40)
            let clean=hasDrums && a.voice(drum,2)<0.26 && x.density(at:drum,beats:2)>0.43
            if clean {
                if let meter=MetricPivot(ratio),meter.old==3,meter.new==4 {
                    offer(19,5.15,"Loop three beats into four at",entry)
                }
                if gap>0.035 && (0.62...1.58).contains(1/ratio) {
                    offer(25,4.28+min(0.5,gap*2),"Bend a clean drum beat to the new tempo",entry)
                }
                if strong && (hits?.tops ?? 0)>0.40 {
                    offer(27,4.02,"Triplet fill into the kick",entry)
                }
                offer(5,3.72+min(0.55,max(0,lift)),"Tighten the drum loop before",entry)
            }
            if a.voice(end-4*a.beat,4)<0.28 && x.density(at:end-4*a.beat)>0.43 {
                if strong && lift>0.2 && (harmonic || b.voice(entry,2)<0.22) && a.voice(drum,2)<0.25 {
                    offer(6,4.12+min(0.48,lift),"Tease the drop before it lands",entry)
                }
                if strong && b.voice(entry,2)<0.25 {
                    offer(8,3.86,"Reverse swell into a clear intro",entry)
                }
            }
        }
        if harmonic {
            if let end=a.exit(16),PitchArrange.ready(a,exit:end),
               let line=PitchArrange.choose(b,preferred:entry,hints:b.hints,words:b.words,
                                             limit:min(b.length*0.60,b.length-35)) {
                offer(PitchArrange.style,4.97+1.22*line.bar.quality,line.why,line.hit)
            }
            if let end=a.exit(16),let hit=b.entry(16),a.voice(end-16*a.beat,16)<0.3,
               b.voice(hit-16*b.beat,16)<0.3,min(x.density(at:end-16*a.beat,beats:16),
               y.density(at:hit-16*b.beat,beats:16))>0.43 {
                offer(4,4.35,"Trade two clear drum phrases",hit)
            }
            exchanges(x,y,offer)
        }
        if a.stem != nil {vocals(offer)}
        if bass && match.synced {bassLoop(sourceCents,offer)}
        return result
    }

    // Live fader moves start B one or two bars before its selected cue.
    // Compare the same beats that would overlap, including the second half.
    private func desk(_ x:PhraseMap,_ y:PhraseMap,_ offer:Offer) {
        let down=a.grid+4*a.beat*(floor((a.position-a.grid)/(4*a.beat))+1)
        for half in [4,8] {
            let count=2*half
            guard down+Double(count)*a.beat<a.length,let pivot=b.entry(half) else{continue}
            let start=pivot-Double(half)*b.beat
            guard start>=0,pivot+Double(half)*b.beat<b.length else{continue}
            let first=x.density(at:down,beats:half),last=y.density(at:pivot,beats:half)
            guard min(first,last)>0.38,!b.cutsWord(start) else{continue}
            let va=a.voice(down,count),vb=b.voice(start,count)
            var clash=0,holes=0
            for beat in 0..<count {
                let left=down+Double(beat)*a.beat,right=start+Double(beat)*b.beat
                if a.voice(left,1)>0.35 && b.voice(right,1)>0.35 {clash+=1}
                if max(x.density(at:left,beats:1),y.density(at:right,beats:1))<0.26 {holes+=1}
            }
            guard holes<=1,clash==0 else{continue}
            let kick=min(x.bass(at:down,beats:half),y.bass(at:pivot,beats:half))
            let rise=last-y.density(at:start,beats:half)
            if half==8 {
                if kick>0.47 {offer(10,4.12+min(0.48,kick*0.45),"Exchange lows across four bars",pivot)}
                if max(va,vb)>0.35 && min(va,vb)<0.32 {
                    offer(14,4.64,"Carve space for the lead vocal",pivot)
                }
            } else {
                if max(va,vb)<0.26 && abs(first-last)<0.19 {
                    offer(0,3.96,"Even level across eight clear beats",pivot)
                }
                if vb<0.24 && kick>0.33 {offer(11,3.96,"Delay tail over a clean backing",pivot)}
                if kick>0.50 && max(va,vb)<0.25 {offer(12,4.16,"Alternate two drum patterns",pivot)}
                if rise>0.22 && va<0.27 {offer(13,4.24+min(0.46,rise),"Pull back before the rise",pivot)}
                if abs(first-last)>0.12 || rise>0.13 {offer(15,4.03,"Filter across the energy change",pivot)}
            }
        }
    }

    private func exchanges(_ x:PhraseMap,_ y:PhraseMap,_ offer:Offer) {
        guard a.voiceKnown || b.voiceKnown else{return}
        func plan(_ kind:Int)->PairPlan? {
            PairPlan.choose(a,b,voiceA:a.words,voiceB:b.words,preferredExit:nil,limit:b.length,
                            allowLong:true,hints:b.hints,preferredStyle:kind)
        }
        // These searches cover the same 4, 8 and 16 bar windows as Bass
        // Swap. Sharing the result also avoids four equivalent hat/cut scans.
        for item in PairPlan.parts(a,b,voiceA:a.words,voiceB:b.words,preferredExit:nil,limit:b.length,hints:b.hints) {
            offer(item.kind,item.quality,item.reason,item.plan.incomingSwitch)
        }
        let short=plan(17),long=plan(23)
        let best=[long,short].compactMap{$0}.max{$0.score<$1.score}
        if let p=best,p.clash<=0.55,!a.cutsWord(p.outgoingSwitch),!b.cutsWord(p.incomingSwitch) {
            let level=min(x.bass(at:p.outgoingSwitch-4*a.beat),y.bass(at:p.incomingSwitch))
            if level>0.38 {
                offer(3,4.64+min(0.64,level*0.58)-p.clash,"\(p.bars) bars, kick handoff at",p.incomingSwitch)
            }
        }
        if let p=long,p.clash<0.01,p.score>0.8,a.voiceKnown,b.voiceKnown {
            offer(23,p.bars>=16 ? 5.14:4.70,"\(p.bars) bars without competing leads",p.incomingSwitch)
        }
        if let p=short,p.clash<0.65 {
            let at=p.incomingSwitch
            let past=y.bass(at:at-4*b.beat),new=y.bass(at:at)
            let buildup=y.density(at:at-8*b.beat,beats:8)
            let drums=a.voice(p.outgoingSwitch-8*a.beat,16)<0.26 && b.voice(at-8*b.beat,16)<0.26
            let hats=b.drums(at-8*b.beat,8)?.tops ?? 0
            if buildup>0.32 && hats>0.33 && (past<0.62 || drums) {
                offer(17,4.22+0.4*hats+0.42*max(0,new-past)-p.clash,"Bring in tops before the kick",at)
            }
            if p.clash==0 && drums && buildup>0.5 {
                offer(21,4.68,"Punch between two instrumental bars",at)
            }
            if new>0.60 && new-past>0.19 {
                offer(22,4.75+min(0.54,new-past),"Open filters into the bass return",at)
            }
        }
        if let drops=plan(20),drops.clash==0,a.voiceKnown,b.voiceKnown {
            offer(20,5.65,"Two aligned drops, one bassline",drops.incomingSwitch)
        }
    }

    private func vocals(_ offer:Offer) {
        for kind in [28,29,30,31] {
            guard kind==30 || (harmonic && b.stem != nil) else{continue}
            let first=a.position+Double(editBars(kind)*4)*a.beat+0.78*a.speed
            let last=min(first+15*a.speed,a.length-0.05)
            guard first<=last,let p=VocalPlan.choose(kind,a,b,exits:first...last,preferred:first,
                limit:b.length,hints:b.hints),!b.cutsWord(p.hit) else{continue}
            let bonus=0.62*clamp(p.score/4)
            switch kind {
            case 28:offer(28,4.68+bonus,"Keep the lead over the new drums",p.hit)
            case 29:offer(29,4.48+bonus,"Tease the isolated hook at",p.hit)
            case 30:
                if b.voice(p.hit,2)<0.26 && !a.cutsWord(p.exit) {
                    offer(30,4.18+bonus,"Last lyric echoes over an open beat",p.hit)
                }
            default:offer(31,4.75+bonus,"Bring in the next vocal before the backing",p.hit)
            }
        }
    }

    func groove(_ cents:Double)->BassPlan? {
        let start=a.position+1.10*a.speed
        let end=min(a.length-Double(BassPlan.bars*4)*a.beat-0.15,start+18*a.speed)
        guard start<=end,let first=BassSource(a.track,cents:cents,grid:a.grid),
              let second=BassSource(b.track,cents:Double(match.shift)*100,grid:b.grid),
              let plan=BassPlan.choose(first,second,start:start...end,preferred:start,entry:b.position,
                  limit:b.length,hints:b.hints,automatic:true),plan.match.valid else{return nil}
        let beats=plan.match.period,entry=plan.hit-Double(beats)*b.beat
        guard a.voice(plan.start,beats)<=0.30,b.voice(entry,beats)<=0.35 else{return nil}
        return plan
    }
    private func bassLoop(_ cents:Double,_ offer:Offer) {
        guard let plan=groove(cents) else{return}
        let entry=plan.hit-Double(plan.match.period)*b.beat
        offer(16,4.65+plan.match.confidence,"\(BassPlan.bars) bars • "+plan.match.description+"   /   in",entry)
    }
}

private struct PickSearch {
    let a:RecordSide,locked:Bool,shift:Int,looping:Bool
    let targets:[PickTarget],history:[Int],direction:Int,wordplay:Wordplay
    var allowParts=true
    var forecast=false

    // Score fit independently of variety. Repetition is considered only after
    // validating an actual performance path for the requested pair of tracks.
    func bias(_ style:Int)->Double {
        var bonus=0.0
        switch direction {
        case 1 where [5,6,13,16,20,22,25,27,35].contains(style):bonus=1.65
        case 2 where style==9 || stemMove(style) || style==14 || style==32 || style==33:bonus=1.8
        case 3 where [2,4,6,7,8,12,13,19,21,24,26,27,34,35,36].contains(style):bonus=1.7
        case 4 where [0,3,10,11,16,17,23,32,34].contains(style):bonus=1.65
        default:break
        }
        for (j,n) in history.suffix(7).reversed().enumerated() {
            if style==n {bonus-=[3.5,2.3,1.5,0.92,0.6,0.33,0.18][j]}
            if j==0 && ((stemMove(style) && stemMove(n)) || (liveExchange(style) && liveExchange(n))) {bonus-=0.48}
        }
        return bonus
    }

    // Compare the shape of a real bar near each cue before spending the
    // full contour search on a song. Downbeats stay aligned. A quieter but
    // similarly syncopated groove can beat a closer BPM with empty bass.
    private func loopCandidates()->Set<Int> {
        guard !looping,let left=a.bassMap,a.voiceKnown,a.known else{return []}
        func outline(_ graph:BassMap,_ start:Double,_ beat:Double)->SIMD16<Double>? {
            guard start>=0,start+4*beat<graph.duration else{return nil}
            var shape=SIMD16<Double>.zero,tonal=0.0
            for i in 0..<16 {
                let point=graph.sample(start+(Double(i)+0.25)*beat/4)
                tonal+=point.confidence*point.bass
                shape[i]=0.59*point.bass+0.23*point.onset+0.18*point.kick
            }
            guard tonal>0.65 else{return nil}
            return shape
        }
        let unit=4*a.beat,first=a.position+1.1*a.speed
        let next=a.grid+ceil((first-a.grid)/unit)*unit
        let ends=min(first+18*a.speed,a.length-Double(BassPlan.bars)*unit-0.15)
        guard next<=ends else{return []}
        let bars=stride(from:next,through:ends,by:unit).compactMap{outline(left,$0,a.beat)}
        guard !bars.isEmpty else{return []}
        var candidates=[(Int,Double)]()
        for target in targets {
            let t=target.track
            guard t.bpm>0,let graph=t.bassMap,t.stem != nil || !target.words.isEmpty else{continue}
            let delta=abs(a.track.bpm*a.speed/t.bpm-1)
            guard delta<=0.06 else{continue}
            var best=0.0
            let beat=60/t.bpm
            let cues=target.hints.pads+[t.analysis?.opening ?? 0]
            for cue in cues where cue<target.length*0.65 {
                guard let shape=outline(graph,cue,beat) else{continue}
                for bar in bars {
                    let diff=shape-bar
                    let fit=1-sqrt((diff*diff).sum()/16)
                    best=max(best,fit)
                }
            }
            // A missing cue outline is weak evidence, not proof that there is
            // no match. The final BassPlan always checks the actual motifs.
            let merit=best+(target.familiar ? 0.35:0)+(target.favorite ? 0.12:0)-delta*1.8
            candidates.append((t.index,merit))
        }
        candidates.sort{$0.1==$1.1 ? $0.0<$1.0:$0.1>$1.1}
        return Set(candidates.prefix(6).map{$0.0})
    }

    func rank(full:Bool,cancelled:()->Bool)->[[Pick]] {
        let biases=moveNames.indices.map(bias)
        var options=[[Pick]]()
        var bestLink:Pick?
        let bassIDs=full ? loopCandidates():[]
        let ahead=forecast && !looping ? PickCue.opportunities(a,a.words):[]
        for target in targets {
            if cancelled(){return []}
            let t=target.track
            let match=DeckMatch(a.track,speed:a.speed,shift:shift,locked:locked,to:t)
            let b=target.side(speed:match.rate)
            let launch=ahead.isEmpty ? nil:ahead[t.index%ahead.count]
            let future=RecordSide(track:a.track,position:launch ?? a.position,speed:a.speed,length:a.length,grid:a.grid,
                                  frames:a.frames,map:a.map,words:a.words,hints:a.hints)
            let fit=PickFit(a:future,b:b,match:match,looping:looping,bias:biases)
            var choices=fit.moves(favorite:target.favorite,full:full,bass:bassIDs.contains(t.index),
                                  sourceCents:locked ? Double(shift)*100:1200*log2(a.speed))
            if !allowParts {choices.removeAll{splitMove($0.style)}}
            if allowParts,full,!looping,fit.harmonic,let cue=PairRoutine.find(a.track,t),
               let plan=cue.plan(future,b,limit:b.length) {
                let base=choices.map(\.score).max() ?? (target.familiar ? 8:4)
                let reason=cue.detail+"   /   "+timeString(plan.incomingSwitch)
                choices.removeAll{$0.style==cue.style}
                choices.append(Pick(track:t,style:cue.style,why:reason,score:base+2.5+0.23*plan.score,link:nil,routine:cue))
            }
            // Use the strict, time-bounded hook search and the live level test.
            // Keep a single winner even in the alternatives menu.
            if full,!looping,direction==0,!history.suffix(7).contains(9),target.grid != nil,!choices.contains(where:{$0.routine != nil}),
               let left=a.map,let right=b.map,
               let link=wordplay.best(a.track,t,gridA:a.grid,gridB:b.grid,match:match,
                    after:a.position+4*a.beat+1.1,before:min(a.length-0.2,a.position+24),
                    limit:min(b.length*0.60,b.length-32),hints:b.hints),
               link.quality>=1.08,Wordplay.balanced(left,right,link,beat:a.beat),
               link.quality>(bestLink?.link?.quality ?? 0) {
                let reason="“"+link.word.uppercased()+"”   "+timeString(link.outTime)+" → "+timeString(link.inTime)+"   /   Matched beat and key"
                let score=(choices.map(\.score).max() ?? 0)+0.45
                bestLink=Pick(track:t,style:9,why:reason,score:score,link:link)
            }
            if let launch {
                for j in choices.indices {
                    choices[j].cue=PickCue(from:a.track.key,to:b.track.key,at:launch,style:choices[j].style,
                                           tempo:a.speed,grid:a.grid,shift:shift,locked:locked)
                }
            }
            // A prepared pair competes for a normal slot. Test the real
            // recording and the next reachable break, not the generic
            // forecast or a target speed chosen for a conventional blend.
            if allowParts,!looping,shift==0,let route=AlbumRoute.match(a.track,t),
               let point=route.cue(a,target.side(speed:1)),point.prepareAt>a.position {
                let base=choices.map(\.score).max() ?? (target.familiar ? 8:4)
                let cue=PickCue(from:a.track.key,to:t.key,at:point.prepareAt,style:route.style,
                                tempo:a.speed,grid:a.grid,shift:shift,locked:locked,album:route)
                let reason=route.detail+"   /   "+timeString(point.hit)
                choices.removeAll{$0.style==route.style}
                choices.append(Pick(track:t,style:route.style,why:reason,
                    score:base+4.75+biases[route.style],link:nil,cue:cue))
            }
            guard !choices.isEmpty else{continue}
            choices.sort{$0.score==$1.score ? $0.style<$1.style:$0.score>$1.score}
            options.append(choices)
        }
        if let winner=bestLink {
            if let j=options.firstIndex(where:{$0[0].track.index==winner.track.index}) {
                options[j].insert(winner,at:0)
            } else {options.append([winner])}
        }
        return options
    }
}

private struct PickList {
    var rows=[Pick]()
    var choices=[Int:[Pick]]()
    init(_ options:[[Pick]]) {
        // The engine can compare every valid move privately. The crate
        // publishes only the winner for each of twelve different recordings.
        for list in options where !list.isEmpty {
            choices[list[0].track.index]=list
            rows.append(list[0])
        }
    }
}

extension Booth {
    var scoringPicks:Bool {pickWorker.pending != nil}
    var hasLivePickSource:Bool {
        guard decks.count==2,let t=decks[programSide].track else{return false}
        return pickWorker.source==t.index && pickWorker.sourceKey==t.key
    }
    var pickLock:String? {
        if decks.allSatisfy({$0.running}) {return "BOTH LIVE"}
        if performingSet || isBusy {return "MIXING"}
        if hasLater {return "MIX QUEUED"}
        if !loading.isEmpty {return "LOADING"}
        if preview != nil {return "CUE HELD"}
        return nil
    }
    func visiblePicks()->[Pick] {
        guard decks.count==2,let source=decks[programSide].track,
              pickWorker.source==source.index,pickWorker.sourceKey==source.key else{return []}
        let offset=max(0,min(pickScroll,picks.count-pickRowsVisible))
        return Array(picks.dropFirst(offset).prefix(pickRowsVisible))
    }
    func hasOtherMoves(_ row:Pick)->Bool {
        (pickWorker.choices[row.track.index]?.count ?? 0)>1
    }

    private func recommendationTarget(_ t:Track)->PickTarget? {
        guard t.file != nil,!played.contains(t.key),let length=lengths[t.index],length>6 else{return nil}
        let measured=CueLibrary.shared.measured(t)
        return PickTarget(track:measured?.0 ?? t,length:length,grid:measured?.1,hints:CueLibrary.shared.hints(t),
                          words:transcripts[t.index] ?? [],favorite:starred.contains(t.key))
    }

    func updatePicks() {
        let i=programSide,d=decks[i]
        guard let origin=d.track else{return}
        let source=RecordSide(track:origin,position:d.position,speed:Double(d.speed.rate),
            length:d.duration,grid:d.grid,frames:Int(d.buffer.frameLength),map:d.phrases,
            words:transcripts[origin.index] ?? [],hints:CueLibrary.shared.hints(origin))
        let other=decks[1-i].track.index
        var stamp=Hasher()
        stamp.combine(records.choice.key)
        stamp.combine(origin.index);stamp.combine(origin.key);stamp.combine(other);stamp.combine(source.speed)
        stamp.combine(d.keyLock);stamp.combine(d.speed.shift);stamp.combine(d.loopStart)
        stamp.combine(source.grid);stamp.combine(origin.bpm);stamp.combine(direction)
        stamp.combine(origin.stem?.frames);stamp.combine(origin.bassMap?.frames)
        stamp.combine(origin.bassMap?.stereoReady);stamp.combine(origin.analysis?.neuralStamp)
        let allowParts=d.stems.ready && !d.stems.changed
        stamp.combine(allowParts);stamp.combine(d.running)
        // Musical deadlines drive refresh. A bar rolling by never changes
        // either an unexpired song or its technique.
        if !d.running {stamp.combine(source.position)}
        let rewind=source.position<pickWorker.lastPosition-0.35
        pickWorker.lastPosition=source.position
        stamp.combine(recentMoves);stamp.combine(stamps[origin.index])
        var targets=[PickTarget]()
        var withheld=Set(library.lazy.filter{self.played.contains($0.key) || self.hiddenTracks.contains($0.key)}.map{$0.song.record})
        withheld.insert(origin.song.record);withheld.insert(decks[1-i].track.song.record)
        for t in suggestionCrate where t.file != nil && !withheld.contains(t.song.record) {
            guard let target=recommendationTarget(t) else{continue}
            stamp.combine(t.index);stamp.combine(t.key);stamp.combine(t.song.record)
            stamp.combine(target.length);stamp.combine(t.analysis?.stamp)
            // Stem completion and re-gridding can update a recording in
            // place while its file stamp and decoded duration stay equal.
            stamp.combine(target.grid ?? t.analysis?.grid);stamp.combine(t.analysis?.neuralStamp)
            stamp.combine(t.bassMap?.stereoReady)
            stamp.combine(t.bpm);stamp.combine(t.stem?.frames);stamp.combine(t.bassMap?.frames)
            stamp.combine(target.hints.pads);stamp.combine(target.hints.saved)
            stamp.combine(stamps[t.index]);stamp.combine(target.favorite)
            targets.append(target)
        }
        let signature=stamp.finalize()
        let preserve=pickWorker.signature==signature && !rewind && d.running
        if preserve && (source.position<pickWorker.refreshAt || pickWorker.pending != nil) {return}
        if !d.running && pickWorker.signature==signature {return}
        let retained=preserve ? pickWorker.choices.filter { _,rows in
            guard let pick=rows.first else{return false}
            if let cue=pick.cue {return cue.at>source.position}
            if let word=pick.link {return word.outTime>source.position+4*source.beat+1.1}
            return false
        } : [:]
        pickWorker.signature=signature
        pickWorker.pending?.cancel();pickWorker.pending=nil
        pickTicket &+= 1
        let before=shortlist.version
        if pickWorker.source==origin.index && pickWorker.sourceKey != origin.key {shortlist.reset()}
        shortlist.enter(source:origin.index,filter:records.choice.key,intent:direction)
        let ticket=pickTicket,reset=before != shortlist.version || pickWorker.source != origin.index
        pickWorker.source=origin.index;pickWorker.sourceKey=origin.key
        if reset {
            picks=[];pickScroll=0;pickWorker.choices=[:]
        }else {
            // A hide or play can happen while the next phrase is still being
            // scored. Commit removals through the same page and version logic.
            let eligible=Dictionary(uniqueKeysWithValues:targets.map{($0.track.index,$0.track.key)})
            let count=pickWorker.choices.count
            pickWorker.choices=pickWorker.choices.filter{ id,entries in
                guard let key=eligible[id] else{return false}
                return entries.first?.track.key==key
            }
            if count != pickWorker.choices.count {showPage(0)}
        }
        let missing=retained.isEmpty ? targets:targets.filter{retained[$0.track.index]==nil}
        let search=PickSearch(a:source,locked:d.keyLock,shift:d.speed.shift,looping:d.loopStart != nil,
                              targets:missing,history:recentMoves,direction:direction,wordplay:wordplay,allowParts:allowParts,forecast:d.running)
        if CommandLine.arguments.contains("--check") {
            let full=CommandLine.arguments.contains{["--recommendations","--check-pin","--browser","--screens","--trials","--phrase-check","--full-auto"].contains($0)}
            installPicks(PickList(search.rank(full:full,cancelled:{false})),keeping:retained)
            return
        }
        let flag=DispatchWorkItem{}
        pickWorker.pending=flag
        pickWorker.queue.async { [weak self] in
            guard !flag.isCancelled else{return}
            let result=search.rank(full:true,cancelled:{flag.isCancelled})
            guard !flag.isCancelled else{return}
            let list=PickList(result)
            DispatchQueue.main.async { [weak self] in
                guard let self,self.pickTicket==ticket,self.pickWorker.pending===flag,!flag.isCancelled else{return}
                self.pickWorker.pending=nil
                guard let lead=self.decks[self.programSide].track,lead.index==origin.index,lead.key==origin.key else{
                    self.pickWorker.signature=nil;return
                }
                self.installPicks(list,keeping:retained)
            }
        }
    }
    private func installPicks(_ list:PickList,keeping held:[Int:[Pick]]=[:]) {
        let source=decks[programSide],now=source.position
        let valid=held.filter { _,items in
            if let cue=items.first?.cue {return cue.at>now}
            if let link=items.first?.link {return link.outTime>now+4*source.beat+1.1}
            return false
        }
        var fresh=list.choices
        if valid.values.contains(where:{$0.first?.link != nil}) {
            fresh=fresh.compactMapValues{rows in
                let remaining=rows.filter{$0.link==nil}
                return remaining.isEmpty ? nil:remaining
            }
        }
        pickWorker.choices=fresh.merging(valid){_,stable in stable}
        pickWorker.refreshAt=pickWorker.choices.values.compactMap {group -> Double? in
            if let cue=group.first?.cue {return cue.at}
            return group.first?.link.map{$0.outTime-4*source.beat-1.1}
        }.min() ?? (now+max(5,source.beat*12))
        showPage(0)
    }
    func showPage(_ step:Int,version:Int?=nil) {
        guard let lead=decks[programSide].track,lead.index==pickWorker.source,lead.key==pickWorker.sourceKey,
              version==nil || version==shortlist.version else{return}
        if step != 0 {
            guard pickLock==nil,step>0 ? shortlist.more:shortlist.back else{return}
        }
        shortlist.refresh(pickWorker.choices,playing:lead,starred:starred,navigate:step,scroll:pickScroll)
        picks=shortlist.rows
        pickScroll=max(0,min(shortlist.offset,picks.count-pickRowsVisible))
        needsDisplay=true
    }
    func loadPick(_ id:Int,style:Int,version:Int?=nil,row:Int?=nil,target:Int?=nil) {
        guard assist,!showSet,pickLock==nil else{return}
        guard let selection=resolvePick(id,style:style,version:version,row:row,target:target) else{
            message="The mix has changed • choose another suggestion";return
        }
        load(selection.pick.track,selection.deck,pick:selection.pick)
    }
    func resolvePick(_ id:Int,style:Int,version:Int?,row:Int?,target:Int?)->(pick:Pick,deck:Int)? {
        let lead=programSide
        guard let source=decks[lead].track else{return nil}
        // A wheel event can move a row before AppKit redraws the old hit
        // rectangles. Validate the exact displayed row as well as its page.
        let current=visiblePicks()
        guard version==nil || version==shortlist.version,target==nil || target==1-lead,
              row.map({current.indices.contains($0) && current[$0].track.index==id && current[$0].style==style}) ?? true,
              let pick=picks.first(where:{$0.track.index==id && $0.style==style}),
              pick.cue.map({$0.to==pick.track.key && $0.matchesSource(decks[lead])}) ?? true,
              library.indices.contains(id),library[id].key==pick.track.key,
              suggestionCrate.contains(where:{$0.index==id && $0.key==pick.track.key}) &&
              !library.contains(where:{$0.song.record==pick.track.song.record && (played.contains($0.key) || hiddenTracks.contains($0.key))}) &&
              !decks.contains(where:{$0.track?.song.record==pick.track.song.record}),
              pickWorker.source==source.index,pickWorker.sourceKey==source.key else{return nil}
        return (pick,1-lead)
    }
}

// Menu tracking may span multiple bar changes. A command is valid only for
// the same row, destination, recording and still-qualified cue or routine.
private struct PickMoveCommand {
    let version:Int,row:Int,target:Int,primary:Int
    let move:Pick
}
extension Booth {
    func appendPickMoves(to menu:NSMenu,track:Track,at point:NSPoint) {
        guard assist,!showSet,pickLock==nil else{return}
        let shown=visiblePicks()
        guard let row=shown.indices.first(where:{pickRowRect($0).contains(point)}) else{return}
        let primary=shown[row],target=1-programSide
        guard primary.track.index==track.index,primary.track.key==track.key,
              let choices=pickWorker.choices[track.index],
              choices.contains(where:{Shortlist.sameMove($0,primary)}) else{return}
        let alternatives=choices.filter{$0.track.key==track.key && $0.style != primary.style}
        guard !alternatives.isEmpty else{return}
        let title="Load "+(target==1 ? "B":"A")+" with…"
        let moves=NSMenu(title:title)
        for move in [primary]+alternatives {
            let name=move.arrangementTitle ?? moveNames[move.style]
            let summary=move.why.components(separatedBy:"   /   ").first ?? ""
            let label=summary.isEmpty ? name:name+"     ·     "+summary
            let item=moves.addItem(withTitle:label,action:#selector(selectPickMove(_:)),keyEquivalent:"")
            item.target=self;item.tag=move.style;item.toolTip=move.why
            if move.style==primary.style {item.state = .on}
            item.representedObject=PickMoveCommand(version:shortlist.version,row:row,target:target,
                                                   primary:primary.style,move:move)
        }
        menu.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=moves
    }
    private func resolveMove(_ command:PickMoveCommand)->(pick:Pick,deck:Int)? {
        let id=command.move.track.index
        guard assist,!showSet,pickLock==nil,
              let selection=resolvePick(id,style:command.primary,version:command.version,row:command.row,target:command.target),
              let live=pickWorker.choices[id]?.first(where:{Shortlist.sameMove($0,command.move)}) else{return nil}
        return (live,selection.deck)
    }
    @objc private func selectPickMove(_ item:NSMenuItem) {
        guard let command=item.representedObject as? PickMoveCommand else{return}
        guard let selection=resolveMove(command) else{
            message="That move is no longer available • check the latest suggestions";return
        }
        // Use the normal load path so the selected move survives the next
        // refresh. The DJ still presses Mix Now or Mix Later separately.
        load(selection.pick.track,selection.deck,pick:selection.pick)
    }
}

// Exercise the real page logic without loading a deck, writing history or
// assuming the current library has an exact multiple of twelve recordings.
private func auditPickPages(_ pool:[Int:[Pick]],playing:Track)throws {
    var seen=Set<String>()
    let sorted=pool.values.compactMap{$0.first}.sorted{$0.track.index<$1.track.index}
    let tracks=sorted.filter{seen.insert($0.track.song.record).inserted}
    for count in [0,1,7,8,11,12,13,23,24,25] where count<=tracks.count {
        let sample=Dictionary(uniqueKeysWithValues:tracks.prefix(count).map{($0.track.index,[$0])})
        var list=Shortlist(),pages=[[Int]](),left=count
        list.refresh(sample,playing:playing,starred:[])
        guard list.shown.isEmpty else{throw BuildFailure("Hidden rows counted as shown")}
        repeat {
            guard list.rows.count==min(Shortlist.size,left),list.more==(left>Shortlist.size) else{
                throw BuildFailure("Wrong page size or unavailable next page")
            }
            let visible=Array(list.rows.prefix(7))
            list.observe(visible)
            guard !list.observe(visible) else{throw BuildFailure("Repaint aged the browsing history")}
            pages.append(list.rows.map{$0.track.index});left-=list.rows.count
            if list.more {list.refresh(sample,playing:playing,starred:[],navigate:1,scroll:3)}
        } while left>0
        guard Set(pages.flatMap{$0}).count==count else{throw BuildFailure("Duplicate page entry")}
        while list.back {
            pages.removeLast()
            list.refresh(sample,playing:playing,starred:[],navigate:-1,scroll:0)
            guard list.rows.map({$0.track.index})==pages.last,list.offset==3 else{
                throw BuildFailure("Previous suggestions or scroll position changed")
            }
        }
    }
    var list=Shortlist(),offset=0
    for tick in 0..<20 {
        offset=list.scroll(offset,delta:-2,precise:true,starts:tick==0,momentum:false,height:40,limit:5)
    }
    guard offset==1 else{throw BuildFailure("Trackpad flick skipped rows")}
    list.reset()
    guard list.scroll(0,delta:-120,precise:true,starts:false,momentum:true,height:40,limit:5)==0 else{
        throw BuildFailure("Momentum carried over from the previous page")
    }
}

// --check --recommendations exercises the production search on the cached
// library. Keep internal fit coverage separate from what a DJ sees.
private struct PickAudit {
    var visible=Set<Int>(),primary=Set<Int>(),menu=Set<Int>()
    var firstChoice=[Int:Int](),topRows=[Int:Int](),otherMoves=[Int:Int]()
    var pairs=0,alternatives=0,loops=0,links=0,personal=0,shown=0
    mutating func inspect(_ request:PickSearch,intent:String)throws {
        let began=ProcessInfo.processInfo.systemUptime
        let list=PickList(request.rank(full:true,cancelled:{false}))
        let ms=Int(((ProcessInfo.processInfo.systemUptime-began)*1000).rounded())
        let a=request.a,byID=Dictionary(uniqueKeysWithValues:request.targets.map{($0.track.index,$0)})
        var shelf=Shortlist()
        shelf.refresh(list.choices,playing:a.track,starred:Set(request.targets.filter(\.favorite).map{$0.track.key}))
        let first=Array(shelf.rows.prefix(7)),styles=first.map(\.style)
        let menus=list.choices.values.flatMap{$0}
        guard Set(list.rows.map{$0.track.index}).count==list.rows.count,
              menus.filter({$0.style==9}).count<=1 else{throw BuildFailure("Duplicate songs or repeated Wordplay")}
        for row in list.rows {
            guard row.track.index != a.track.index,let target=byID[row.track.index],
                  let choices=list.choices[row.track.index],choices.contains(where:{$0.style==row.style}),
                  Set(choices.map(\.style)).count==choices.count else{throw BuildFailure("Invalid suggestion or menu")}
            let match=DeckMatch(a.track,speed:a.speed,shift:request.shift,locked:request.locked,to:target.track)
            let b=target.side(speed:match.rate),ratio=a.track.bpm*a.speed/max(1,b.track.bpm)
            for pick in choices {
                let kind=pick.style
                guard moveNames.indices.contains(kind),pick.score.isFinite,!pick.why.isEmpty,
                      pick.track.index==row.track.index,(kind==9)==(pick.link != nil) else{
                    throw BuildFailure("Invalid transition detail")
                }
                if longOverlap(kind) || kind==0 || (10...15).contains(kind) || kind==29 || kind==PitchArrange.style {
                    guard match.synced && match.compatible else{throw BuildFailure("Unsafe overlap • "+moveNames[kind])}
                }
                if splitMove(kind) && !(a.bassMap?.stereoReady==true && b.bassMap?.stereoReady==true && a.stem != nil && b.stem != nil) {
                    throw BuildFailure("Missing stereo parts • "+moveNames[kind])
                }
                if stemMove(kind) && (a.stem==nil || (kind != 30 && b.stem==nil)) {
                    throw BuildFailure("Missing vocal stem • "+moveNames[kind])
                }
                if kind==19 && MetricPivot(ratio)==nil {throw BuildFailure("Pivot loop without the required pulse")}
                if kind==25 && (!(0.62...1.58).contains(1/ratio) || abs(1/ratio-1)<=0.012) {
                    throw BuildFailure("Tempo Ramp outside the supported range")
                }
                if kind==9 {
                    guard request.direction==0,!request.history.suffix(7).contains(9),
                          let link=pick.link,link.quality>=1.08,match.compatible,match.synced,
                          link.outTime>a.position+4*a.beat,link.outTime<a.position+24.01,
                          let x=a.map,let y=b.map,Wordplay.balanced(x,y,link,beat:a.beat) else{
                        throw BuildFailure("Wordplay escaped strict checks")
                    }
                    links+=1
                }
                if kind==16 {
                    let fit=PickFit(a:a,b:b,match:match,looping:false,bias:[])
                    guard match.synced,let p=fit.groove(0),p.match.valid,
                          p.match.confidence>=0.70,p.match.rhythm>=0.55 else{
                        throw BuildFailure("Missing automatic bass match")
                    }
                    loops+=1
                }
                if kind != row.style {otherMoves[kind,default:0]+=1}
            }
        }
        if let winner=styles.first {firstChoice[winner,default:0]+=1}
        for kind in styles {topRows[kind,default:0]+=1}
        personal+=first.filter{byID[$0.track.index]?.familiar==true}.count
        shown+=first.count;pairs+=list.rows.count;alternatives+=menus.count-list.rows.count
        visible.formUnion(styles);primary.formUnion(list.rows.map(\.style));menu.formUnion(menus.map(\.style))
        let names=first.map{$0.track.title+" · "+moveNames[$0.style]}.joined(separator:" | ")
        print("Source",a.track.title,timeString(a.position),intent,"•",ms,"ms •",Set(styles).count,
              "visible styles •",Set(menus.map(\.style)).count,"compatible styles •",names)
    }

    func report() {
        print("Recommendation pairs",pairs,"additional choices",alternatives,"familiar in first seven",
              "\(personal)/\(shown)","bass matches",loops,"word links",links)
        func summary(_ title:String,_ styles:Set<Int>) {
            print(title,"\(styles.count)/\(moveNames.count)",styles.sorted().map{moveNames[$0]}.joined(separator:", "))
        }
        summary("Top seven",visible);summary("Primary rows",primary);summary("Qualified moves",menu)
        summary("No match in these windows",Set(moveNames.indices).subtracting(menu))
        print("Move | first place | top seven | alternate")
        for k in moveNames.indices {
            print(moveNames[k],"|",firstChoice[k,default:0],"|",topRows[k,default:0],"|",otherMoves[k,default:0])
        }
    }
}

extension Booth {
    private func auditPickMenu()throws {
        let rows=visiblePicks()
        guard let row=rows.firstIndex(where:hasOtherMoves) else{return}
        let pick=rows[row],id=pick.track.index,point=NSPoint(x:900,y:pickRowRect(row).midY)
        let menu=libraryMenu(at:point)
        let commands=menu?.items.flatMap{$0.submenu?.items ?? []}.compactMap{$0.representedObject as? PickMoveCommand} ?? []
        guard let options=pickWorker.choices[id],commands.count>1,commands.count==options.count,
              Set(commands.map{$0.move.style})==Set(options.map(\.style)),
              commands.first?.move.style==pick.style else{throw BuildFailure("Wrong qualified moves for suggestion")}
        for command in commands {
            guard let found=resolveMove(command),found.deck==1-programSide,found.pick.track.key==pick.track.key,
                  Shortlist.sameMove(found.pick,command.move) else{throw BuildFailure("Wrong deck, file or move in submenu")}
        }
        // Expire one alternate while the menu is open. The primary row is
        // still valid, but the older menu entry must no longer load it.
        let stale=commands[1]
        pickWorker.choices[id]=options.filter{$0.style != stale.move.style}
        defer {pickWorker.choices[id]=options}
        guard resolveMove(stale)==nil else{throw BuildFailure("Expired alternate was selectable")}
    }
    func auditRecommendations(_ shot:(NSView,String)->Void)throws {
        guard CommandLine.arguments.contains("--check"),CommandLine.arguments.contains("--recommendations"),
              loading.isEmpty,!isBusy,!hasLater,!decks.contains(where:{$0.running}) else{
            throw BuildFailure("Run --check --recommendations with both decks paused")
        }
        let originalCross=cross,originalActive=active,oldStyle=style,oldChosen=chosen,oldShelf=shortlist
        let oldScroll=pickScroll
        let oldStars=starred,oldPlayed=played,oldHistory=recentMoves,oldMessage=message
        let a=decks[0],b=decks[1],left=a.volume,right=b.volume
        // Change only in-memory state. Don't trigger either player, change
        // preferences on disk or replace the PCM attached to a deck.
        defer {
            a.running=false;b.running=false;a.volume=left;b.volume=right
            cross=originalCross;active=originalActive;style=oldStyle;chosen=oldChosen
            starred=oldStars;played=oldPlayed;recentMoves=oldHistory;message=oldMessage
            shortlist=oldShelf;pickWorker.invalidate();rank();pickScroll=oldScroll
        }
        func check(_ ok:Bool,_ label:String)throws {
            if !ok {throw BuildFailure("Recommendation audit • "+label)}
        }
        played=[];recentMoves=[];shortlist.reset(clearHistory:true);pickWorker.invalidate()
        a.volume=0.85;b.volume=0.85;cross=0.5;active=1;a.running=true
        try check(programSide==0 && canQueue && pad.snapshot(self).launchLabel=="MIX NOW","A at center")
        cross=0.92;try check(programSide==0,"Only playing A lost the lead")
        cross=0.5;style=14;chosen=true;rank()
        try check(style==14 && chosen,"Ranking altered the DJ's selected move")
        guard let row=picks.first else{throw BuildFailure("Prepare local tracks for the recommendation audit")}
        try check(!picks.contains{hiddenTracks.contains($0.track.key) || $0.track.index==a.track.index ||
            $0.track.index==b.track.index},"Hidden or loaded song returned")
        try check(picks.allSatisfy{candidate in pickWorker.choices[candidate.track.index]?.contains(where:{$0.style==candidate.style})==true},"Invisible primary move")
        try auditPickPages(pickWorker.choices,playing:a.track)
        try auditPickMenu()
        shot(self,"Recommendations")
        let top=picks.map{$0.track.index},initial=shortlist.version
        let available=Set(pickWorker.choices.values.compactMap{$0.first?.track.song.record}).count
        let remote = pad.snapshot(self)
        guard let header=remote.shelf,let list=remote.suggestions,let first=list.first else{
            throw BuildFailure("Missing iPad shortlist")
        }
        try check(list.map(\.track)==top && list.map(\.style)==picks.map(\.style)
                    && list.map(\.at)==picks.map{$0.cue?.at},"iPad changed order, move or timing")
        try check(pad.snapshot(self,after:header).suggestions==nil,"Resending all rows on meter frames")
        let loadFirst = PadCommand(action:"pickLoad",deck:1,value:0,shelf:header,
                                  pickTrack:first.track,pickStyle:first.style,pickTime:first.at)
        let beforeTrial=previewJob
        let staleOutput=(remote.previewOutput ?? 0) &+ 1
        pad.handle(PadCommand(action:"pickTrial",deck:1,value:0,shelf:header,
            pickTrack:first.track,pickStyle:first.style,pickTime:first.at,previewOutput:staleOutput,stopTrial:false))
        try check(previewJob==beforeTrial && loading.isEmpty,"Private trial followed a stale output")
        var wrong=loadFirst
        wrong.pickTrack = -1;pad.handle(wrong)
        pad.handle(PadCommand(action:"pickPage",deck:0,value:1,shelf:header))
        try check(loading.isEmpty && shortlist.version==initial,"Mismatched iPad load or target")
        try check(top.count==min(Shortlist.size,available) && shortlist.more==(available>top.count),"Incorrect first page")
        let found=resolvePick(row.track.index,style:row.style,version:initial,row:0,target:1)
        try check(found?.deck==1 && found?.pick.track.key==row.track.key,"Wrong file or deck for displayed row")
        try check(resolvePick(row.track.index,style:row.style,version:initial,row:0,target:0)==nil,"Stale destination")
        if shortlist.more {
            let offset=max(0,min(3,picks.count-pickRowsVisible))
            pickScroll=offset
            if offset>0 {
                try check(resolvePick(row.track.index,style:row.style,version:initial,row:0,target:1)==nil,"Stale row after scroll")
            }
            pad.handle(PadCommand(action:"pickPage",deck:1,value:1,shelf:header))
            pad.handle(loadFirst)
            try check(loading.isEmpty,"Expired iPad row loaded a song")
            try check(shortlist.back && picks.count==min(Shortlist.size,available-top.count)
                && !picks.contains{top.contains($0.track.index)},"Missing or repeated next-page song")
            loadPick(row.track.index,style:row.style,version:initial)
            try check(loading.isEmpty,"Stale click loaded a different song")
            shot(self,"RecommendationsMore")
            pickScroll=max(0,picks.count-pickRowsVisible)
            let displayed=visiblePicks()
            guard let target=displayed.last?.track else{throw BuildFailure("Empty next page")}
            let menu=libraryMenu(at:NSPoint(x:900,y:pickRowRect(displayed.count-1).midY))
            try check(menu?.items.first?.title.hasPrefix(target.title)==true,"Context menu used the wrong song")
            showPage(-1)
            try check(picks.map{$0.track.index}==top && pickScroll==offset,"Back lost the original songs or offset")
            pickScroll=0
        }
        b.running=true
        for fader in [0.49,0.51,0.49,0.50] {
            cross=fader;try check(programSide==0,"Center jitter changed the leader")
        }
        try check(pickLock != nil && !canQueue,"Both-live lock")
        let status=message
        loadPick(row.track.index,style:row.style)
        try check(loading.isEmpty && a.running && b.running && message==status && chosen && style==14,"Busy load")
        shot(self,"RecommendationsLocked")
        b.volume=0.15;cross=0.62;try check(programSide==0,"Channel level ignored")
        b.volume=0.85;cross=0.8;try check(programSide==1,"No handoff to louder B")
        a.running=false;cross=0.05
        try check(programSide==1 && canQueue && pad.snapshot(self).launchLabel=="MIX NOW","B lost lead")
        a.running=true;b.running=false;cross=0.5
        played.insert(row.track.key);recentMoves=[9,row.style];rank()
        try check(!picks.contains{$0.track.key==row.track.key} && pickWorker.choices[row.track.index]==nil,
                  "Played song returned")
        try check(!pickWorker.choices.values.contains{group in group.contains{$0.style==9}},"Wordplay repeated too soon")
        played.remove(row.track.key);recentMoves=[];rank()
        try check(pickWorker.choices[row.track.index] != nil,"Fresh song did not return to the pool")
        if let sample=picks.first(where:{$0.track.discovery && !starred.contains($0.track.key)}) ??
            picks.first(where:{!starred.contains($0.track.key)}) {
            let id=sample.track.index
            if let trial=pickWorker.choices[id]?.first(where:{$0.style != 9 && $0.style != 16}) {
                starred.insert(sample.track.key);rank()
                let score=pickWorker.choices[id]?.first(where:{$0.style==trial.style})?.score
                try check((score ?? -.infinity)>trial.score+1,"Star failed to promote a song")
                starred=oldStars
            }
        }
        print("Lead, iPad, lock, history, preference, twelve-song picks and selection checks passed")
        let pool=crate.compactMap(recommendationTarget).filter{$0.track.analysis != nil && $0.track.bpm>0 && $0.length>45}
        guard pool.count>=3 else{throw BuildFailure("Need three analyzed tracks")}
        var leads=pool.filter{$0.track.index==a.track.index || $0.track.index==b.track.index}
        // Include several tempos and listening positions independent of the
        // result they produce. No score or musical threshold is relaxed here.
        for bpm in [85.0,95,104,116,125,134,145,160] {
            let available=pool.filter{item in !leads.contains{$0.track.index==item.track.index}}
            if let sample=available.min(by:{abs($0.track.bpm-bpm)<abs($1.track.bpm-bpm)}) {leads.append(sample)}
        }
        var report=PickAudit()
        for (k,lead) in leads.enumerated() {
            let cue=lead.hints.drop ?? lead.track.analysis!.opening
            let beat=60/lead.track.bpm
            let at=[cue-14*beat,lead.length*0.34,lead.length*0.52][k%3]
            let source=lead.side(speed:1,at:clamp(at,0,lead.length-30))
            let intent=k%intents.count
            let request=PickSearch(a:source,locked:true,shift:0,looping:false,
                                   targets:pool.filter{$0.track.index != lead.track.index},
                                   history:[],direction:intent,wordplay:wordplay)
            try report.inspect(request,intent:intents[intent])
        }
        report.report()
        try check(report.pairs>0 && !report.visible.isEmpty,"No usable recommendations")
    }
}

// The loaded pair can be absent from Suggested Next (already played, outside
// the selected crate, or on the second deck). Score it directly and keep the
// result while browsing banks. No planning, file I/O or deck changes in draw.
final class BankTips {
    private let queue=DispatchQueue(label:"local.relay.move-fit",qos:.utility)
    private var pending:DispatchWorkItem?
    private var context:Int?
    private let testing=CommandLine.arguments.contains("--check")
    private var sampled = -Double.infinity
    private var refresh = 0.0
    private var offers=[Pick]()
    private(set) var evaluating=false

    static func shortlist(_ items:[Pick])->[Pick] {
        var result=[Pick]()
        for bank in MoveBank.banks {
            let sorted=items.filter{bank.indices.contains($0.style)}.sorted {
                $0.score==$1.score ? $0.style<$1.style:$0.score>$1.score
            }
            guard let best=sorted.first else{continue}
            result.append(best)
            if let second=sorted.dropFirst().first,second.score>=best.score-0.55 {
                result.append(second)
            }
        }
        return result
    }

    private func key(_ b:Booth)->Int? {
        guard b.assist,!b.isBusy,!b.performingSet,b.loading.isEmpty,b.decks.count==2 else{return nil}
        let i=b.programSide,a=b.decks[i],d=b.decks[1-i]
        guard let left=a.track,let right=d.track,left.key != right.key,
              a.buffer != nil,d.buffer != nil else{return nil}
        var h=Hasher()
        h.combine(i);h.combine(b.direction);h.combine(b.recentMoves)
        for deck in [a,d] {
            h.combine(deck.track.key);h.combine(deck.grid);h.combine(deck.track.bpm)
            h.combine(deck.keyLock);h.combine(deck.speed.shift);h.combine(deck.speed.rate)
            h.combine(deck.loopStart);h.combine(deck.running);h.combine(deck.cue);h.combine(deck.manualCue)
            h.combine(deck.stems.changed);h.combine(deck.stems.ready)
            h.combine(deck.track.stem?.frames);h.combine(deck.track.bassMap?.stereoReady)
            h.combine(b.transcripts[deck.track.index]?.count)
            if !deck.running {h.combine(deck.position)}
        }
        return h.finalize()
    }

    func visible(_ b:Booth,allBanks:Bool=false)->[Pick] {
        guard !offers.isEmpty,let valid=context,valid==key(b) else{return []}
        let side=b.programSide,deck=b.decks[side]
        guard deck.position>=sampled-0.35,deck.position<sampled+16*deck.beat else{return []}
        return offers.filter{(allBanks || b.bankRange.contains($0.style)) && b.assistIssue(to:1-side,route:.move($0.style))==nil}
    }

    // Keep the iPad menu and the Mac's current bank on the same test.
    // These two arrangements and the selected word cue bypass generic fit.
    func starred(_ b:Booth,_ tips:[Pick])->Set<Int> {
        guard b.assist,!b.isBusy,!b.hasLater,!b.performingSet,b.loading.isEmpty,
              b.fullAuto==nil,b.decks.count==2 else{return []}
        var result=Set(tips.map(\.style))
        if b.suggested==9,b.chosenPair != nil,!b.customStems {result.insert(9)}
        let side=b.programSide,a=b.decks[side],d=b.decks[1-side]
        if let from=a.track,let to=d.track,let route=AlbumRoute.match(from,to),
           route.plan(a,d) != nil {result.insert(route.style)}
        return result
    }

    func update(_ b:Booth,force:Bool=false) {
        guard force || (!testing && b.clock>=refresh) else{return}
        refresh=b.clock+0.36
        guard let signature=key(b) else {
            pending?.cancel();pending=nil;evaluating=false;context=nil;offers=[]
            return
        }
        let i=b.programSide,d=b.decks[i],next=b.decks[1-i]
        let position=d.position
        guard signature != context || position<sampled-0.35 || position>=sampled+16*d.beat else{return}
        pending?.cancel()
        offers=[]
        context=signature;sampled=position
        let match=DeckMatch(d,next)
        func side(_ deck:Deck,_ speed:Double)->RecordSide {
            RecordSide(track:deck.track,position:deck.position,speed:speed,length:deck.duration,grid:deck.grid,
                frames:Int(deck.buffer.frameLength),map:deck.phrases,words:b.transcripts[deck.track.index] ?? [],
                hints:CueLibrary.shared.hints(deck.track))
        }
        let a=side(d,Double(d.speed.rate)),target=side(next,match.rate)
        let from=SongSide(d),to=SongSide(next)
        let manual=next.manualCue || abs(to.position-next.cue)>0.02
        let looping=d.loopStart != nil || next.loopStart != nil || next.running
        let custom=b.customStems,parts=d.stems.ready && next.stems.ready
        let search=PickSearch(a:a,locked:d.keyLock,shift:d.speed.shift,looping:looping,
                              targets:[],history:b.recentMoves,direction:b.direction,wordplay:b.wordplay)
        let task=DispatchWorkItem{}
        pending=task;evaluating=true
        queue.async { [weak self,weak b] in
            guard !task.isCancelled else{return}
            let fit=PickFit(a:a,b:target,match:match,looping:looping,bias:moveNames.indices.map(search.bias))
            let picks=fit.moves(favorite:false,full:true,bass:true,sourceCents:from.cents)
            let valid=picks.filter { pick in
                let k=pick.style
                if task.isCancelled || (custom && AssistRoute.move(k).needsAll) {return false}
                if splitMove(k) && (!parts || a.bassMap?.stereoReady != true || target.bassMap?.stereoReady != true) {return false}
                guard renderedMove(k) else{return true}
                if looping {return false}
                var incoming=to
                if match.synced && k != 25 {incoming.speed=match.rate;incoming.shift=match.shift;incoming.locked=true}
                let ratio=from.beat*incoming.speed/from.speed/incoming.beat
                if k==19 && MetricPivot(1/ratio)==nil {return false}
                if k==25 && (!(0.62...1.58).contains(ratio) || abs(ratio-1)<=0.012) {return false}
                // Pin the same manual cue and require a real edit of that
                // kind. Never render PCM, trigger a deck or accept a fallback.
                var request=EditRequest(source:from,incoming:incoming,style:k,match:match,
                    entries:target.hints,wordsA:a.words,wordsB:target.words,chosen:true,manual:manual,customStems:custom)
                return request.plan()?.kind==k
            }
            guard !task.isCancelled else{return}
            let best=Self.shortlist(valid)
            DispatchQueue.main.async { [weak self,weak b] in
                guard let self,let b,self.pending===task else{return}
                self.pending=nil;self.evaluating=false
                guard self.key(b)==signature else{self.context=nil;return}
                self.offers=best;b.needsDisplay=true
            }
        }
    }
}
