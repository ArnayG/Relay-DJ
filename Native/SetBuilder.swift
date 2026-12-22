import AVFoundation
import Foundation

private let crateTags:[String:[String]]=(try? JSONDecoder().decode([String:[String]].self,from:Data(contentsOf:dataRoot.appendingPathComponent("genres.json")))) ?? [:]
extension Track {
    var crates:[String] {
        if let classifications {return classifications}
        guard let file else{return []}
        if file.deletingLastPathComponent().lastPathComponent=="Party" {
            if let tags=partyTags[file.lastPathComponent],!tags.isEmpty {return tags}
        }
        return crateTags[file.lastPathComponent] ?? ["Other"]
    }
}
struct SetRow {
    let track:Track,at:Double,cue:Double,grid:Double,length:Double
    var style = -1,reason="Fade out",clip:AVAudioPCMBuffer?
    // Cue and grid index source audio. The timeline and span are wall seconds.
    var tempo=1.0,shift=0,locked=false,blendBars:Int?
    var span=0.0
    var bassMatch:BassMatch?,banks:LoopSignal?
    var routine:PairRoutine?
    var singerTurn:Double?
    var wordEcho:WordEcho?
    var inspection:MixInspection?
    var legacyMix=false
    var transitionTitle:String {wordEcho != nil ? "Word echo":routine?.title ?? (moveNames.indices.contains(style) ? moveNames[style]:"Fade out")}
    var sourceSpan:Double {span*tempo}
    var end:Double {at+span}
}
struct BuildFailure:LocalizedError {
    let errorDescription:String?
    init(_ s:String){errorDescription=s}
}
// Serial work keeps only two decoded tracks and the short transition clips in memory.
private struct PreparedTrack {
    let track:Track,pcm:AVAudioPCMBuffer,grid:Double,map:PhraseMap,opening:Double
    var seconds:Double {Double(pcm.frameLength)/rate}
    init(_ t:Track)throws {
        let b=try t.decode(),len=Double(b.frameLength)/rate
        guard len>36 else{throw BuildFailure("Track too short • "+t.title)}
        let (bpm,phase)=t.analysis.map{($0.bpm,$0.grid)} ?? beatGrid(b)
        grid=phase;pcm=b
        track=t.withBPM(bpm)
        map=t.analysis?.phrases ?? PhraseMap(b,bpm:bpm,grid:phase)
        let start=t.analysis?.opening ?? entrance(b,bpm,phase)
        opening=min(max(0,start),len*0.22)
    }
    func side(_ position:Double)->SongSide {
        var source=SongSide(pcm,track.bpm,grid,position,map)
        source.stem=track.stem;source.bassMap=track.bassMap;source.musicalKey=track.tags?.key
        return source
    }
}

struct SetBuilder {
    let tracks:[Track],lengths:[Int:Double],genres:Set<String>,target:Double,pace:Int
    let voices:[Int:[Word]],wordplay:Wordplay,hints:[Int:EntryHints]
    var stars=Set<String>()
    var arc:SetArc = .open
    var seed=UInt64.random(in:UInt64.min...UInt64.max)
    var pins=SetPins(),recent=[[String]]()

