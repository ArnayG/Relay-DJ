import AppKit
import AVFoundation

extension SetRow {
    // Reopen only the two affected songs. Their cue, playback key, and tempo
    // stay fixed, so everything after the edited transition is unchanged.
    private func sideForRevision() throws -> SongSide {
        guard let file=track.file,let cache=track.analysis,TrackAnalysis.stamp(file)==cache.stamp
        else {throw BuildFailure("Music changed • prepare again")}
        let input=try track.decode()
        guard abs(Double(input.frameLength)/rate-length)<0.01
        else {throw BuildFailure("Song length changed • prepare again")}
        var side=SongSide(input,track.bpm,grid,cue,cache.phrases)
        side.musicalKey=track.tags?.key
        side.speed=tempo;side.shift=shift;side.locked=locked;side.stem=track.stem;side.bassMap=track.bassMap
        return side
    }

    mutating func rebuildClip(_ next:SetRow) throws {
        let a=try sideForRevision(),b=try next.sideForRevision()
        guard var edit=Edit(prepared:a,next:b,style:style,exit:cue+sourceSpan,hit:next.cue,bars:blendBars),
              edit.start>=cue+2.7*tempo else {
            throw BuildFailure("Not enough room at this cue for "+moveNames[style])
        }
        if style==PitchArrange.style {
            guard let plan=PitchArrange.confirmed(edit,automatic:false,earliest:cue) else {
                throw BuildFailure(PitchArrange.unavailable)
            }
            edit.pitchPlan=plan
        }
        banks=nil;bassMatch=nil;edit.routine=routine;edit.singerTurn=singerTurn;edit.wordEcho=wordEcho
        if style==16 && BassPlan.supports(blendBars) {
            guard let plan=loopPlan(next,bars:edit.bars) else {throw BuildFailure("No matching bass groove")}
            bassMatch=plan.match;edit.bassMatch=plan.match
            guard let loops=LoopSignal(edit) else{throw BuildFailure("Loop audio missing")}
            banks=loops
            clip=try edit.renderExchange(banks:loops)
        }else{
            guard edit.onDeck==onDeck else{throw BuildFailure("Deck timing changed • prepare again")}
            clip=try edit.render()
        }
        inspection=inspect(next)
        guard inspection != nil else{throw BuildFailure("Quiet or invalid handoff • original kept")}
        legacyMix=false
    }
    private func loopPlan(_ next:SetRow,bars:Int=BassPlan.bars)->BassPlan? {
        guard let a=BassSource(track,cents:Double(shift)*100,grid:grid),
              let b=BassSource(next.track,cents:Double(next.shift)*100,grid:next.grid) else{return nil}
        let start=cue+sourceSpan-Double(bars*4)*a.beat
        guard start>=cue+2.8*tempo else{return nil}
        return BassPlan.choose(a,b,start:start...start,preferred:start,entry:next.cue,
                               limit:next.cue,hints:EntryHints(),fixedHit:next.cue)
    }
    func clipFits(_ next:SetRow)->Bool {
        guard let clip else{return false}
        let tail=4*(next.track.bpm>0 ? 60/next.track.bpm:0.5)/next.tempo
        let seconds=Double(clip.frameLength)/rate/(onDeck ? 1:next.tempo)
        return abs(seconds-overlap-tail)<0.002 && span-overlap>2.7
    }
}

