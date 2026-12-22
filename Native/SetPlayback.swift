import AppKit
import AVFoundation

extension Booth {
    var genreCounts:[String:Int] {
        var totals=[String:Int]()
        for t in eligibleTracks(for:[]) {
            for genre in t.crates {totals[genre,default:0]+=1}
        }
        return totals
    }
    func clearSet(){
        guard !performingSet else{return}
        if previewSetIndex != nil {stopListen()}
        currentSetID=nil;setRows=[];setPage=0;setIndex=0;setProgress=0;setStatus="Choose genres and length"
    }
    func stopBuilding(){
        setTicket &+= 1
        buildJob?.cancel();buildJob=nil;preparingSet=false;setStatus="Preparation cancelled"
    }
    func buildSet(title:String?=nil,selection:Set<Int>?=nil){
        guard !preparingSet,!performingSet else{return}
        clearSet()
        preparingSet=true;setTicket &+= 1
        if eligibleTracks.contains(where:{$0.analysis==nil}) {prepareCues()}
        startBuilder(title:title,selection:selection,ticket:setTicket)
    }
    private func startBuilder(title:String?,selection:Set<Int>?,ticket:Int){
        guard ticket==setTicket,preparingSet else{return}
        let pending=eligibleTracks.filter{($0.analysis==nil) && (selection?.contains($0.index) ?? true)}
        let cache=CueLibrary.shared
        if !pending.isEmpty && cache.running {
            setProgress=0.1*Double(cache.completed)/Double(max(1,cache.total))
            setStatus="Analyzing tracks and hot cues • \(cache.completed) of \(cache.total)"
            DispatchQueue.main.asyncAfter(deadline:.now()+0.3){[weak self] in
                self?.startBuilder(title:title,selection:selection,ticket:ticket)
            }
            return
        }
        setStatus="Checking stem and lyric timing…"
        prepareSetMetadata(ticket){[weak self] in
            self?.renderSet(title:title,selection:selection,ticket:ticket)
        }
    }
    private func renderSet(title:String?,selection:Set<Int>?,ticket:Int){
        guard ticket==setTicket,preparingSet else{return}
        let source=eligibleTracks.filter{$0.analysis != nil && (selection?.contains($0.index) ?? true)}
        if let issue=missingPin(source) {preparingSet=false;setStatus=issue;return}
        let minutes=setMinutes,genres=setGenres,pace=setPace,party=partyOnly,arc=setArc,fresh=skipPlayed,video=setVideoOnly
        let persist = !CommandLine.arguments.contains("--check") || title != nil
        var config=SetBuilder(tracks:source,lengths:lengths,genres:setGenres,target:Double(setMinutes)*60,pace:pace,voices:transcripts,wordplay:wordplay,hints:Dictionary(uniqueKeysWithValues:source.map{($0.index,CueLibrary.shared.hints($0))}),stars:starred,arc:arc)
        config.pins=setPins
        config.recent=savedSets.prefix(3).map(\.programKeys)
        let builder=config
        setStatus="Matching phrases, hot cues and downbeats…"
        let flag=DispatchWorkItem{}
        buildJob=flag
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result {()throws->([SetRow],SavedSet?,String?) in
                let rows=try builder.prepare(progress:{fraction,line in
                    DispatchQueue.main.async {
                        if self.setTicket==ticket {self.setStatus=line;self.setProgress=max(self.setProgress,fraction)}
                    }
                },cancelled:{flag.isCancelled})
                if flag.isCancelled {throw CancellationError()}
                guard persist else{return (rows,nil,nil)}
                do {
                    let set=try SavedSet(rows,minutes:minutes,genres:genres,pace:pace,party:party,title:title,arc:arc,fresh:fresh,videoOnly:video)
                    try set.write(rows,cancelled:{flag.isCancelled});return (rows,set,nil)
                }catch {return (rows,nil,error.localizedDescription)}
            }
            DispatchQueue.main.async {
                guard self.setTicket==ticket else{return}
                self.preparingSet=false;self.buildJob=nil
                switch result {
                case .success(let (rows,saved,saveError)):
                    self.setRows=rows;self.setProgress=1
                    if let saved {self.refreshSavedSets();self.currentSetID=saved.id}
                    let total=rows.last?.end ?? 0
                    let songs=rows.count==1 ? "1 song":"\(rows.count) songs"
                    self.setStatus=songs+" • "+self.setClock(total)+(total+1<builder.target ? " available • add genres for more time":" • \(max(0,rows.count-1)) transitions prepared")
                    if let saveError {self.setStatus="Ready in memory • save failed • "+saveError}
                    else if saved != nil {self.setStatus += " • Saved"}
                case .failure(let error):self.setStatus=error.localizedDescription
                }
            }
        }
    }
    // Preflight decodes each source. During playback load only the next deck,
    // never re-render a transition or depend on a network round trip.
    func playSet(){
        guard assist,!setRows.isEmpty,!preparingSet,!mixProtected,!transportHeld,loading.isEmpty,
              !decks.contains(where:{$0.running}) else{setStatus="Pause both decks before starting the set";return}
        guard !setRows.contains(where:{hiddenTracks.contains($0.track.key)}) else {
            message="Replacing hidden songs • press Play when ready";buildSet();return
        }
        guard ready() else{return}
        cancel();stopListen();sampler.stopAll();stopPitch(0);stopPitch(1)
        generated=nil
        setTransport=SetTransport()
        setTicket &+= 1;setIndex = -1;setPage=0;performingSet=true;setDeckReady=false
        setStatus="Loading the opening track…"
        loadSetDeck(0)
    }
    private func loadSetDeck(_ index:Int){
        let row=setRows[index],side=index%2,ticket=setTicket
        setDeckReady=false
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result{()throws->(AVAudioPCMBuffer,Spectrum,SongParts?,[Double]) in
                guard let file=row.track.file,let original=row.track.analysis,
                      TrackAnalysis.stamp(file)==original.stamp else{throw BuildFailure("Track changed • rebuild the set")}
                let b=try row.track.decode()
                guard abs(Double(b.frameLength)/rate-row.length)<0.01 else{throw BuildFailure("Track changed • rebuild the set")}
                return (b,Spectrum(b),SongParts.prepare(row.track,b),Deck.overview(b))
            }
            DispatchQueue.main.async {
                guard self.performingSet,ticket==self.setTicket else{return}
                switch result {
                case .failure:
                    self.takeOver();self.setStatus="Unable to reload "+row.track.title+" • check file"
                case .success(let (pcm,bands,parts,overview)):
                    let d=self.decks[side]
                    self.resetPitch();d.grid=row.grid;d.load(row.track,pcm,parts:parts,overview:overview)
                    d.cue=row.cue;d.volume=0.85
                    for k in 0..<4 {d.knob(k,0)}
                    self.manual[side]=ManualState();self.installCues(side);self.spectra[side]=bands
                    d.seek(row.cue,play:false)
                    if index==0 {
                        self.armMatch(side,rate:row.tempo,shift:row.shift,locked:row.locked,delay:0)
                        self.finishMatch()
                        self.cross=0;self.active=0;self.levels()
                        d.seek(row.cue,play:true)
                        self.setArrived(0)
                    }else{
                        self.setDeckReady=true;self.setStatus="Next • "+row.track.title
                    }
                }
            }
        }
    }
    func setArrived(_ index:Int){
        setIndex=index;followSetTrack();setDeckReady=false
        let row=setRows[index]
        setTransport.arrive(row,now:clock,position:decks[index%2].position)
        style=max(0,row.style);suggested=style;rationale=row.reason;chosen=false;generated=nil
        message="Set • \(index+1) / \(setRows.count)"
        if index+1<setRows.count {
            setStatus="Cueing next deck…"
            loadSetDeck(index+1)
        }else {setStatus="Closing song • automatic fade"}
    }
    func takeOver(){
        guard performingSet else{return}
        performingSet=false;setTicket &+= 1;setDeckReady=false
        for d in decks {d.speed.phaseTrim=1}
        cancel();setStatus="DJ control • pause both decks to replay"
        recommend();message="Your controls"
    }
    func nextSet(){
        guard performingSet,!isBusy,setDeckReady,setIndex>=0,setIndex+1<setRows.count else{return}
        // A short beat-aligned handoff avoids jumping to the outgoing track's future lyric.
        let i=setIndex%2,d=decks[i]
        guard allowSetHandoff(to:1-i,kind:15) else{return}
        let next=setRows[setIndex+1],tempo=setRows[setIndex].tempo
        setTransport.skipped=true;d.speed.phaseTrim=1
        armMatch(1-i,rate:next.tempo,shift:next.shift,locked:next.locked,delay:0)
        finishMatch()
        let pos=d.position
        let beats=(pos-d.grid)/d.beat
        let wait=min(max(0,d.duration-pos-0.1),(floor(beats)+1-beats)*d.beat)
        strips=decks.map(Strip.init)
        let now=clock
        deskReadyFrom=now
        auto=(now+wait/tempo,max(0.1,min(4*d.beat,d.duration-pos-wait)/tempo),cross,1-i,15)
        setStatus="Skipping to "+next.track.title
    }
    func driveSet(){
        guard performingSet,setIndex>=0,!isBusy else{return}
        let row=setRows[setIndex],i=setIndex%2,d=decks[i]
        let remaining=(row.cue+row.sourceSpan-d.position)/row.tempo
        setTransport.adjust(row,deck:d,now:clock,remaining:remaining,overlap:row.overlap)
        if setIndex+1==setRows.count {
            let left=row.end-(setTime ?? row.end-remaining)
            let remaining=abs(left-remaining)<2 ? left:remaining
            if remaining<3 {d.volume=0.85*clamp(remaining/3);levels()}
            if remaining<=0 || !d.running {
                d.seek(row.cue,play:false);d.volume=0.85;levels()
                performingSet=false;setStatus="Set complete • "+setClock(row.end);message="Set complete"
                recommend()
            }
            return
        }
        guard setDeckReady else{return}
        let next=setRows[setIndex+1],b=decks[1-i]
        let exit=row.cue+row.sourceSpan
        guard !d.running || remaining-row.overlap<2 else{return}
        guard allowSetHandoff(to:1-i,kind:d.running ? row.style:2) else{return}
        if !d.running {
            armMatch(1-i,rate:next.tempo,shift:next.shift,locked:next.locked,delay:0)
            finishMatch()
            b.seek(next.cue,play:true);active=1-i;cross=Double(active);levels();setArrived(setIndex+1);return
        }
        var outgoing=SongSide(d),incoming=SongSide(b)
        outgoing.speed=row.tempo;outgoing.shift=row.shift;outgoing.locked=row.locked
        incoming.speed=next.tempo;incoming.shift=next.shift;incoming.locked=next.locked
        guard let clip=row.clip,var e=Edit(prepared:outgoing,next:incoming,style:row.style,exit:exit,hit:next.cue,bars:row.blendBars) else{nextSet();return}
        e.bassMatch=row.bassMatch;e.routine=row.routine;e.singerTurn=row.singerTurn;e.wordEcho=row.wordEcho
        if splitMove(e.kind) && (!d.stems.ready || !b.stems.ready) {
            // A cache may be removed between creating and opening a set.
            // Preserve both measured deck positions and the show clock.
            guard let fallback=Edit(prepared:outgoing,next:incoming,style:3,exit:exit,hit:next.cue,bars:row.blendBars) else{nextSet();return}
            e=fallback;message="Missing isolated parts • using EQ for this handoff"
        }
        let until=(e.start-d.position)/row.tempo
        if row.onDeck {
            if armExchange(e,to:1-i,banks:row.banks) {setStatus=e.label+" → "+next.track.title}
            else {nextSet()}
            return
        }
        if until<0.05 || !armPrinted(e,clip,to:1-i) {nextSet();return}
        setStatus=moveNames[row.style]+" → "+next.track.title
    }
}