    // Keep time in wall seconds, never in unadjusted file lengths. A row spans
    // the time between two arrivals, so overlap and incoming tails count once.
    func prepare(progress:(Double,String)->Void,cancelled:()->Bool)throws->[SetRow] {
        let pacing=SetPace(pace)
        progress(0.01,"Comparing song orders, tempos and keys…")
        let order=SetOrder(tracks,lengths:lengths,genres:genres,pace:pacing,seconds:target,seed:seed,stars:stars,arc:arc,pins:pins,recent:recent)
        let list=try order.plan(cancelled:cancelled)
        guard let first=list.first else {throw BuildFailure("No eligible local tracks in these genres")}
        let count=list.count
        let length=list.map{lengths[$0.index] ?? 0}
        let tight=target>(length.reduce(0,+)-Double(count)*2)*0.945
        var budget=[Double](repeating:0,count:count+1),capacity=budget
        var speeds=[1.0],shifts=[0],locks=[false],pairs=[DeckMatch]()
        for i in 1..<count {
            let match=DeckMatch(list[i-1],speed:speeds[i-1],shift:shifts[i-1],locked:locks[i-1],to:list[i],allowSync:!tight)
            speeds.append(match.rate);shifts.append(match.shift);locks.append(match.locked);pairs.append(match)
        }
        for i in list.indices.reversed() {
            let wish=pacing.ideal(list[i],length:length[i],phase:Double(i)/Double(max(1,count-1)))
            budget[i]=budget[i+1]+wish
            capacity[i]=capacity[i+1]+max(0,length[i]-2.1)/speeds[i]
        }
        var a=try PreparedTrack(first),at=0.0,rows=[SetRow]()
        let margin=max(0,capacity[0]-target)
        var cue=min(a.opening,margin*0.40,max(0,a.seconds-min(target,pacing.lower)-2.1))
        if a.track.bpm>0 && cue<a.opening {cue=max(0,a.grid+floor((cue-a.grid)/(240/a.track.bpm))*240/a.track.bpm)}
        for (i,t) in list.enumerated() {
            if cancelled(){throw CancellationError()}
            let remaining=target-at,n=count-i,speed=speeds[i]
            var row=SetRow(track:a.track,at:at,cue:cue,grid:a.grid,length:a.seconds)
            row.tempo=speed;row.shift=shifts[i];row.locked=locks[i]
            let playable=(a.seconds-cue-2)/speed
            guard playable>0.1 else{throw BuildFailure("Too little music remains in "+t.title)}
            if n==1 || remaining<24 {
                row.span=min(remaining,playable)
                rows.append(row);break
            }
            let b=try autoreleasepool{try PreparedTrack(list[i+1])}
            if cancelled(){throw CancellationError()}
            progress(0.04+0.94*Double(i)/Double(count),"Mix \(i+1) of \(count-1)   /   "+t.title+" → "+b.track.title)
            let match=pairs[i],nextSpeed=speeds[i+1]
            var side=a.side(cue),next=b.side(b.opening)
            side.speed=speed;side.shift=shifts[i];side.locked=locks[i]
            next.speed=nextSpeed;next.shift=shifts[i+1];next.locked=locks[i+1]
            // Respect the desired pace whenever all remaining songs can carry
            // it. Sparse crates may need a longer cut to hit the requested time.
            let average=remaining/Double(n),portion=remaining/max(1,budget[i])
            let preferred=(budget[i]-budget[i+1])*portion
            let lower=min(pacing.lower,average*0.86)
            let upper=max(pacing.upper,average*1.10)
            let available=max(0.01,min(playable,remaining-Double(n-1)*min(26,average*0.62)))
            let minRequired=max(0,remaining-capacity[i+1])
            let minimum=min(available,max(minRequired,lower,remaining-upper*Double(n-1)))
            let maximum=max(minimum,min(available,upper,remaining-lower*Double(n-1)))
            let desired=clamp(preferred,minimum,maximum)
            let near=cue+desired*speed
            let start=cue+max(minimum,desired-10)*speed,stop=cue+min(maximum,desired+10)*speed
            let window=min(start,stop)...max(start,stop)
            let exit=exitPoint(side,track:t,near:near,range:window)
            let nextWish=(budget[i+1]-budget[i+2])*portion
            let reserve=max(0,remaining-(window.lowerBound-cue)/speed-capacity[i+2])
            let need=max(reserve,min(max(30,nextWish*0.86),(b.seconds-2.1)/nextSpeed))
            let limit=max(0,min(b.seconds*0.68,b.seconds-2.1-need*nextSpeed))
            let candidates=try selectMix(a,b,side,next,match:match,handoff:exit,window:window,limit:limit,history:rows)
            let reviewed=try audition(candidates,cancelled:cancelled)
            let choice=reviewed.plan,edit=choice.edit
            row.span=(edit.start+edit.beats*side.beat-cue)/speed
            row.singerTurn=edit.singerTurn;row.wordEcho=edit.wordEcho
            row.routine=edit.routine;row.style=edit.kind;row.blendBars=edit.bars;row.reason=choice.reason
            if match.synced {
                row.reason+=String(format:" • %.1f BPM",b.track.bpm*nextSpeed)
                if match.shift != 0 {row.reason+=String(format:" • %+d st",match.shift)}
            }
            if cancelled(){throw CancellationError()}
            row.bassMatch=edit.bassMatch;row.banks=reviewed.loops
            row.clip=reviewed.audio;row.inspection=reviewed.inspection
            rows.append(row);at+=row.span;cue=edit.hit;a=b
        }
        guard pins.keys.isSubset(of:Set(rows.map{$0.track.key})),
              pins.opener==nil || rows.first?.track.key==pins.opener,
              pins.closer==nil || rows.last?.track.key==pins.closer else{
            throw BuildFailure("No space for a pinned track • add time or change pace")
        }
        progress(0.99,"Checking the final fade and saving the timeline…")
        return rows
    }

