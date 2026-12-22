import AppKit

/// A live run owns just the next load and the phrase it armed. The regular
/// two-deck scheduler still owns all sound, mixer motion and start times.
final class AutoRun {
    struct Pending {let side:Int, key:String, opener:Bool}
    var loading:Pending?
    var seen=Set<String>(),failed=Set<String>(),artists=[String]()
    var source="",queued:String?,armed=false,attemptedNow=false
    var usingPick=false
    var nextCheck=0.0,waitSince=0.0,entryPosition=0.0
    var detail="Finding an opening song"

    func began(_ t:Track,at clock:Double,position:Double) {
        guard source != t.key else{return}
        source=t.key;entryPosition=position
        seen.insert(t.song.record)
        artists=Array((artists+[t.song.artist]).suffix(3))
        queued=nil;armed=false;attemptedNow=false;usingPick=false
        waitSince=clock
    }

    // Keep the same shortlist the DJ can see. Prefer a distinct pair routine,
    // avoid repeating the artist and move, and be selective about discoveries.
    func best(_ picks:[Pick],starred:Set<String>,recent:[Int],window:AutoWindow?=nil,
              alternatives:[Int:[Pick]]=[:],now:Double=0,beat:Double=0.5)->Pick? {
        var winner:Pick?,high = -Double.infinity
        for (i,row) in picks.enumerated() {
            let track=row.track
            guard !seen.contains(track.song.record),!failed.contains(track.key) else{continue}
            let others=window==nil ? []:alternatives[track.index] ?? []
            // Stay within the twelve songs shown to the DJ. An alternate
            // technique can win if it has a strong, on-time handoff. It
            // never displaces an authored arrangement for this pairing.
            for pick in [row]+others.filter({$0.style != row.style}) where pick.score.isFinite && pick.track.key==track.key {
                guard pick.available(at:now,beat:beat) else{continue}
                let primary=pick.style==row.style
                let timing=window?.score(pick.cue,now:now)
                if !primary && (row.arrangementTitle != nil || timing==nil || pick.score<row.score-1.75) {continue}
                // Page positions are deliberately stable as the song plays.
                // Let measured fit win over a row held near the top.
                var merit=clamp(pick.score,-4,22)-0.085*Double(i)
                if let timing {merit+=timing-(primary ? 0:0.36)}
                else if window != nil && (pick.style==PitchArrange.style || pick.cue?.wordEcho != nil) {merit-=1.8}
                if pick.arrangementTitle != nil {merit+=6}
                if !track.song.artist.isEmpty && artists.contains(track.song.artist) {merit-=5}
                if recent.last==pick.style {merit-=3}
                merit-=0.56*Double(recent.suffix(5).filter{$0==pick.style}.count)
                if pick.style==2 {merit-=5}
                if track.discovery && !starred.contains(track.key) && seen.count%6 != 0 {merit-=4}
                if merit>high {winner=pick;high=merit}
            }
        }
        return winner
    }
}

extension Booth {
    func stopFullAuto(_ reason:String="Full Auto off") {
        guard let run=fullAuto else{return}
        fullAuto=nil
        // A queued request is reversible. An already sounding exchange
        // finishes normally. Explicit Take Over remains available throughout.
        if run.armed && hasLater {
            driveMixerReturn(at:.infinity)
            clearLater()
        }
        // Switching modes during the tail of an automatic choice must
        // never record the move as a personal preference.
        if run.armed && isBusy {chosen=false}
        message=reason
        needsDisplay=true
    }

    func toggleFullAuto() {
        if fullAuto != nil {stopFullAuto(isBusy ? "Full Auto off • finishing this mix":"Full Auto off");return}
        guard !preparingSet,!performingSet,mashup==nil else{message="Finish the set or mashup first";return}
        guard loading.isEmpty,!transportHeld else{message="Release the deck before Full Auto";return}
        guard !decks.allSatisfy({$0.running}) || isBusy else{message="Leave one deck free for Full Auto";return}
        guard decks.allSatisfy({$0.loopStart==nil}) || isBusy else{message="Exit manual loops before Full Auto";return}
        if !assist {setAssist()}
        if showSet {closeSetPanel()}
        guard ready() else{return}
        stopListen()
        let run=AutoRun(),i=programSide
        fullAuto=run
        if decks[i].running || isBusy || hasLater {
            run.began(decks[i].track,at:clock,position:decks[i].position)
            if hasLater || isBusy {run.queued=decks[1-i].track.key}
        }else{
            let fresh=autoCrate(run)
            guard let first=fresh.first else{stopFullAuto("Full Auto • no fresh tracks in this crate");return}
            if fresh.contains(where:{$0.key==decks[i].track.key}) {
                startAutoOpener(i,run)
            }else{
                let song=fresh.first(where:{starred.contains($0.key)}) ?? fresh.first(where:{!$0.discovery}) ?? first
                run.loading = .init(side:i,key:song.key,opener:true)
                load(song,i,fromAuto:run)
            }
        }
        driveFullAuto()
        needsDisplay=true
    }