extension SetRow {
    /// Manual substitutions are made at the same landing beat. Offer only
    /// moves for which that particular beat has enough usable material.
    func revisionBars(_ kind:Int,to next:SetRow)->Int {
        if kind==PitchArrange.style,track.bpm>0,sourceSpan<16*60/track.bpm+2.8*tempo {return 2}
        if kind==25 || kind==19,track.bpm>0,next.track.bpm>0,track.stem != nil,next.track.stem != nil,
           track.bassMap?.stereoReady==true,next.track.bassMap?.stereoReady==true,
           TempoArc(next.track.bpm*next.tempo/(track.bpm*tempo)) != nil {return TempoArc.bars}
        return editBars(kind)
    }
    func accepts(_ kind:Int,to next:SetRow)->Bool {
        guard moveNames.indices.contains(kind),renderedMove(kind),kind != 9,kind != style else{return false}
        let known=track.bpm>0 && next.track.bpm>0
        let beat=track.bpm>0 ? 60/track.bpm:0.5,other=next.track.bpm>0 ? 60/next.track.bpm:0.5
        let exit=cue+sourceSpan,hit=next.cue
        let size=Double(revisionBars(kind,to:next)*4),start=exit-size*beat
        guard start>=cue+2.8*tempo,hit>=Double(leadBeats(kind))*other,hit+4*other<next.length-0.01 else{return false}
        if kind==18 || kind==7 {return true}
        guard known,let a=track.analysis?.phrases,let b=next.track.analysis?.phrases else{return false}
        let ratio=beat*next.tempo/(other*tempo)
        let synced=abs(1-ratio)<0.0005
        let compatible:Bool
        if let x=track.tags?.pitch,let y=next.track.tags?.pitch {
            compatible=[0,5,7].contains((x+shift-y-next.shift+24)%12)
        }else{compatible=false}
        if longOverlap(kind) && !(synced && compatible) {return false}
        let out=track.stem,into=next.track.stem
        let hasLead=out?.voiced(start,exit) ?? 0
        let drums=into?.voiced(hit-size*other,hit) ?? 0
        let strong=b.density(at:hit)>0.45
        switch kind {
        case 36:
            let part=LeadPhrase.Part.selected
            guard synced,compatible,strong,let sheet=out?.lead,
                  (out?.voiced(start+3.84*beat,start+4.16*beat) ?? 1)<0.55,
                  let target=into?.lead else{return false}
            let aCents=locked ? Double(shift)*100:1200*log2(tempo)
            let bCents=next.locked ? Double(next.shift)*100:1200*log2(next.tempo)
            let cues=PitchCues(sheet,at:start,beat:beat,part:part,aCents:aCents,bCents:bCents,earliest:cue)
            return cues.match(target,at:hit,beat:other,bars:Int(size)/4,fixed:true,automatic:false) != nil
        case 16:
            return synced && loopPlan(next) != nil
        case 19:return MetricPivot(1/ratio) != nil
        case 25:return (0.62...1.58).contains(ratio) && abs(1-ratio)>0.012
        case 20:
            func rises(_ map:PhraseMap,_ t:Double,_ unit:Double)->Bool {
                let bass=map.bass(at:t)
                return bass>0.62 && (bass-map.bass(at:t-4*unit)>0.24 ||
                    map.density(at:t,beats:8)-map.density(at:t-8*unit,beats:8)>0.24)
            }
            return rises(a,exit-size*beat/2,beat) && rises(b,hit-size*other/2,other)
        case 4,21:return hasLead<0.35 && drums<0.35 && strong
        case 23:return min(hasLead,drums)<0.27 && strong
        case 3,17,22:
            let pivot=hit-size*other/2
            return b.bass(at:pivot)>0.34 && a.density(at:start)>0.26 &&
                (kind==17 || min(hasLead,drums)<0.56)
        case 32...35:
            guard out != nil,into != nil,track.bassMap?.stereoReady==true,
                  next.track.bassMap?.stereoReady==true,strong else{return false}
            let pivot=hit-size*other/2,base=exit-size*beat/2
            guard min(b.timingTrust(at:pivot,half:Int(size/2)),a.timingTrust(at:base,half:Int(size/2)))>0.55 else{return false}
            if kind==33 {return (into?.voiced(pivot-4*other,pivot) ?? 0)>0.34}
            if kind==32 {return hasLead>0.15}
            return b.bass(at:pivot-4*other)>0.32 && a.bass(at:base-4*beat)>0.32
        case 28:
            return hasLead>0.46 && into != nil && strong && b.bass(at:hit-12*other,beats:10)>0.48
        case 29:return synced && compatible && out != nil && strong && (into?.voiced(hit,hit+2*other) ?? 0)>0.64
        case 30:return (out?.voiced(exit-3*beat,exit) ?? 0)>0.40 && strong
        case 31:return out != nil && drums>0.50 && strong && a.bass(at:start,beats:8)>0.46
        case 5,6,8,24,27:return hasLead<0.48 && strong
        case 26:return a.density(at:exit-beat,beats:1)>0.27
        default:return false
        }
    }
}

