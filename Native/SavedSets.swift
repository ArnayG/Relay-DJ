import AppKit
import AVFoundation

// Store the timeline and short transition clips, never a copy of a full source
// track. A completed folder becomes visible in a single directory rename.
struct SavedSet:Codable {
    private struct Entry:Codable {
        let path:String,stamp:String,at:Double,cue:Double,grid:Double,length:Double,bpm:Double
        let style:Int,reason:String,tempo:Double,shift:Int,locked:Bool,bars:Int?,span:Double
        let frames:Int,bass:BassMatch?,routineID:String?
        let drumSource:DrumSource?
        let pitchPerformance:PitchPerformance?
        let singerTurn:Double?
        let wordEcho:WordEcho?
        // Optional because existing manifests predate the new renderers.
        // Mark each handoff separately so Save As and single-row revisions
        // preserve the provenance of every untouched clip.
        let mixVersion:Int?
        let loopVocalMask:LoopVocalMask?
        init(_ row:SetRow) throws {
            guard let file=row.track.file else {throw BuildFailure("Sets require local tracks")}
            let current=TrackAnalysis.stamp(file);path=file.path;stamp=current
            guard !stamp.isEmpty,row.track.analysis.map({$0.stamp==current}) ?? true else {
                throw BuildFailure("Track changed • "+row.track.title)
            }
            drumSource=(row.style==25 || row.style==19) ? row.clip.flatMap(DrumSource.read):nil
            pitchPerformance=row.style==PitchArrange.style ? row.clip.flatMap(PitchPerformance.read):nil
            mixVersion=row.legacyMix ? 0:1
            loopVocalMask=row.banks?.vocalMask
            at=row.at;cue=row.cue;grid=row.grid;length=row.length;bpm=row.track.bpm
            style=row.style;reason=row.reason;tempo=row.tempo;shift=row.shift;locked=row.locked
            singerTurn=row.singerTurn;wordEcho=row.wordEcho
            routineID=row.routine?.id;bars=row.blendBars;span=row.span;frames=Int(row.clip?.frameLength ?? 0);bass=row.bassMatch
        }
    }
    let id:String,title:String,minutes:Int,genres:[String],seconds:Double,pace:Int,party:Bool
    let created:Date
    let arc:SetArc?,fresh:Bool?,videoOnly:Bool?
    private let version:Int,entries:[Entry]
    var count:Int {entries.count}
    var programKeys:[String] {entries.map(\.path)}
    func includesHidden(_ hidden:Set<String>)->Bool {entries.contains{hidden.contains($0.path)}}
    static var root:URL {
        if CommandLine.arguments.contains("--check") && CommandLine.arguments.contains("--isolated") {
            return dataRoot.appendingPathComponent("show-tests")
        }
        return dataRoot.deletingLastPathComponent().appendingPathComponent("Performances")
    }
    private var folder:URL {Self.root.appendingPathComponent(id,isDirectory:true)}
    static func catalog()->[Self] {
        // Some synced folders mark every item hidden. A complete set has
        // a UUID directory and a matching manifest. Partial dot-prefixed
        // directories cannot pass the UUID check.
        let folders=(try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:[])) ?? []
        return folders.compactMap { dir -> Self? in
            guard UUID(uuidString:dir.lastPathComponent) != nil,
                  let set=decodeLocal(Self.self,at:dir.appendingPathComponent("set.json")),
                  set.id==dir.lastPathComponent,(1...3).contains(set.version),set.count>0,set.count<=400,
                  (0...2).contains(set.pace),(1...240).contains(set.minutes),
                  set.seconds>0,set.seconds<=14401 else{return nil}
            return set
        }.sorted{$0.created>$1.created}
    }
    init(_ rows:[SetRow],minutes:Int,genres:Set<String>,pace:Int,party:Bool,title:String?,arc:SetArc = .open,fresh:Bool=true,videoOnly:Bool=false)throws {
        self.arc=arc;self.fresh=fresh;self.videoOnly=videoOnly
        id=UUID().uuidString;version=3;created=Date()
        self.minutes=minutes;self.pace=pace;self.genres=genres.sorted();self.party=party
        entries=try rows.map(Entry.init)
        seconds=rows.last?.end ?? 0
        guard !rows.isEmpty,seconds>0 else{throw BuildFailure("No tracks to save")}
        let fmt=DateFormatter();fmt.dateFormat="MMM d · HH:mm"
        let name=genres.isEmpty ? (party ? "Party":"All genres"):self.genres.prefix(2).joined(separator:" + ")
        self.title=title ?? (videoOnly ? "Video • ":"")+"\(name)  /  "+fmt.string(from:created)
    }
    func write(_ rows:[SetRow],cancelled:()->Bool,reusing original:SavedSet?=nil,except changed:Int?=nil,
               excluding:Set<Int>=[],install:((URL,URL)throws->Void)?=nil)throws {
        let fm=FileManager.default,part=Self.root.appendingPathComponent("."+id)
        try fm.createDirectory(at:part,withIntermediateDirectories:true)
        defer {if fm.fileExists(atPath:part.path) {try? fm.removeItem(at:part)}}
        var settings=stereo.settings
        settings[AVLinearPCMIsNonInterleaved]=false
        for (i,row) in rows.dropLast().enumerated() {
            if cancelled(){throw CancellationError()}
            guard let clip=row.clip,clip.frameLength>0 else{throw BuildFailure("Missing transition • "+row.track.title)}
            if let match=row.bassMatch {
                guard row.style==16,match.valid,let banks=row.banks,match.period==banks.period else{
                    throw BuildFailure("Missing loop channels • "+row.track.title)
                }
                for (lane,pcm) in [banks.left,banks.right].enumerated() {
                    let target=part.appendingPathComponent("\(i)-\(lane).caf")
                    let writer=try AVAudioFile(forWriting:target,settings:settings)
                    try writer.write(from:pcm)
                }
            }
            let destination=part.appendingPathComponent("\(i).caf")
            if let source=original,source.version==version,i != changed,!excluding.contains(i),source.entries.indices.contains(i),
               source.entries[i].frames==entries[i].frames {
                // copyItem can use an APFS clone. The two sets remain independent.
                let from=source.folder.appendingPathComponent("\(i).caf")
                if let audio=try? AVAudioFile(forReading:from),audio.length==entries[i].frames,
                   audio.processingFormat==stereo,(try? fm.copyItem(at:from,to:destination)) != nil {continue}
            }
            let file=try AVAudioFile(forWriting:destination,settings:settings)
            try file.write(from:clip)
        }
        if cancelled(){throw CancellationError()}
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        try encoder.encode(self).write(to:part.appendingPathComponent("set.json"),options:.atomic)
        if cancelled(){throw CancellationError()}
        // A request edit validates the latest DJ approval on the main queue
        // immediately before this same-volume rename. Failure discards part.
        if let install {try install(part,folder)}
        else{try fm.moveItem(at:part,to:folder)}
    }
    func read(_ library:[Track],cancelled:()->Bool)throws->[SetRow] {
        var rows=[SetRow]()
        for (i,entry) in entries.enumerated() {
            if cancelled() {throw CancellationError()}
            guard let t=library.first(where:{$0.key==entry.path}),let file=t.file,
                  TrackAnalysis.stamp(file)==entry.stamp else {
                throw BuildFailure("Missing or changed • "+URL(fileURLWithPath:entry.path).lastPathComponent)
            }
            let final=i==count-1
            guard abs(entry.at-(rows.last?.end ?? 0))<0.002,entry.at>=0,entry.span>0,
                  (0.8...1.2).contains(entry.tempo),(-2...2).contains(entry.shift),
                  entry.grid>=0,entry.grid<entry.length,(0...240).contains(entry.bpm),
                  entry.cue>=0,entry.cue+entry.span*entry.tempo<entry.length,
                  [1,2,4,8,16].contains(entry.bars ?? 4),
                  final ? entry.style == -1:renderedMove(entry.style) else{throw BuildFailure("Invalid show timeline • rebuild set")}
            var row=SetRow(track:t.withBPM(entry.bpm),at:entry.at,cue:entry.cue,grid:entry.grid,length:entry.length)
            row.style=entry.style;row.reason=entry.reason;row.tempo=entry.tempo;row.shift=entry.shift
            row.locked=entry.locked;row.blendBars=entry.bars;row.span=entry.span
            if let turn=entry.singerTurn {
                guard splitMove(entry.style),entry.routineID==nil,turn.isFinite,
                      abs(turn-StemPhrasing(entry.style).voiceTurn)<=2 else{
                    throw BuildFailure("Invalid vocal switch • rebuild set")
                }
                row.singerTurn=turn
            }
            if let echo=entry.wordEcho {
                guard !final,entry.style==30,entry.bars==2,entry.routineID==nil,entry.bpm>0 else{
                    throw BuildFailure("Invalid word echo • rebuild set")
                }
                let next=entries[i+1]
                guard next.bpm>0,echo.matches(exit:entry.cue+entry.span*entry.tempo,entry:next.cue,
                        beatA:60/entry.bpm,beatB:60/next.bpm,rateA:entry.tempo,rateB:next.tempo,until:next.length) else{
                    throw BuildFailure("Word echo no longer matches this pair • rebuild set")
                }
                row.wordEcho=echo
            }
            if !final {
                row.legacyMix=(entry.mixVersion ?? 0)<1 &&
                    (liveExchange(entry.style) || [16,19,25,PitchArrange.style].contains(entry.style))
                let clipURL=folder.appendingPathComponent("\(i).caf")
                guard let f=try? AVAudioFile(forReading:clipURL),f.processingFormat==stereo,
                      f.length==entry.frames,entry.frames>0,entry.frames<=Int(80*rate),
                      let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(entry.frames)) else{
                    throw BuildFailure("Missing mix \(i+1) • rebuild set")
                }
                try f.read(into:clip)
                guard clip.frameLength==entry.frames else{throw BuildFailure("Short mix \(i+1) • rebuild set")}
                if entry.style==25 || entry.style==19,entry.bars==TempoArc.bars {entry.drumSource?.mark(clip)}
                if entry.style==PitchArrange.style {entry.pitchPerformance?.mark(clip)}
                row.clip=clip
            }
            rows.append(row)
        }
        guard abs((rows.last?.end ?? 0)-seconds)<0.002 else{throw BuildFailure("Timeline length mismatch")}
        for i in rows.indices.dropLast() {
            if cancelled() {throw CancellationError()}
            // Version 1 stored Loop Swap as a single pre-mixed clip that
            // needed the receiving deck's tempo. Live loop previews are 1×.
            let next=rows[i+1]
            if let id=entries[i].routineID {
                guard let pair=PairRoutine.catalog[id],pair.style==rows[i].style,rows[i].blendBars==8,
                      PairRoutine.find(rows[i].track,next.track)?.id==id else{throw BuildFailure("Pair changed • prepare again")}
                rows[i].routine=pair
            }
            if version<3 && (rows[i].style==16 || [3,23].contains(rows[i].style)) {
                // Earlier versions used a faster EQ transfer. Rebuild the
                // rehearsal, keeping the source timing and the saved version.
                var source=rows[i]
                try autoreleasepool {try source.rebuildClip(next)}
                rows[i]=source
            }
            // A v1/v2 migration may already have rebuilt these channels.
            if rows[i].banks==nil,let match=entries[i].bass {
                guard match.valid,rows[i].style==16,let recordedBars=rows[i].blendBars,BassPlan.supports(recordedBars),
                      rows[i].track.bpm>=40,next.track.bpm>=40 else{throw BuildFailure("Invalid bass loop")}
                func bank(_ lane:Int,_ bpm:Double)throws->AVAudioPCMBuffer {
                    let url=folder.appendingPathComponent("\(i)-\(lane).caf")
                    let n=Int((Double(recordedBars*4)*60*rate/bpm).rounded())
                    guard let file=try? AVAudioFile(forReading:url),file.processingFormat==stereo,file.length==n,
                          let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(n))
                    else{throw BuildFailure("Missing bass loop \(i+1) • rebuild set")}
                    try file.read(into:pcm)
                    guard pcm.frameLength==n else{throw BuildFailure("Short loop • rebuild set")}
                    return pcm
                }
                let origin=next.cue-Double(match.period)*60/next.track.bpm
                guard origin>=(-0.00001) else{throw BuildFailure("Invalid loop cue")}
                let left=try bank(0,rows[i].track.bpm),right=try bank(1,next.track.bpm)
                rows[i].bassMatch=match
                rows[i].banks=LoopSignal(left:left,right:right,startB:origin,period:match.period,
                                         vocalMask:entries[i].loopVocalMask ?? .unmasked)
            }else if rows[i].banks==nil && rows[i].style==16 && rows[i].blendBars != 2 {
                throw BuildFailure("Missing loop arrangement")
            }

            guard rows[i].clipFits(rows[i+1]) else {throw BuildFailure("Wrong mix length at \(i+1) • rebuild set")}
            let inspection=rows[i].inspect(next)
            guard inspection != nil else {throw BuildFailure("Invalid preview audio at \(i+1) • rebuild set")}
            rows[i].inspection=inspection
        }
        return rows
    }

    // A refresh never reorders the set or overwrites the old recording.
    // Unavailable stems or a changed analysis can prevent one handoff
    // from being reprinted. In that case retain its exact original audio.
    func refreshedCopy(_ rows:[SetRow],cancelled:()->Bool,
                       progress:(Int,Int)->Void)throws->(SavedSet,[SetRow],Int) {
        guard rows.count==entries.count,zip(rows,entries).allSatisfy({row,item in
            row.track.key==item.path && row.at==item.at && row.cue==item.cue &&
            row.span==item.span && row.style==item.style && row.tempo==item.tempo &&
            row.shift==item.shift && row.blendBars==item.bars
        }) else{throw BuildFailure("Set changed • reopen the saved performance")}
        let pending=rows.indices.dropLast().filter{rows[$0].legacyMix}
        var output=rows,changed=Set<Int>()
        for (n,i) in pending.enumerated() {
            if cancelled(){throw CancellationError()}
            progress(n+1,pending.count)
            var candidate=rows[i]
            do {
                try autoreleasepool {try candidate.rebuildClip(rows[i+1])}
                guard candidate.clipFits(rows[i+1]),let test=candidate.inspection,
                      test.peak<1,test.quietFor<0.25 else{continue}
                output[i]=candidate;changed.insert(i)
            } catch is CancellationError {throw CancellationError()}
              catch {continue}
        }
        if cancelled(){throw CancellationError()}
        guard !changed.isEmpty else{throw BuildFailure("No refreshable mixes • kept the original")}
        let name=title.hasSuffix(" / Updated") ? title:String(title.prefix(70))+" / Updated"
        let copy=try SavedSet(output,minutes:minutes,genres:Set(genres),pace:pace,party:party,
                              title:name,arc:arc ?? .open,fresh:fresh ?? true,videoOnly:videoOnly ?? false)
        try copy.write(output,cancelled:cancelled,reusing:self,excluding:changed)
        return (copy,output,changed.count)
    }
}