    private func exitPoint(_ a:SongSide,track:Track,near:Double,range:ClosedRange<Double>)->Double {
        guard a.known,let map=a.map else{return near}
        let words=voices[track.index] ?? []
        let bar=a.beat*4
        let aligned=a.grid+((near-a.grid)/bar).rounded()*bar
        var best=range.contains(aligned) ? aligned:near,high = -Double.infinity
        for mark in map.boundaries(from:range.lowerBound,through:range.upperBound) {
            let stop=mark.at
            let cuts=words.contains{$0.start<stop-0.065 && $0.end>stop+0.055 && $0.confidence>=0.55}
            let voice=a.stem?.voiced(stop-0.10,stop+0.10) ?? 0
            let strength=map.density(at:stop-4*a.beat)
            let pastDrop=hints[track.index]?.drop.map{stop>$0 && stop<$0+12*a.beat} ?? false
            let score=mark.weight-0.72*mark.rise+0.57*strength-abs(stop-near)*0.085 - (cuts ? 1.6:0)-voice*0.37-(pastDrop ? 1.3:0)
            if score>high {best=stop;high=score}
        }
        return best
    }
}

private struct MixCandidate {
    let edit:Edit,reason:String,score:Double
}

private struct ReviewedMix {
    let plan:MixCandidate,audio:AVAudioPCMBuffer,loops:LoopSignal?,inspection:MixInspection
    var merit:Double {plan.score-inspection.penalty}
}

private extension SetBuilder {
    /// A clean first choice needs just one render. If the actual overlap
    /// drops out, compare up to two more viable arrangements before saving.
    /// No second pass ever runs on the playback or deck-control threads.
    func audition(_ candidates:[MixCandidate],cancelled:()->Bool)throws->ReviewedMix {
        var selected:ReviewedMix?
        var tried=0,firstCost=0.0
        for candidate in candidates {
            if let selected,tried>=3 || candidate.score<=selected.merit || selected.inspection.penalty<0.8 {break}
            if cancelled(){throw CancellationError()}
            let edit=candidate.edit
            let result:ReviewedMix?
            do {
                result=try autoreleasepool {
                    let clip:AVAudioPCMBuffer,bank:LoopSignal?
                    if edit.bassMatch != nil {
                        guard let audio=LoopSignal(edit) else{return nil}
                        clip=try edit.renderExchange(banks:audio);bank=audio
                    }else{clip=try edit.render();bank=nil}
                    let tail=4*edit.b.beat/(edit.onDeck ? edit.b.speed:1)
                    guard let check=MixInspection(clip,style:edit.kind,beats:Int(edit.beats),tail:tail) else{return nil}
                    return ReviewedMix(plan:candidate,audio:clip,loops:bank,inspection:check)
                }
            }catch is CancellationError {throw CancellationError()}
            catch {continue}
            guard let result else{continue}
            tried+=1
            if tried==1 {firstCost=result.inspection.penalty}
            if result.merit>(selected?.merit ?? -Double.infinity) {selected=result}
        }
        guard let selected else{throw BuildFailure("Could not prepare a playable transition • try a different order")}
        if CommandLine.arguments.contains("--check") && tried>1 {
            print("Compared clips",tried,"from",moveNames[candidates[0].edit.kind],
                  "to",moveNames[selected.plan.edit.kind],"level penalty",firstCost,selected.inspection.penalty)
        }
        return selected
    }