extension Booth {
    func reviseTransition(_ index:Int,kind:Int) {
        guard !performingSet,!preparingSet,!isBusy,loading.isEmpty,!decks.contains(where:{$0.running}),
              setRows.indices.contains(index),setRows.indices.contains(index+1),
              setRows[index].accepts(kind,to:setRows[index+1]) else{return}
        let rows=setRows,minutes=setMinutes,genres=setGenres,pace=setPace,party=partyOnly,arc=setArc,fresh=skipPlayed,video=setVideoOnly
        let original=savedSets.first{$0.id==currentSetID}
        let base=original?.title.components(separatedBy:"  /  Mix #").first ?? "Performance"
        let editName=String(base.prefix(41))+"  /  Mix #\(index+1) · "+moveNames[kind]
        let persist = !CommandLine.arguments.contains("--check") || CommandLine.arguments.contains("--isolated")
        stopListen();setTicket &+= 1
        let token=setTicket,flag=DispatchWorkItem{}
        buildJob=flag;setProgress=0;preparingSet=true
        setStatus="Preparing "+moveNames[kind]+" → "+rows[index+1].track.title
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result {()throws->([SetRow],SavedSet?) in
                var updated=rows,row=rows[index]
                let next=rows[index+1]
                row.routine=nil;row.singerTurn=nil;row.wordEcho=nil;row.style=kind;row.blendBars=kind==16 ? BassPlan.bars:row.revisionBars(kind,to:next)
                row.reason="Your mix • \(row.blendBars ?? 0) bars • in "+timeString(next.cue)
                try autoreleasepool {try row.rebuildClip(next)}
                guard row.clipFits(next) else{throw BuildFailure("Timing changed • original kept")}
                if flag.isCancelled {throw CancellationError()}
                updated[index]=row
                guard persist else{return (updated,nil)}
                let set=try SavedSet(updated,minutes:minutes,genres:genres,pace:pace,party:party,title:editName,arc:arc,fresh:fresh,videoOnly:video)
                try set.write(updated,cancelled:{flag.isCancelled},reusing:original,except:index)
                return (updated,set)
            }
            DispatchQueue.main.async {
                guard self.setTicket==token else{return}
                self.preparingSet=false;self.buildJob=nil
                switch result {
                case .failure(let error):self.setStatus=error.localizedDescription
                case .success(let (updated,saved)):
                    self.setRows=updated;self.currentSetID=saved?.id
                    if saved != nil {self.refreshSavedSets()}
                    self.setStatus="Mix \(index+1) changed • "+moveNames[kind]+(saved != nil ? " • Copy saved":"")
                    self.setProgress=1
                }
            }
        }
    }
}

// Only the replacement and the handoff before it may change. The rest of
// the timeline, including the final fade, keeps its original wall clock.
struct RequestEdit {
    let rows:[SetRow],index:Int,track:Track,hints:EntryHints,words:[Word]
    var affected:Set<Int> {Set([index-1,index].filter{$0>=0 && $0+1<rows.count})}

    // A full number of guest bars must fit between the two fixed landings.
    // Cap tempo adjustment at the same six percent as the live matcher.
    static func rates(span:Double,bpm:Double)->[Double] {
        guard span.isFinite,(8...14400).contains(span),(40...240).contains(bpm) else{return []}
        let bars=span*bpm/240
        let low=Int(ceil(0.94*bars-0.000001)),high=Int(floor(1.06*bars+0.000001))
        guard low<=high else{return []}
        return (low...high).map{Double(Float(Double($0)/bars))}.sorted{abs($0-1)<abs($1-1)}
    }

    private func transition(_ left:SetRow,_ right:SetRow,avoid:Int)->(row:SetRow,score:Double)? {
        var a=left
        a.style = -1;a.clip=nil;a.inspection=nil;a.routine=nil;a.singerTurn=nil;a.wordEcho=nil;a.bassMatch=nil;a.banks=nil
        let out=a.cue+a.sourceSpan,hit=right.cue
        let ratio=a.track.bpm*a.tempo/max(1,right.track.bpm*right.tempo)
        let sourceBeat=60/max(1,a.track.bpm),destBeat=60/max(1,right.track.bpm)
        let synced=abs(1-ratio)<0.0005
        var options=[(Int,Double)]()
        if synced {
            // The same beat grid can drift locally. Check each overlap at
            // the actual cue, and retain the usual key and vocal gates.
            for (kind,weight) in [(3,3.2),(22,2.9),(17,2.7),(4,2.45),(23,2.35)] {
                let half=editBars(kind)*2
                let x=out-Double(half)*sourceBeat,y=hit-Double(half)*destBeat
                guard y>=0,let one=a.track.analysis?.phrases,let two=right.track.analysis?.phrases,
                      min(one.timingTrust(at:x,half:half),two.timingTrust(at:y,half:half))>=0.55 else{continue}
                let vocalA=a.track.stem?.voiced(x-Double(half)*sourceBeat,out) ?? 0
                let vocalB=right.track.stem?.voiced(y-Double(half)*destBeat,hit) ?? 0
                if min(vocalA,vocalB)<0.43 {options.append((kind,weight))}
            }
        }
        if MetricPivot(ratio) != nil {options.append((19,2.0))}
        if (0.75...1.33).contains(ratio) && abs(1-ratio)>0.025 {options.append((25,1.5))}
        options += [(27,1.05),(26,0.84),(18,0.66),(7,0.31)]
        var winner:(kind:Int,score:Double)?
        for (kind,weight) in options where a.accepts(kind,to:right) {
            let value=weight-(kind==avoid ? 0.96:0)
            if value>(winner?.score ?? -.infinity){winner=(kind,value)}
        }
        guard let best=winner else{return nil}
        a.style=best.kind;a.blendBars=editBars(best.kind)
        a.reason="Request • \(editBars(best.kind)) bars • in "+timeString(hit)
        return (a,best.score)
    }

