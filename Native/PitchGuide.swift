import AVFoundation

/// An incoming note is measured in source time. Its pitch is the one heard
/// after the planned key lock or vinyl-speed change has taken effect.
struct PitchLanding:Equatable {
    let at,beat,shift,outputBeat:Double
    let key:String
    #if !PITCH_CHECK
    var part=LeadPhrase.Part.selected
    #endif

    init(at:Double,beat:Double,key:String,speed:Double,locked:Bool,shift:Int) {
        self.at=max(0,at)
        self.beat=beat
        outputBeat=speed.isFinite && speed>0 ? beat/speed:beat
        let tuning=locked ? Double(shift):speed>0 && speed.isFinite ? 12*log2(speed):0
        self.shift=tuning
        let octave=Int(tuning.rounded())%12
        let base=NoteKey(key.replacingOccurrences(of:"~",with:""))?.name(octave)
        self.key=base.map{$0+(abs(tuning-tuning.rounded())>0.2 ? "~":"")} ?? "—"
    }

    /// An on-deck blend stores its ending as hit. Its musical event is
    /// half a blend earlier. Printed edits and loop releases land at hit.
    static func pivot(hit:Double,beat:Double,bars:Int,blend:Bool)->Double {
        max(0,hit-(blend ? Double(bars*2)*beat:0))
    }

    func sameSound(as other:Self)->Bool {
        abs(at-other.at)<0.001 && abs(beat-other.beat)<0.00001 &&
            abs(shift-other.shift)<0.001 && abs(outputBeat-other.outputBeat)<0.00001 && key==other.key
    }
}

/// Capture and demo always share a four-beat phrase. A four-pad guide is
/// played in quarters, an eight-pad guide in eighths.
enum PitchGuide {
    static func step(_ count:Int)->Double {count==8 ? 0.5:1}
    static func upcoming(_ pads:[Int],phase:Double,repeatLoop:Bool)->Int? {
        guard (pads.count==4 || pads.count==8),phase.isFinite else{return nil}
        var ahead=phase+1
        if repeatLoop {ahead-=4*floor(ahead/4)}
        guard ahead>=0,ahead<4 else{return nil}
        return pads[Int(ahead/step(pads.count))]
    }
}

#if !PITCH_CHECK
/// A value snapshot. No Deck, mutable hot-cue store, audio graph or AppKit
/// object is consulted on the worker queue. An accepted edit always wins
/// over a prediction, including a later fallback to another move.
struct PitchPlan {
    let a,b:SongSide
    let rawKey:String,style:Int
    let exact:PitchLanding?
    let match:DeckMatch
    let manual,chosen,keepStems:Bool
    let hints:EntryHints
    let left,right:[Word]
    let routine:PairRoutine?
    let word:Double?
    let revision:Int

    static func destination(_ b:SongSide,key:String,at time:Double)->PitchLanding {
        var hit=PitchLanding(at:time,beat:b.beat,key:key,speed:b.speed,locked:b.locked,shift:b.shift)
        hit.part=b.pitchPart
        return hit
    }

    static func destination(_ edit:Edit,key:String)->PitchLanding {
        let t=PitchLanding.pivot(hit:edit.hit,beat:edit.b.beat,bars:edit.bars,blend:liveExchange(edit.kind))
        return destination(edit.b,key:key,at:t)
    }