extension Booth {
    func eligibleTracks(for genres:Set<String>)->[Track] {
        setPoolCache.eligible(self,genres)
    }
    var eligibleTracks:[Track] {eligibleTracks(for:setGenres)}
    var eligibleCount:Int {eligibleTracks.count}
    func eligibleSeconds(_ tracks:[Track])->Double {
        tracks.reduce(0){$0+max(0,(lengths[$1.index] ?? 0)-4)}
    }
    var eligibleSeconds:Double {eligibleSeconds(eligibleTracks)}
    func openSetPanel(){
        stopFullAuto()
        if trials.path != nil {stopListen()}
        if !assist {setAssist()}
        if !preparingSet,!performingSet,setRows.isEmpty {setVideoOnly=onlyVideo}
        refreshSavedSets();showSet=true;window?.makeFirstResponder(self)
        if performingSet {followSetTrack()}
    }
    func closeSetPanel(){
        if previewSetIndex != nil {stopListen()}
        showSet=false;window?.makeFirstResponder(self)
    }
    func toggleSetPanel(){if showSet && assist {closeSetPanel()}else{openSetPanel()}}
    func refreshSavedSets(){savedSets=SavedSet.catalog();savedSetPage=0}
    func openSet(_ set:SavedSet) {
        guard !performingSet,!preparingSet else{return}
        if set.includesHidden(hiddenTracks) {
            setMinutes=set.minutes;setPace=set.pace;setGenres=Set(set.genres);partyOnly=set.party
            setArc=set.arc ?? .open;skipPlayed=set.fresh ?? true;setVideoOnly=set.videoOnly ?? false
            message="Rebuilding without hidden tracks • original preserved"
            buildSet(title:set.title+" • Revised")
            return
        }
        stopListen();setTicket &+= 1
        let token=setTicket,tracks=library,flag=DispatchWorkItem{}
        setProgress=0;preparingSet=true;buildJob=flag;setStatus="Checking tracks and loading prepared transitions…"
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result {try set.read(tracks,cancelled:{flag.isCancelled})}
            DispatchQueue.main.async {
                guard self.setTicket==token else{return}
                self.preparingSet=false;self.buildJob=nil
                switch result {
                case .success(let rows):
                    self.setRows=rows;self.currentSetID=set.id;self.setPage=0;self.setIndex=0
                    self.setMinutes=set.minutes;self.setPace=set.pace;self.setGenres=Set(set.genres)
                    self.setArc=set.arc ?? .open;self.skipPlayed=set.fresh ?? true;self.setVideoOnly=set.videoOnly ?? false
                    self.partyOnly=set.party;self.scroll=0;self.setProgress=1;self.setStatus="Ready • "+set.title
                    if rows.contains(where:{$0.legacyMix}) {
                        self.setStatus="Earlier mix • Refresh Copy updates transitions and keeps the same tracks and timing"
                    }
                    if self.setVideoOnly {
                        let missing=rows.filter{!FilmLibrary.shared.contains($0.track)}.count
                        if missing>0 {self.setStatus="Video missing for \(missing) • LED fallback available or rebuild"}
                    }
                    let hidden=rows.filter{self.hiddenTracks.contains($0.track.key)}.count
                    if hidden>0 {self.setStatus="Original includes \(hidden) hidden • rebuild to replace"}
                case .failure(let error):self.setStatus=error.localizedDescription
                }
            }
        }
    }
    func refreshSetCopy() {
        guard !performingSet,!preparingSet,!isBusy,loading.isEmpty,!decks.contains(where:{$0.running}),
              setRows.contains(where:{$0.legacyMix}),let set=savedSets.first(where:{$0.id==currentSetID})
        else{return}
        stopListen();setTicket &+= 1
        let token=setTicket,rows=setRows,flag=DispatchWorkItem{}
        buildJob=flag;preparingSet=true;setProgress=0;setStatus="Updating mixes in a new copy…"
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result {
                try set.refreshedCopy(rows,cancelled:{flag.isCancelled}) {n,total in
                    DispatchQueue.main.async {
                        guard self.setTicket==token else{return}
                        self.setProgress=Double(n-1)/Double(total)
                        self.setStatus="Refreshing mix \(n) of \(total) • original preserved"
                    }
                }
            }
            DispatchQueue.main.async {
                guard self.setTicket==token else{return}
                self.preparingSet=false;self.buildJob=nil
                switch result {
                case .failure(let error):self.setStatus=error.localizedDescription
                case .success(let (copy,updated,count)):
                    self.setRows=updated;self.currentSetID=copy.id;self.refreshSavedSets();self.setProgress=1
                    let kept=updated.filter{$0.legacyMix}.count
                    self.setStatus="Copy saved • \(count) updated"+(kept>0 ? " • \(kept) kept on prior audio":"")+" • Original preserved"
                }
            }
        }
    }
    func saveSetAs(){
        guard !preparingSet,!performingSet,!setRows.isEmpty else{return}
        let prompt=NSAlert()
        prompt.messageText="Save a copy of this performance"
        let field=NSTextField(frame:R(x:0,y:0,width:320,height:25))
        field.stringValue=savedSets.first(where:{$0.id==currentSetID})?.title ?? "My party set"
        prompt.accessoryView=field;prompt.addButton(withTitle:"Save");prompt.addButton(withTitle:"Cancel")
        prompt.window.initialFirstResponder=field
        guard prompt.runModal() == .alertFirstButtonReturn else{return}
        let name=String(field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty else{setStatus="Enter a name for the copy";return}
        stopListen();setTicket &+= 1
        let token=setTicket,rows=setRows,minutes=setMinutes,genres=setGenres,pace=setPace,party=partyOnly,arc=setArc,fresh=skipPlayed,video=setVideoOnly
        let flag=DispatchWorkItem{};buildJob=flag;preparingSet=true;setStatus="Saving a copy…"
        DispatchQueue.global(qos:.utility).async {
            let result=Result {()throws->SavedSet in
                let set=try SavedSet(rows,minutes:minutes,genres:genres,pace:pace,party:party,title:name,arc:arc,fresh:fresh,videoOnly:video)
                try set.write(rows,cancelled:{flag.isCancelled});return set
            }
            DispatchQueue.main.async {
                guard self.setTicket==token else{return}
                self.preparingSet=false;self.buildJob=nil
                switch result {
                case .success(let set):self.refreshSavedSets();self.currentSetID=set.id;self.setStatus="Saved • "+set.title
                case .failure(let error):self.setStatus=error.localizedDescription
                }
            }
        }
    }
    func previewSetRow(_ index:Int){
        if previewSetIndex==index {stopListen();setStatus="Preview stopped";return}
        guard !preparingSet,!performingSet,!isBusy,loading.isEmpty,!decks.contains(where:{$0.running}),
              setRows.indices.contains(index),setRows.indices.contains(index+1),let clip=setRows[index].clip else{return}
        stopListen()
        let phones=audition.privateSetPreview
        guard !phones || audition.deviceName != nil else {
            setStatus="Headphones unavailable • choose OUT or switch preview to MAIN"
            return
        }
        let next=setRows[index+1],row=setRows[index]
        var side=SongSide(clip,next.track.bpm,next.grid,0,nil)
        side.speed=next.tempo;side.shift=next.shift;side.locked=next.locked
        do {
            try audition.play(clip,rehearsalOnMain:!phones,side:row.onDeck ? nil:side)
            if row.onDeck {
                let beats=Double((row.blendBars ?? editBars(row.style))*4)
                var curve=ExchangeCurve(kind:row.style,beats:beats)
                if let turn=row.singerTurn {curve.phrasing.voiceTurn=turn}
                if let routine=row.routine {curve.phrasing.routine=routine;curve.phrasing.voiceTurn=routine.voice}
                curve.levelA=0.85;curve.levelB=0.85;curve.bassMatch=row.bassMatch
                cueMix=PreviewMix(curve:curve,to:1-index%2,duration:beats*60/max(1,row.track.bpm*row.tempo))
            }
            previewSetIndex=index;setStatus=(phones ? "Headphones":"Main")+" preview • \(row.transitionTitle) → "+next.track.title
        }catch {setStatus=error.localizedDescription}
    }
}