    func plan(cancelled:()->Bool)throws->[SetRow] {
        guard rows.indices.contains(index),let a=track.analysis,(40...240).contains(a.bpm),
              a.grid.isFinite,a.grid>=0,a.grid<a.seconds else{throw BuildFailure("Analyze the requested track first")}
        let slot=rows[index],bar=240/a.bpm,beat=bar/4,map=a.phrases
        let previous=index>0 ? rows[index-1]:nil,next=rows.indices.contains(index+1) ? rows[index+1]:nil
        let limit=min(a.seconds*0.68,a.seconds-slot.span*0.94-2)
        guard limit>=0,slot.span>=8 else{throw BuildFailure("This slot needs a longer track")}
        var rates=Self.rates(span:slot.span,bpm:a.bpm)
        // The last song fades out without a second downbeat constraint.
        if next==nil {
            rates=[1]
            if let previous {
                let speed=previous.track.bpm*previous.tempo/a.bpm
                if (0.94...1.06).contains(speed) {rates.append(Double(Float(speed)))}
            }
        }
        var shifts=[0]
        for neighbor in [previous,next].compactMap({$0}) {
            if let key=neighbor.track.tags?.pitch,let target=track.tags?.pitch,
               let step=NoteKey.match(key+neighbor.shift,target),abs(step)==1,!shifts.contains(step) {shifts.append(step)}
        }
        var anchors=[Double:Double]()
        func offer(_ candidate:Double,_ bonus:Double,fromCue:Bool=false) {
            guard candidate.isFinite else{return}
            let cue=a.grid+((candidate-a.grid)/beat).rounded()*beat
            // A trusted pickup belongs at its exact source sample. If it
            // misses this slot's grid, leave it for manual use instead of
            // claiming the bonus for a different beat.
            guard cue>=0,cue<=limit,!fromCue || abs(cue-candidate)<beat*0.16 else{return}
            let level=map.density(at:cue,beats:8)
            guard level>0.28,!words.contains(where:{$0.start<cue-0.06 && $0.end>cue+0.04}) else{return}
            let value=bonus+hints.bonus(cue,beat)+level*1.6+0.4*map.bass(at:cue)
            anchors[cue]=max(anchors[cue] ?? 0,value)
        }
        offer(a.grid,0.05);offer(a.opening,0.4)
        for point in hints.pads+hints.saved {offer(point,0.35,fromCue:true)}
        if let drop=hints.drop {offer(drop,0.55,fromCue:true)}
        for boundary in map.boundaries(from:0,through:limit) {
            offer(boundary.at,boundary.weight+max(0,boundary.rise))
        }
        let candidates=anchors.sorted{$0.value==$1.value ? $0.key<$1.key:$0.value>$1.value}
        var best:(row:SetRow,before:SetRow?,score:Double)?
        for tempo in rates {
            if cancelled(){throw CancellationError()}
            let last=a.seconds-2-slot.span*tempo
            for (cue,entry) in candidates.lazy.filter({$0.key<=last}).prefix(12) {
                let exit=cue+slot.span*tempo
                let body=map.density(at:exit-8*beat,beats:8)
                guard body>0.20 || next==nil else{continue}
                let release=body-map.density(at:exit,beats:8)
                let cut=words.contains{$0.start<exit-0.06 && $0.end>exit+0.04}
                for shift in shifts {
                    var row=SetRow(track:track.withBPM(a.bpm),at:slot.at,cue:cue,grid:a.grid,length:a.seconds)
                    row.span=slot.span;row.tempo=tempo;row.shift=shift;row.locked=shift != 0 || tempo != 1
                    var score=entry+max(0,release)-abs(tempo-1)*17-Double(abs(shift))*0.4-(cut ? 1.5:0)
                    var before:SetRow?
                    if let previous {
                        let avoid=index>1 ? rows[index-2].style:-1
                        guard let incoming=transition(previous,row,avoid:avoid) else{continue}
                        before=incoming.row;score+=incoming.score
                    }
                    if let next {
                        guard let outgoing=transition(row,next,avoid:before?.style ?? next.style) else{continue}
                        row=outgoing.row;score+=outgoing.score-(row.style==next.style ? 0.36:0)
                    }
                    if score>(best?.score ?? -.infinity){best=(row,before,score)}
                }
            }
        }
        guard let best else{throw BuildFailure("No safe phrase fits here • try another slot")}
        var result=rows
        result[index]=best.row
        if let before=best.before {result[index-1]=before}
        return result
    }