    private func autoCrate(_ run:AutoRun)->[Track] {
        var skipped=Set(library.lazy.filter{self.played.contains($0.key) || self.hiddenTracks.contains($0.key)}.map{$0.song.record})
        skipped.formUnion(run.seen)
        return suggestionCrate.filter{$0.file != nil && !skipped.contains($0.song.record) && !run.failed.contains($0.key)}
    }

    private func startAutoOpener(_ i:Int,_ run:AutoRun) {
        let d=decks[i]
        guard allowAssist(to:i,route:.move(0)) else{stopFullAuto(message);return}
        if d.duration-d.position<12 {d.seek(d.duration-d.cue>12 ? d.cue:0,play:false)}
        active=i;cross=Double(i);levels()
        if !d.running {d.toggle()}
        run.began(d.track,at:clock,position:d.position)
        run.detail="Choosing the next track"
        message="Full Auto • "+d.track.title
        rank()
    }

    // Called from the normal board tick. Only snapshot values are read
    // here while playback or decoding is in flight.
    func driveFullAuto(){
        guard let run=fullAuto,clock>=run.nextCheck else{return}
        run.nextCheck=clock+0.15
        guard assist,!performingSet,mashup==nil else{stopFullAuto();return}
        guard !isBusy,!hasLater,loading.isEmpty,!transportHeld else{return}
        if let load=run.loading {
            run.loading=nil
            guard decks[load.side].track.key==load.key else{
                run.failed.insert(load.key)
                if load.opener {
                    guard let t=autoCrate(run).first else{stopFullAuto("No readable tracks in this crate");return}
                    run.loading = .init(side:load.side,key:t.key,opener:true)
                    self.load(t,load.side,fromAuto:run)
                }
                return
            }
            if load.opener {startAutoOpener(load.side,run);return}
            run.queued=load.key
        }
        let i=programSide,d=decks[i],into=decks[1-i]
        guard d.running,!into.running,d.loopStart==nil,into.loopStart==nil else{
            stopFullAuto("Full Auto paused • check decks");return
        }
        if run.source != d.track.key {
            run.began(d.track,at:clock,position:d.position)
            run.detail="Choosing the next track"
            rank()
        }
        let room=(d.duration-d.position)/Double(d.speed.rate)
        if let target=run.queued {
            guard into.track.key==target,!hiddenTracks.contains(target) else{
                run.queued=nil;run.armed=false;run.usingPick=false;return
            }
            if let issue=assistIssue(to:1-i,route:.move(0)){stopFullAuto(issue);return}
            if !run.armed && room>8 {
                // Respect a validated receiver mask. A desk blend can
                // preserve a custom stem mix that a printed edit cannot.
                if !canQueue {choose(DeckMatch(d,into).synced ? 0:1)}
                guard canQueue else{stopFullAuto("Full Auto • check receiving deck");return}
                run.armed=true
                if let cue=upcoming,let window=autoTiming(run,d),
                   window.score(cue,now:d.position) != nil {
                    run.usingPick=true
                    run.detail="Preparing "+into.track.title+" at "+timeString(cue.starts)
                    queueSuggestion(cue)
                    if hasLater || isBusy {return}
                    run.usingPick=false
                }
                run.detail="Finding a phrase for "+into.track.title
                toggleLater(automatic:true)
                return
            }
            // The deck or manual grid may have changed during loading.
            // Give the normal phrase planner a chance before mixing early.
            if run.usingPick && room>8 {
                run.usingPick=false
                run.detail="Checking another phrase for "+into.track.title
                toggleLater(automatic:true)
                return
            }
            // The phrase planner could not fit a complete edit. Only let
            // one character-appropriate live move through, never retry a
            // failing render on every tick.
            guard !run.attemptedNow else{stopFullAuto("Full Auto • take over this mix");return}
            run.attemptedNow=true
            choose(DeckMatch(d,into).synced && room>10 ? 0:1)
            launch()
            return
        }

        if !hasLivePickSource && !scoringPicks {rank()}
        if scoringPicks && clock-run.waitSince<3 && room>10 {return}
        let eligible=autoCrate(run)
        let keys=Set(eligible.map(\.key))
        var choice:Pick?
        if hasLivePickSource {
            choice=autoChoice(run,side:i,keys:keys,window:autoTiming(run,d))
        }
        // This also covers a two-song crate: Suggested Next intentionally
        // hides the track already parked on the idle deck.
        let parked=eligible.first{$0.key==into.track.key}
        guard let next=choice?.track ?? parked ?? eligible.first(where:{!$0.discovery}) ?? eligible.first else{
            stopFullAuto("Full Auto • out of fresh tracks, choose another crate");return
        }
        run.detail="Loading "+next.title
        if parked?.key==next.key {
            run.queued=next.key
            recommend()
        }else{
            run.loading = .init(side:1-i,key:next.key,opener:false)
            load(next,1-i,pick:choice,fromAuto:run)
        }
    }
    func autoTiming(_ run:AutoRun,_ d:Deck)->AutoWindow? {
        guard autoPace.seconds != nil else{return nil}
        let phase=Double(run.seen.count%12)/12
        let ideal=SetPace(0).ideal(d.track,length:d.duration,phase:phase)
        return AutoWindow(autoPace,entry:run.entryPosition,side:SongSide(d),ideal:ideal,
                          drop:CueLibrary.shared.hints(d.track).drop)
    }
}