    func selectMix(_ a:PreparedTrack,_ b:PreparedTrack,_ side:SongSide,_ next:SongSide,
                   match:DeckMatch,handoff:Double,window:ClosedRange<Double>,limit:Double,
                   history:[SetRow])throws->[MixCandidate] {
        let marks=hints[b.track.index] ?? EntryHints()
        let left=voices[a.track.index] ?? [],right=voices[b.track.index] ?? []
        let ratio=a.track.bpm*side.speed/max(1,b.track.bpm*next.speed)
        let known=side.known && next.known,close=known && match.synced
        let harmonic=close && match.compatible
        let sourceBeat=side.beat,inBeat=next.beat
        func entry(_ lead:Int)->Double? {
            let earliest=Double(lead)*inBeat
            guard earliest<=limit else{return nil}
            if let anchor=marks.select(next,right,lead:lead,limit:limit){return anchor}
            if let mark=b.map.entry(near:max(earliest,b.opening),leadBeats:lead),mark<=limit {return mark}
            let first=b.grid+ceil((max(earliest,b.opening)-b.grid)/(4*inBeat))*4*inBeat
            if first<=limit {return first}
            let earlier=b.grid+floor((limit-b.grid)/(4*inBeat))*4*inBeat
            return max(earliest,earlier)
        }
        let hit=entry(0) ?? 0
        let liveVoice=side.stem?.voiced(handoff-6*sourceBeat,handoff)
            ?? (left.contains{$0.start<handoff && $0.end>handoff-6*sourceBeat} ? 0.8:0)
        let tailEnergy=a.map.density(at:handoff-4*sourceBeat)
        let landEnergy=b.map.density(at:hit)
        let strong=landEnergy>0.64 && b.map.bass(at:hit)>0.52
        let outgoing=VocalPhrases(side,left),incoming=VocalPhrases(next,right)
        var candidates=[MixCandidate]()
        func offer(_ kind:Int,_ score:Double,_ why:String,at exit:Double?=nil,into landing:Double?=nil,bars:Int?=nil,bass:BassMatch?=nil,routine:PairRoutine?=nil,echo:WordEcho?=nil){
            let end=exit ?? handoff,start=landing ?? hit
            guard window.contains(end),start<=limit+0.0001,start>=0,
                  var e=Edit(prepared:side,next:next,style:kind,exit:end,hit:start,bars:bars),
                  e.start>=side.position+2.8*side.speed else{return}
            e.bassMatch=bass;e.routine=routine;e.wordEcho=echo
            if kind==16 && !e.isLoopExchange {return}
            e=e.phrased(outgoing,incoming,manual:landing != nil && kind != 3,
                        window:window,saved:marks.saved,limit:limit)
            guard e.hit<=limit+0.001,e.start>=side.position+2.8*side.speed else{return}
            if kind==PitchArrange.style {
                guard let plan=PitchArrange.confirmed(e,automatic:true,earliest:side.position) else{return}
                e.pitchPlan=plan
            }
            var merit=score
            if kind != 9 {
                let old=outgoing.seam(e.voiceRelease),new=incoming.seam(e.voiceEntry)
                merit+=min(0.62,old.quality*0.15)
                if old.midLine {merit-=3.9}
                if new.midLine {merit-=2.4}
            }
            for (j,recent) in history.suffix(7).reversed().enumerated() {
                if recent.style==kind {merit-=[4.4,2.75,1.8,1.1,0.65,0.32,0.15][j]}
                if splitMove(kind) && splitMove(recent.style) && j<2 {merit-=0.78}
                if stemMove(kind) && stemMove(recent.style) && j<2 {merit-=1.25}
                if liveExchange(kind) && liveExchange(recent.style) && j==0 {merit-=0.82}
            }
            let motion=UInt64(kind*163+history.count*619+a.track.index*7)
            let variation=Double(((seed ^ motion) &* 0x9e3779b97f4a7c15) >> 54)/1024
            merit+=0.40*variation
            let label=liveExchange(kind) ? "\(e.bars) bars • swap "+timeString(e.hit-e.beats*inBeat/2):why+" • in "+timeString(e.hit)
            candidates.append(MixCandidate(edit:e,reason:routine?.detail ?? label,score:merit))
        }
        if harmonic,!history.suffix(4).contains(where:{$0.style==PitchArrange.style}),
           PitchArrange.ready(side,exit:handoff),
           let riff=PitchArrange.choose(next,cues:PitchArrange.source(side,start:handoff-16*side.beat,
                part:next.pitchPart,from:side.cents,to:next.cents,earliest:side.position),
                preferred:hit,hints:marks,words:right,limit:limit) {
            offer(PitchArrange.style,5.26+riff.bar.quality,"Play "+riff.bar.description,into:riff.hit)
        }
        // Keep wordplay exceptional, phrase-safe and musically compatible.
        if !history.suffix(7).contains(where:{$0.style==9}),
           let link=wordplay.best(a.track,b.track,gridA:a.grid,gridB:b.grid,match:match,
              after:window.lowerBound,before:window.upperBound,limit:limit,hints:marks),
           Wordplay.balanced(a.map,b.map,link,beat:sourceBeat) {
            offer(9,8.6,"“"+link.word.uppercased()+"” on beat",at:link.outTime,into:link.inTime)
        }
        if harmonic {
            if let cue=PairRoutine.find(a.track,b.track),
               let p=cue.plan(side,next,near:handoff,limit:limit) {
                let bonus=history.last?.routine==nil ? 7.45:6.0
                offer(cue.style,bonus,cue.detail,at:p.exit,into:p.hit,bars:p.bars,routine:cue)
            }
            for option in PairPlan.parts(side,next,voiceA:left,voiceB:right,preferredExit:handoff,limit:limit,hints:marks) {
                let p=option.plan
                offer(option.kind,option.quality+0.30,option.reason,at:p.exit,into:p.hit,bars:p.bars)
            }
        }
        if harmonic,let pair=PairPlan.choose(side,next,voiceA:left,voiceB:right,preferredExit:handoff,
                                             limit:limit,allowLong:true,hints:marks) {
            let up=b.map.bass(at:pair.incomingSwitch)
            let clash=pair.clash
            let clean=clash==0
            let position=pair.exit,cue=pair.hit,bars=pair.bars
            offer(3,clean ? 5.5:3.4,"Kick handoff",at:position,into:cue,bars:bars)
            offer(17,clean ? 4.44:5.08,"High hats",at:position,into:cue,bars:bars)
            if bars>=8 && clean {
                let emphasis=arc == .steady ? 0.86:0
                offer(23,(bars==16 ? 5.92:5.28)+emphasis,"Long phrases",at:position,into:cue,bars:bars)
            }
            if !history.suffix(4).contains(where:{$0.style==20}),
               let drops=PairPlan.choose(side,next,voiceA:left,voiceB:right,preferredExit:handoff,
                                         limit:limit,allowLong:false,hints:marks,preferredStyle:20) {
                offer(20,5.75,"Stacked drops",at:drops.exit,into:drops.hit,bars:drops.bars)
            }
            if clean && liveVoice<0.25 && up>0.58 {
                offer(21,4.56,"Drum punches",at:position,into:cue,bars:bars)
            }
            if up>0.68 {offer(22,4.78+0.18*up,"Open into drop",at:position,into:cue,bars:bars)}
        }
        if close {
            let span=Double(BassPlan.bars*4)*sourceBeat
            let first=max(side.position+2.9*side.speed,window.lowerBound-span)
            let last=window.upperBound-span
            if let x=BassSource(side),let y=BassSource(next),first<=last,
               let plan=BassPlan.choose(x,y,start:first...last,preferred:handoff-span,
                                       entry:b.opening,limit:limit,hints:marks,automatic:true) {
                offer(16,4.83+plan.match.confidence,plan.match.description,at:plan.start+span,into:plan.hit,
                      bars:BassPlan.bars,bass:plan.match)
            }
            if harmonic,liveVoice<0.25,let reply=entry(16),
               next.stem?.voiced(reply-16*inBeat,reply) ?? 1 < 0.28 {
                offer(4,4.55,"Trade drum phrases",into:reply)
            }
        }
        if known,a.track.stem != nil {
            for kind in [28,29,30,31] {
                if longOverlap(kind) && !harmonic {continue}
                if kind==29 && !harmonic {continue}
                let throwWord=kind==30 && !history.suffix(5).contains(where:{$0.wordEcho != nil})
                guard let vocal=VocalPlan.choose(kind,side,next,exits:window,preferred:handoff,limit:limit,hints:marks,
                                               wordsA:left,wordsB:right,offerEcho:throwWord) else{continue}
                let boost=clamp(vocal.score/4)*0.6
                switch kind {
                case 28:offer(28,4.96+boost,"Lead over new drums",at:vocal.exit,into:vocal.hit)
                case 29:offer(29,4.46+boost,"Tease the hook",at:vocal.exit,into:vocal.hit)
                case 30:
                    if let echo=vocal.echo {
                        offer(30,5.03+boost,"Last word • \(echo.taps.count) replies",at:vocal.exit,into:vocal.hit,echo:echo)
                    }else{offer(30,3.89+boost,"Vocal delay",at:vocal.exit,into:vocal.hit)}
                default:offer(31,4.88+boost,"Next vocal first",at:vocal.exit,into:vocal.hit)
                }
            }
        }
        let changing=abs(1-ratio)>0.06
        let breakOnly=liveVoice<0.28 && tailEnergy>0.42
        if known && abs(ratio-0.75)<0.022 && breakOnly {offer(19,5.12,"Three against four",bars:2)}
        if known && changing,DrumBridge.available(side,next),let x=side.bassMap,let y=next.bassMap {
            let start=handoff-Double(TempoArc.bars*4)*sourceBeat
            let fade=start+3.5*sourceBeat
            let cuts=left.contains{$0.start<fade-0.05 && $0.end>fade+0.04}
            let quality=DrumBridge.score(x,y,start:start,hit:hit,a:sourceBeat,b:inBeat)
            if !cuts && quality>=0.53 && (side.stem?.voiced(fade-0.15,fade+0.08) ?? 0)<0.5 {
                if let meter=MetricPivot(ratio),x.kitPresence(start+meter.start*sourceBeat,sourceBeat,meter.old)>0.55 {
                    offer(19,5.37+quality-14*meter.departure,meter.name+" • trade kicks on the shared beat",bars:TempoArc.bars)
                }
                offer(25,4.72+quality,"Trade drum kits into a new tempo",bars:TempoArc.bars)
            }
        }
        if known && changing && breakOnly && (0.70...1.36).contains(ratio) {offer(25,4.59,"Bend the drum loop",bars:2)}
        if known && breakOnly {
            offer(27,3.91,"Triplet drum fill")
            offer(5,3.75,"Tighten the roll")
            if strong {offer(6,3.52,"Tease the drop");offer(8,3.21,"Reverse the intro")}
        }
        if known && strong && liveVoice<0.46 {offer(24,3.17,"Pull back the platter")}
        if known && tailEnergy>0.31 {offer(26,3.64,"Hold one beat")}
        offer(18,known ? 3.88:5.0,known ? "Echo to downbeat":"Free timing")
        if known {offer(7,3.14,"Brake and release")}
        guard !candidates.isEmpty else{throw BuildFailure("No safe overlap after "+a.track.title)}
        return candidates.sorted{$0.score>$1.score}
    }
}