    func rendered(cancelled:()->Bool)throws->[SetRow] {
        var updated=try plan(cancelled:cancelled)
        for i in affected.sorted() {
            if cancelled(){throw CancellationError()}
            var row=updated[i]
            let next=updated[i+1]
            try autoreleasepool{try row.rebuildClip(next)}
            guard row.clipFits(next) else{throw BuildFailure("Transition timing changed • original kept")}
            updated[i]=row
        }
        if cancelled(){throw CancellationError()}
        guard zip(rows,updated).allSatisfy({$0.at==$1.at && $0.span==$1.span}) else {
            throw BuildFailure("The set duration changed • original kept")
        }
        return updated
    }
}

struct SetRequestCommand {
    let index:Int,ticket:Int,original:String,setID:String?,approval:RequestApproval
}

extension Booth {
    // A request grants a single local recording. The DJ may explicitly
    // make a genre exception, but a hidden recording or a played edit
    // cannot bypass those filters by arriving under another title.
    func requestTrack(_ choice:SetRequestCommand,ticket:Int)throws->Track {
        guard assist,showSet,!performingSet,!isBusy,!hasLater,!audioInUse,!listening,
              preview==nil,previewSetIndex==nil,loading.isEmpty else{
            throw BuildFailure("Stop the decks and previews before editing a request")
        }
        guard setTicket==ticket,currentSetID==choice.setID,setRows.indices.contains(choice.index),
              setRows[choice.index].track.key==choice.original else{throw BuildFailure("Choose a slot in the current set")}
        let grant=choice.approval,song=grant.song
        guard requests.permits(grant),library.indices.contains(song.id),
              library[song.id].key==song.localKey else{throw BuildFailure("Request approval changed")}
        let track=library[song.id],record=track.song.record
        guard !setVideoOnly || FilmLibrary.shared.contains(track) else{throw BuildFailure("No matched video for this request")}
        guard !setRows.contains(where:{$0.track.song.record==record || $0.track.key==track.key}) else{
            throw BuildFailure("Already in this set")
        }
        guard !library.contains(where:{$0.song.record==record && hiddenTracks.contains($0.key)}),
              !setRows.enumerated().contains(where:{$0.offset != choice.index && hiddenTracks.contains($0.element.track.key)})
        else{throw BuildFailure("Hidden recording • check your set")}
        guard !skipPlayed || !library.contains(where:{$0.song.record==record && played.contains($0.key)})
        else{throw BuildFailure("Already played • fresh tracks only")}
        guard let file=track.file,let analysis=track.analysis,!analysis.stamp.isEmpty,song.localStamp==analysis.stamp,
              TrackAnalysis.stamp(file)==analysis.stamp,(40...240).contains(analysis.bpm) else{
            throw BuildFailure("Analyze this local track first")
        }
        guard analysis.seconds>=setRows[choice.index].span*0.94+2 else{throw BuildFailure("Too short for this slot")}
        return track
    }