    /// Use the same phrase and stem planners as the transport. Their
    /// potentially expensive searches must not run on the main or audio queue.
    func resolve(pitch:Double?=nil,duration:Double=0)->PitchLanding {
        if let exact {return exact}
        func landing(_ at:Double)->PitchLanding {Self.destination(b,key:rawKey,at:at)}
        func entry(_ lead:Int)->Double? {
            guard !manual else{return nil}
            return hints.select(b,right,lead:lead,limit:min(b.length*0.6,b.length-35))
        }
        if style==9,let word {return landing(word)}
        if !renderedMove(style) {
            if match.synced && (style==0 || (10...15).contains(style)) {
                let lead=style==10 || style==14 ? 8:4
                // armLivePhase starts B a few beats before its selected phrase.
                let start=entry(lead).map{$0-Double(lead)*b.beat} ?? b.position
                let edge=b.grid+max(0,((start-b.grid)/b.beat).rounded())*b.beat
                return landing(edge+(manual ? 0:Double(lead)*b.beat))
            }
            return landing(entry(0) ?? b.position)
        }
        if manual && style != 16 {return landing(b.position)}
        if style==PitchArrange.style {
            let preferred=entry(0) ?? b.map?.entry(near:b.position,leadBeats:0) ?? b.position
            let point=landing(preferred)
            let cues=PitchCues(captured:pitch,duration:duration,part:point.part,shift:point.shift,beat:point.outputBeat)
            let line=PitchArrange.choose(b,cues:cues,preferred:preferred,hints:hints,words:right,
                                         limit:min(b.length*0.60,b.length-35))
            return landing(line?.hit ?? preferred)
        }
        if let routine,let e=routine.make(a,b,limit:b.length) {
            return Self.destination(e,key:rawKey)
        }
        if style==16,match.synced,let x=BassSource(a),let y=BassSource(b) {
            let start=a.position+1.10*a.speed,span=Double(BassPlan.bars*4)*a.beat
            let last=min(a.length-span-0.15,start+64*a.speed)
            if start<=last {
                for distance in (chosen ? [28.0,64.0]:[18.0]) {
                    let end=min(last,start+distance*a.speed)
                    if let p=BassPlan.choose(x,y,start:start...end,preferred:start,entry:b.position,
                                               limit:b.length,hints:hints,manual:manual ? b.position:nil,
                                               automatic:!chosen) {
                        return landing(p.hit)
                    }
                    if end>=last {break}
                }
            }
            if !chosen,let e=Edit(a,b,kind:18) {return landing(e.hit)}
        }
        if stemMove(style) {
            let first=a.position+Double(editBars(style)*4)*a.beat+0.78*a.speed
            let last=min(first+15*a.speed,a.length-0.05)
            if first<=last,let p=VocalPlan.choose(style,a,b,exits:first...last,preferred:first,
                                                  limit:b.length,hints:hints) {return landing(p.hit)}
        }
        if liveExchange(style),match.synced {
            if let p=PairPlan.choose(a,b,voiceA:left,voiceB:right,preferredExit:nil,limit:b.length,
                                    allowLong:match.compatible || style==23,hints:hints,preferredStyle:style) {
                return landing(p.incomingSwitch)
            }
            if !chosen && !keepStems {
                var fallback=b
                fallback.preferredEntry=entry(0)
                if let e=Edit(a,fallback,kind:18) {return landing(e.hit)}
            }
        }
        var target=b
        let lead=liveExchange(style) ? leadBeats(style)/2:leadBeats(style)
        target.preferredEntry=entry(lead)
        if let e=Edit(a,target,kind:style) {return Self.destination(e,key:rawKey)}
        return landing(target.preferredEntry ?? b.position)
    }
}