// Pace controls the musical handoff. The length of a loop, blend or edit
// is independent, so the board can start preparing before this window.
struct AutoWindow {
    let low,high,target:Double
    let protected:Range<Double>?
    init?(_ pace:AutoPace,entry:Double,side:ScoredSide,ideal:Double,drop:Double?=nil) {
        guard let span=pace.seconds else{return nil}
        protected=drop.map{($0-8*side.beat)..<($0+16*side.beat)}
        let width=span.upperBound-span.lowerBound
        let seconds=span.lowerBound+width*clamp((ideal-60)/60,0.15,0.86)
        // If the DJ asks for a quicker pace halfway through a track, aim
        // for the next usable phrase instead of resetting a whole song timer.
        let now=side.position,rate=side.speed
        low=max(now+7*rate,entry+span.lowerBound*rate)
        high=max(low+6*rate,entry+span.upperBound*rate)
        target=clamp(entry+seconds*rate,low+2*rate,high-2*rate)
    }
    func score(_ cue:PickCue?,now:Double)->Double? {
        guard let cue,let end=cue.arrives,cue.tempo>0,
              cue.deadline-now>1.2*cue.tempo,cue.starts>=now+2.5*cue.tempo,
              end>=low,end<=high,cue.starts<=end else{return nil}
        // Don't substitute a shortcut through the drop for the usual
        // phrase search. Let that planner look beyond the drop instead.
        if let protected,end>=protected.lowerBound && cue.starts<protected.upperBound {return nil}
        let distance=abs(end-target)/max(1,high-low)
        return 1.85+1.30*clamp(1-2*distance)
    }
}

extension Booth {
    func autoPaceMenu() {
        let menu=NSMenu(title:"Full Auto pace")
        for pace in AutoPace.allCases {
            let item=menu.addItem(withTitle:pace.label+"     "+pace.description,
                action:#selector(selectAutoPace(_:)),keyEquivalent:"")
            item.target=self;item.tag=pace.rawValue;item.state=autoPace==pace ? .on:.off
        }
        menu.popUp(positioning:nil,at:NSPoint(x:BoothToolbar.continuous.minX+BoothToolbar.paceSplit,y:40),in:self)
    }
    @objc private func selectAutoPace(_ item:NSMenuItem){
        if let pace=AutoPace(rawValue:item.tag) {changeAutoPace(pace)}
    }
    func changeAutoPace(_ pace:AutoPace) {
        guard autoPace != pace else{return}
        autoPace=pace
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(pace.rawValue,forKey:"booth.autoPace")
        }
        needsDisplay=true
        message="Full Auto • "+pace.label+" • "+pace.description
        guard let run=fullAuto else{return}
        // Never touch a DJ's own Mix Later or a transition in flight.
        guard run.armed,!isBusy,hasLater else{
            if isBusy || hasLater {message=pace.label+" from the next song"}
            return
        }
        if let old=later,(old.start-decks[old.from].position)/old.source.speed<QueuedMix.scheduleLead+4 {
            message=pace.label+" from the next song";return
        }
        run.usingPick=false
        toggleLater(automatic:true,replacing:true)
    }
}