    func appendSetRequests(to menu:NSMenu,at index:Int) {
        guard setRows.indices.contains(index) else{return}
        let title="Replace with approved request"
        let submenu=NSMenu(title:title)
        menu.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=submenu
        if preparingSet || performingSet || isBusy || hasLater || audioInUse || previewSetIndex != nil {
            submenu.addItem(withTitle:"Stop playback and preparation first",action:nil,keyEquivalent:"")
            return
        }
        if requests.approvals.isEmpty {
            submenu.addItem(withTitle:"Approve a local match in Song Requests (⌘R)",action:nil,keyEquivalent:"")
            return
        }
        submenu.addItem(withTitle:"Slot \(index+1) • keep length and save a copy",action:nil,keyEquivalent:"")
        let filtered=Set(eligibleTracks.map{$0.song.record})
        var seen=Set<Int>()
        for item in requests.queue.sorted(by:{$0.votes>$1.votes}) {
            guard let grant=requests.approvals[item.id],seen.insert(grant.song.id).inserted else{continue}
            let command=SetRequestCommand(index:index,ticket:setTicket,original:setRows[index].track.key,
                                          setID:currentSetID,approval:grant)
            let name=grant.song.title+"  —  "+grant.song.artist
            do {
                let track=try requestTrack(command,ticket:setTicket)
                let suffix=filtered.contains(track.song.record) ? "":"   •   outside current filters"
                let option=submenu.addItem(withTitle:name+suffix,action:#selector(selectSetRequest(_:)),keyEquivalent:"")
                option.target=self;option.representedObject=command
            }catch {
                submenu.addItem(withTitle:name+"   •   "+error.localizedDescription,action:nil,keyEquivalent:"")
            }
        }
    }

    @objc private func selectSetRequest(_ item:NSMenuItem) {
        guard let choice=item.representedObject as? SetRequestCommand else{return}
        beginRequestEdit(choice)
    }

    func beginRequestEdit(_ choice:SetRequestCommand) {
        guard !preparingSet else{return}
        let track:Track
        do {track=try requestTrack(choice,ticket:choice.ticket)}
        catch {setStatus=error.localizedDescription;return}
        let edit=RequestEdit(rows:setRows,index:choice.index,track:track,hints:CueLibrary.shared.hints(track),
                             words:transcripts[track.index] ?? [])
        let minutes=setMinutes,genres=setGenres,pace=setPace,party=partyOnly,arc=setArc,fresh=skipPlayed,video=setVideoOnly
        let original=savedSets.first{$0.id==currentSetID}
        let base=original?.title.components(separatedBy:"  /  Request #").first ?? "Performance"
        let title=String(base.prefix(44))+"  /  Request #\(choice.index+1)"
        let persist = !CommandLine.arguments.contains("--check") || CommandLine.arguments.contains("--isolated")
        setTicket &+= 1
        let ticket=setTicket,flag=DispatchWorkItem{},progress=setProgress
        preparingSet=true;buildJob=flag;setProgress=0.1
        setStatus="Checking both handoffs • "+track.title
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let rows=try edit.rendered(cancelled:{flag.isCancelled})
                let saved=persist ? try SavedSet(rows,minutes:minutes,genres:genres,pace:pace,party:party,
                                                title:title,arc:arc,fresh:fresh,videoOnly:video):nil
                // Validation, rename and adoption occur in one turn on main.
                // A concurrent revoke, hide, stop or stale menu cannot leave
                // behind an accidentally playable saved performance.
                let commit:(URL?,URL?)throws->Void={part,destination in
                    try DispatchQueue.main.sync {
                        guard !flag.isCancelled,self.setTicket==ticket,self.preparingSet else{throw CancellationError()}
                        let current=try self.requestTrack(choice,ticket:ticket)
                        guard current.analysis?.stamp==track.analysis?.stamp,
                              current.analysis?.grid==track.analysis?.grid,current.analysis?.bpm==track.analysis?.bpm
                        else{throw BuildFailure("Requested recording changed • try again")}
                        if let part,let destination {try FileManager.default.moveItem(at:part,to:destination)}
                        self.setRows=rows;self.currentSetID=saved?.id
                        self.preparingSet=false;self.buildJob=nil;self.setProgress=1
                        if saved != nil {self.refreshSavedSets()}
                        self.setPage=choice.index/self.tracksPerPage
                        self.setStatus="Request in slot \(choice.index+1) • same duration"+(saved==nil ? "":" • copy saved")
                        self.needsDisplay=true
                    }
                }
                if let saved {
                    try saved.write(rows,cancelled:{flag.isCancelled},reusing:original,excluding:edit.affected,
                                    install:{try commit($0,$1)})
                }else{try commit(nil,nil)}
            }catch {
                DispatchQueue.main.async {
                    guard self.setTicket==ticket else{return}
                    self.preparingSet=false;self.buildJob=nil;self.setProgress=progress
                    self.setStatus="Original kept • "+error.localizedDescription
                    self.needsDisplay=true
                }
            }
        }
    }
}
