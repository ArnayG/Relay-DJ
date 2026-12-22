import AVFoundation

/// A value snapshot of an exact pair. A browser audition can use the same
/// planner as the decks without binding a third player to the live engine.
struct EditRequest {
    let source:SongSide,incoming:SongSide,style:Int,match:DeckMatch
    let entries:EntryHints,wordsA:[Word],wordsB:[Word]
    var chosen=true,manual=false,customStems=false
    var connection:Connection?
    var message="",expired=false

    func entry(_ lead:Int)->Double? {
        guard !manual else{return nil}
        return entries.select(incoming,wordsB,lead:lead,limit:min(incoming.length*0.60,incoming.length-35))
    }

    mutating func plan()->Edit? {
        guard let raw=makeOriginal() else{return nil}
        // Keep the measured riff exactly where the pads found it. Only
        // the start on A may move to let the singer finish.
        var edit=raw.phrased(VocalPhrases(source,wordsA),VocalPhrases(incoming,wordsB),
                           manual:manual || raw.kind==PitchArrange.style,saved:entries.saved)
        if edit.kind==PitchArrange.style {
            if let plan=PitchArrange.confirmed(edit,automatic:!manual) {
                edit.pitchPlan=plan
            } else {
                guard !chosen else{message=PitchArrange.unavailable;return nil}
                message="No clean one-cue fit • echo to downbeat"
                return Edit(source,incoming,kind:18,manualCue:manual)?.phrased(
                    VocalPhrases(source,wordsA),VocalPhrases(incoming,wordsB),manual:manual,saved:entries.saved)
            }
        }
        return edit
    }
    private mutating func makeOriginal()->Edit? {
        var target=incoming
        if style==PitchArrange.style {
            guard source.known,target.known,match.synced else {
                message="Pitch Play needs two beat grids and similar BPM";return nil
            }
            guard let seed=Edit(source,target,kind:style,manualCue:manual) else {
                message="No room for the pads • try Echo";return nil
            }
            let preferred=manual ? target.position:entry(0) ?? seed.hit
            // Pressing a technique explicitly still leaves the choice of
            // riff to the planner. Only a DJ-pinned B cue overrides that
            // choice. Sample the actual A phrase after the vocal adjustment.
            let guide=VocalPhrases(source,wordsA)
            let start=guide.place(start:seed.start,span:seed.beats*source.beat,
                offset:seed.voiceRelease-seed.start,now:source.position,speed:source.speed)
            guard manual || !guide.seam(start+4*source.beat).midLine else{
                if chosen {message="No clean vocal break for the pads";return nil}
                message="Finish the vocal • echo to downbeat"
                return Edit(source,target,kind:18,manualCue:manual)
            }
            let cues=PitchArrange.source(source,start:start,part:target.pitchPart,
                                         from:source.cents,to:target.cents)
            guard chosen || match.compatible,
                  let riff=PitchArrange.choose(target,cues:cues,preferred:preferred,hints:entries,words:wordsB,
                      limit:manual ? target.length:min(target.length*0.60,target.length-35),
                      fixed:manual,bars:seed.bars,automatic:!manual) else {
                if chosen {
                    if source.stem?.lead==nil || target.stem?.lead==nil {
                        message="Pitch Play needs prepared instrument notes on both decks"
                    } else {message=PitchArrange.unavailable}
                    return nil
                }
                message="No clean one-cue fit • echo to downbeat"
                return Edit(source,target,kind:18,manualCue:manual)
            }
            target.preferredEntry=riff.hit
        }
        if style==16 {
            guard match.synced else{message="Loop Swap needs close tempos • try Tempo Ramp";return nil}
            guard let first=BassSource(source),let second=BassSource(target) else{
                message="Performance menu • Prepare Library for bassline matching";return nil
            }
            let span=Double(BassPlan.bars*4)*source.beat
            let start=source.position+1.10*source.speed,last=min(source.length-span-0.15,start+64*source.speed)
            guard start<=last else{message="No room for another bass loop • try Echo";return nil}
            var plan:BassPlan?
            // Look nearby first. If an explicit request falls in a breakdown
            // wait for a real bass return instead of sampling the breakdown.
            for distance in (chosen ? [28.0,64.0]:[18.0]) {
                let end=min(last,start+distance*source.speed)
                plan=BassPlan.choose(first,second,start:start...end,preferred:start,entry:target.position,
                    limit:target.length,hints:entries,manual:manual ? target.position:nil,automatic:!chosen)
                if plan != nil || end>=last {break}
            }
            guard let p=plan,var edit=Edit(prepared:source,next:target,style:16,
                    exit:p.start+span,hit:p.hit,bars:BassPlan.bars) else{
                if !chosen {
                    message="No similar bass groove nearby • echo to downbeat"
                    return Edit(source,target,kind:18)
                }
                message=manual ? "No matching bass at this cue • cue another groove":"No matching bass pattern ahead • try Filter Rise"
                return nil
            }
            edit.bassMatch=p.match
            return edit
        }
        if stemMove(style) {
            let length=Double(editBars(style)*4)*source.beat
            let first=source.position+length+0.78*source.speed,last=min(first+15*source.speed,source.length-0.05)
            guard source.stem != nil,style==30 || target.stem != nil else{
                message="Performance menu • Prepare Library first";return nil
            }
            if longOverlap(style) && !match.synced {message="Needs similar tempos • try Vocal Echo";return nil}
            guard first<=last,let plan=VocalPlan.choose(style,source,target,exits:first...last,preferred:first,
                limit:target.length,hints:entries,manual:manual ? target.position:nil,wordsA:wordsA,wordsB:wordsB) else{
                message="No matching vocal near the cue • try a later phrase";return nil
            }
            return Edit(prepared:source,next:target,style:style,exit:plan.exit,hit:plan.hit)
        }
        if liveExchange(style),match.synced,!manual {
            if let plan=PairPlan.choose(source,target,voiceA:wordsA,voiceB:wordsB,
                                        preferredExit:nil,limit:target.length,allowLong:match.compatible || style==23,hints:entries,preferredStyle:style),
               let e=Edit(prepared:source,next:target,style:style,exit:plan.exit,hit:plan.hit,bars:plan.bars) {return e}
            if splitMove(style) && chosen {
                message=style==33 ? "No clear vocal pickup • set the incoming cue to choose one":"No clean stem phrase nearby • set a cue or try Mix Later"
                return nil
            }
            if style==20 && chosen {message="No two drops line up ahead • try Bass Swap";return nil}
            // An explicit bass swap may have no clean lead-in. Keep the
            // user's choice when possible and never invent a second melody.
            if !chosen && !customStems {
                target.preferredEntry=entry(0)
                message="No clean overlap • echo into the new downbeat"
                return Edit(source,target,kind:18)
            }
        }
        if !manual && style != 9 && style != PitchArrange.style {
            target.preferredEntry=entry(liveExchange(style) ? leadBeats(style)/2:leadBeats(style))
        }
        var wordTimes:(Double,Double)?
        if style==9 {
            guard let link=connection else {message="No shared word ahead. Try another song.";return nil}
            wordTimes=(link.outTime,link.inTime)
            if link.outTime<source.position+4*source.beat+0.65 {expired=true;message="Word passed. Select a later one.";return nil}
        }
        guard let e=Edit(source,target,kind:style,manualCue:manual,wordTimes:wordTimes) else {
            message=longOverlap(style) || style<=4 ? "Needs similar BPM and room before the cue. Try Roll.":"Need more audio. Move the cue or use Cut."
            return nil
        }
        return e
    }
}