extension Booth {
    func pitchPlan(_ side:Int)->PitchPlan {
        let source=decks[side],target=decks[1-side]
        let a=SongSide(source),match=DeckMatch(source,target)
        var b=SongSide(target)
        let key=target.track.tags?.key ?? ""
        let manual=target.manualCue || abs(b.position-target.cue)>0.02
        let taking=assist && programSide==side
        let queue=later?.from==side ? later:nil
        var kind=queue?.kind ?? style
        if queue==nil && !chosen {
            if customStems && AssistRoute.move(kind).needsAll {kind=match.synced ? 0:1}
            if !match.synced && !target.running && ((10...15).contains(kind) || kind==0 || longOverlap(kind)) {
                kind=customStems ? 1:18
            }
        }
        var exact:PitchLanding?
        func same(_ e:Edit)->Bool {e.a.pcm===a.pcm && e.b.pcm===b.pcm}
        if let edit=exchange?.edit ?? target.edit,same(edit) {
            exact=PitchPlan.destination(edit,key:key)
        } else if let edit=queue?.edit,same(edit) {
            exact=PitchPlan.destination(edit,key:key)
        } else if performingSet,setDeckReady,setIndex>=0,setIndex%2==side,
                  setRows.indices.contains(setIndex+1),setRows[setIndex+1].track.key==target.track.key {
            let row=setRows[setIndex],next=setRows[setIndex+1]
            let mark=PitchLanding.pivot(hit:next.cue,beat:b.beat,bars:row.blendBars ?? editBars(row.style),
                                        blend:liveExchange(row.style))
            exact=PitchLanding(at:mark,beat:b.beat,key:key,speed:next.tempo,locked:next.locked,shift:next.shift)
        } else if let layer=mashup,layer.from==side {
            exact=PitchPlan.destination(b,key:key,at:layer.plan.entry)
        } else if target.running || !taking || source.loopStart != nil || target.loopStart != nil {
            // A moving playhead is not an instruction to regenerate the bank
            // 40 times a second. Keep its cue stable until a new launch or loop.
            let point=target.loopStart ?? (target.running ? target.start:b.position)
            let lead=kind==10 || kind==14 ? 8:4
            let aligned=phaseLock?.to==1-side && !target.manualCue &&
                phaseLock?.original.map{abs($0.position-target.cue)<=0.02}==true
            let offset=aligned ? Double(lead)*b.beat:0
            exact=PitchPlan.destination(b,key:key,at:point+offset)
        } else {
            if match.synced,kind != 25,(renderedMove(kind) || kind==0 || (10...15).contains(kind)) {
                b.speed=match.rate;b.shift=match.shift;b.locked=true
            }
            if let e=lastHeard,e.kind==kind,same(e),abs(e.b.position-b.position)<0.001,
               e.a.speed==a.speed,e.a.shift==a.shift,e.a.locked==a.locked,
               e.b.speed==b.speed,e.b.shift==b.shift,e.b.locked==b.locked,
               e.start>a.position+0.5,e.start-a.position<9 {
                exact=PitchPlan.destination(e,key:key)
            }
        }
        let hints=exact==nil ? CueLibrary.shared.hints(target.track):EntryHints()
        let routine=kind==pairRoutine?.style && !manual && match.synced && match.compatible &&
            source.stems.ready && target.stems.ready && !source.stems.changed && !target.stems.changed ? pairRoutine:nil
        let word=kind==9 ? chosenPair?.inTime:nil
        let left=transcripts[source.track.index] ?? [],right=transcripts[target.track.index] ?? []
        var hash=Hasher()
        hash.combine(ObjectIdentifier(a.pcm));hash.combine(ObjectIdentifier(b.pcm))
        hash.combine(key);hash.combine(b.beat);hash.combine(b.grid);hash.combine(exact?.part ?? b.pitchPart)
        if let exact {
            hash.combine(exact.at);hash.combine(exact.shift);hash.combine(exact.outputBeat)
        } else {
            hash.combine(kind);hash.combine(chosen);hash.combine(manual);hash.combine(b.position)
            hash.combine(b.cents);hash.combine(a.cents);hash.combine(a.speed);hash.combine(b.speed)
            hash.combine(a.beat);hash.combine(a.grid);hash.combine(routine?.id);hash.combine(word)
            hash.combine(hints.pads);hash.combine(hints.drop);hash.combine(hints.saved)
            hash.combine(left.count);hash.combine(right.count);hash.combine(customStems)
            if (!manual && (liveExchange(kind) || stemMove(kind))) || kind==16 {
                hash.combine(floor((a.position-a.grid)/(8*a.beat)))
            }
        }
        return PitchPlan(a:a,b:b,rawKey:key,style:kind,exact:exact,match:match,manual:manual,chosen:chosen,
            keepStems:customStems,hints:hints,left:left,right:right,routine:routine,word:word,revision:hash.finalize())
    }
}
#endif
