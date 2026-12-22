import AppKit
import AVFoundation
import UniformTypeIdentifiers

class Booth:NSView {
    var gallery:RehearsalGallery?
    var filmJob:Process?
    let requests=SongRequests()
    lazy var pad=PadHost(self)
    let records=RecordPool()
    var partyOnly=true
    var played=Set<String>() {didSet {records.filterRevision &+= 1}}
    var recentMoves=[Int]()
    var fullAuto:AutoRun?
    var autoPace=AutoPace(rawValue:UserDefaults.standard.object(forKey:"booth.autoPace") as? Int ?? 1) ?? .medium
    let pickWorker=PickWorker()
    let bankTips=BankTips()
    let splits=StemPreparation()
    var shortlist=Shortlist(),pickTicket=0,pickScroll=0
    var observedShelf = -1,observedOffset = -1,observedCount = -1
    var pairRoutine:PairRoutine?
    var audibleFor=[String:Double](),lastPlaybackCheck=0.0
    var activeTransition:Int?,hidePlayed=false
    var pitchSource=[0,0]
    var pitchLength=[1.0,1.0],pitchRun=[0,0],pitchOpen=[false,false]
    let audioWatch=AudioWatch()
    var lastPaint=0.0,lastWallPaint=0.0
    let liveUpdates=PlaybackStatus()
    var hiddenTracks=Set(decodeLocal([String].self,at:dataRoot.appendingPathComponent("hidden-tracks.json")) ?? []) {didSet {records.filterRevision &+= 1}}
    let engine=AVAudioEngine(),program=ProgramOutput()
    var decks=[Deck](),hits=[(R,()->Void)]()
    var library=[Track]() {didSet {records.filterRevision &+= 1}}
    var drag:((NSPoint)->Void)?,active=0, cross=0.0, assist=true, style=0, scroll=0
    // Keyboard focus can be on the cue deck. Remember the program separately
    // so small moves around the centre don't reverse the next transition.
    private var programOwner=0
    var programSide:Int {
        if let queued=later {return queued.from}
        if let mix=exchange {return 1-mix.to}
        if let move=auto {return 1-move.to}
        if let layer=mashup {return layer.from}
        if let sync=phaseLock {return 1-sync.to}
        if searchingLater || rendering {return programOwner}
        return audibleSide
    }
    // A cancelled live exchange can release both strips while its transport
    // still exists. Read the newly handed-over controls without the old pin.
    var audibleSide:Int {
        guard decks.count==2 else{return programOwner}
        let a=decks[0],b=decks[1],prior=programOwner
        if a.running != b.running {
            programOwner=a.running ? 0:1
        }else if let preview {
            programOwner=1-preview
        }else{
            // Same equal-power law as levels(). Compare stable gain, since
            // instant meter peaks would make ownership change on every kick.
            let angle=clamp(cross)*pi/2
            let left=a.volume*cos(angle)*(a.stems.values.max() ?? 1)
            let right=b.volume*sin(angle)*(b.stems.values.max() ?? 1)
            if right>left*1.14+0.003 {programOwner=1}
            else if left>right*1.14+0.003 {programOwner=0}
        }
        if prior != programOwner {lastRank=0}
        return programOwner
    }
    var message="", timer:Timer?, stage:NSWindow?
    var exchange:LiveExchange?
    var mashup:Mashup?
    var later:QueuedMix?
    var searchingLater=false,laterToken=0,paceRevision=0
    var scheduledMarks:[MixMark?]?
    var auto:(at:Double,len:Double,from:Double,to:Int,kind:Int)? {
        didSet {if auto==nil {scheduledMarks=nil}}
    }
    let audition=Audition()
    var generated:DeskPlan?
    var lyricSlide:LyricSlide?
    var appliedLyricClocks=[Int:LyricClock]()
    var lyricOffsets=UserDefaults.standard.dictionary(forKey:"booth.lyricOffsets") as? [String:Double] ?? [:]
    var lyricDrifts=UserDefaults.standard.dictionary(forKey:"booth.lyricDrifts") as? [String:Double] ?? [:]
    var lyricPins=UserDefaults.standard.dictionary(forKey:"booth.lyricPins") as? [String:Double] ?? [:]
    var captions=[Int:[Caption]]()
    var stagePassages=[Int:[Caption]](),romanPassages=[Int:[Caption]]()
    var romanCaptions=[Int:[Caption]](),romanWords=[Int:[Word]]()
    var romanScript=UserDefaults.standard.object(forKey:"booth.romanScript") as? Bool ?? true
    var transcripts=[Int:[Word]](),wordTimelines=[Int:WordTimeline]()
    let sampler=Sampler()
    let pitchPads=[PitchPlay(),PitchPlay()]
    let recorder=Recorder()
    var spectra=[Spectrum]()
    var masking=""
    var speechJob:Process?,processingLibrary=false
    var libraryStep:String?,libraryQueued=false
    let arrivals=ArrivalQueue()
    var jog:JogTouch?,vinylMode=[true,true],slipMode=[false,false]
    var direction=0
    var stageMix=true
    var showSet=false {didSet {search.isHidden=showSet}}
    var setPins=SetPins(){didSet {records.filterRevision &+= 1}}
    var setGenres=Set<String>(),setMinutes=60,setPage=0
    var setPace=0,savedSetPage=0
    var setArc=SetArc.open,skipPlayed=true,setVideoOnly=false
    var setPoolCache=SetPoolCache()
    var currentSetID:String?,previewSetIndex:Int?
    var savedSets=[SavedSet]()
    var setRows=[SetRow](),setStatus="Choose genres and length",setProgress=0.0
    var setTransport=SetTransport()
    var setActivity:NSObjectProtocol?
    var setIndex=0,preparingSet=false
    var performingSet=false {
        didSet {
            if performingSet && setActivity==nil {
                setActivity=ProcessInfo.processInfo.beginActivity(options:.userInitiated,reason:"Playing a prepared DJ performance")
            } else if !performingSet,let activity=setActivity {
                ProcessInfo.processInfo.endActivity(activity);setActivity=nil
            }
        }
    }
    var buildJob:DispatchWorkItem?,setTicket=0
    var setDeckReady=false
    var stageScene=0,stageTypography=0
    var stageGroup=SceneGroup(rawValue:UserDefaults.standard.object(forKey:"booth.sceneBank") as? Int ?? SceneGroup.film.rawValue) ?? .film {didSet {
        if !CommandLine.arguments.contains("--check") {UserDefaults.standard.set(stageGroup.rawValue,forKey:"booth.sceneBank")}
    }}
    var wordplay=Wordplay()
    var stageMoments=UserDefaults.standard.object(forKey:"booth.projectorMoments") as? Bool ?? true
    var stageWords=UserDefaults.standard.object(forKey:"booth.projectorLyrics") as? Bool ?? true
    var allowStageSpeech=UserDefaults.standard.bool(forKey:"booth.projectorRecognition")
    var wasRecording=false
    var manual=[ManualState(),ManualState()]
    var strips=[Strip]()
    var mixerReturn:MixerReturn?
    var deskReadyFrom:Double?
    var lyrics=[Int:[Word]](),wordIndex=[Int:[String:[Word]]](),stamps=[Int:String]()
    var lyricSources=[Int:String]()
    var sungTracks=Set<Int>()
    var lyricPreferences=UserDefaults.standard.dictionary(forKey:"booth.lyricPreferences") as? [String:String] ?? [:]
    var alignment:MatchRamp?
    var phaseLock:LivePhaseLock?
    var picks=[Pick](),lastRank=0.0,lastRead=0.0
    var chosenPair:Connection?
    weak var projector:Stage?
    weak var ledProjector:Stage?
    var ledWindow:NSWindow?
    var projectionMode=ProjectionMode.saved
    var wallProgram=WallProgram.current
    var filmFinish=FilmFinish.current
    var cleanFilm=UserDefaults.standard.object(forKey:"booth.cleanFilm") as? Bool ?? true
    var loadedCue:PickCue?
    var pressRect=R.zero,pressTime=0.0,releaseTime=0.0
    var shiftX=0.0,shiftY=0.0
    let alternatives=AlternateLibrary()
    let trials=PickTrial()
    let work=DispatchQueue(label:"local.transition",qos:.userInitiated)
    var rendering=false,listening=false,job=0,previewJob=0
    var lastHeard:Edit?
    var cueMix:PreviewMix?
    var advisor=Advisor()
    var suggested=0, rationale="", chosen=false
    var preview:Int?
    var previousEcho:Float=0
    let search=NSSearchField(frame:R(x:203,y:593,width:176,height:27))
    var expanded=false
    var libraryTop:Double {expanded ? 285:590}
    let navigator=RecordNavigator()
    var page:Int {max(1,Int((bounds.height-libraryTop-50)/20))}
    var starred=Set(UserDefaults.standard.stringArray(forKey:"booth.starred") ?? []) {didSet {records.filterRevision &+= 1}}
    var onlyStars=false
    var onlyVideo=false
    var sortColumn=0
    func expand(){
        expanded.toggle()
        if performingSet {followSetTrack()}else{setPage=0}
        search.setFrameOrigin(NSPoint(x:203,y:libraryTop+3))
        scroll=min(scroll,max(0,recordCount-page));needsDisplay=true
    }
    var lengths=[Int:Double]()
    var loading=Set<Int>()
    override var isFlipped:Bool {true}
    override var acceptsFirstResponder:Bool {true}
    var clock:Double {ProcessInfo.processInfo.systemUptime}
    init(){
        super.init(frame:R(x:0,y:0,width:1400,height:980))
        // Menu tracking has its own event loop and can consume mouseUp.
        for name in [NSMenu.didEndTrackingNotification,NSApplication.didResignActiveNotification,NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(finishPress(_:)),name:name,object:nil)
        }
        for (i,name) in ["Solar Drift","After Hours","Low Orbit","Heatwave"].enumerated(){
            library.append(Track(title:name,genre:["Melodic house","Deep house","Breakbeat","Dance"][i],bpm:[124,124,96,128][i],file:nil,index:i))
        }
        program.connect(engine,allowCueReturn:true)
        audition.roomFeed=program.roomFeed
        decks=[Deck(engine,destination:program.mix),Deck(engine,destination:program.mix)]
        sampler.connect(to:engine,destination:program.mix)
        for i in 0...1 {pitchPads[i].connect(engine,to:decks[i].deckBus,level:decks[i].stems.trim)}
        for i in 0...1 {decks[i].load(library[i],try! library[i].decode());installCues(i)}
        spectra=decks.map{Spectrum($0.buffer)}
        engine.mainMixerNode.outputVolume=0.45
        for d in decks {lengths[d.track.index]=d.duration}
        search.placeholderString="Artist, track, genre"
        search.focusRingType = .none
        search.appearance=NSAppearance(named:.darkAqua)
        search.delegate=self
        addSubview(search)
        audioWatch.observe(engine)
        audition.masterEngine=engine
        audition.onRouteLoss={ [weak self] note in
            guard let self else{return}
            if self.previewSetIndex != nil {
                self.setStatus=note;self.previewSetIndex=nil
            }
            self.cueMix=nil;self.listening=false;self.trials.clear();self.previewJob &+= 1
            self.message=note;self.needsDisplay=true
        }
        addLocalMusic();records.updateList(library);refreshSavedSets()
        let session=liveUpdates.restore()
        shortlist.restore(session.shown ?? [])
        played=Set(session.played);recentMoves=Array(session.moves.filter{moveNames.indices.contains($0)}.suffix(24))
        levels();recommend();refreshWords();rank()
    }
    required init?(coder:NSCoder){fatalError()}
    func start(){
        prepareMusic();prepareCues();records.discover(in:self)
        let pulse=Timer(timeInterval:1/40,repeats:true){[weak self] _ in self?.tick()}
        RunLoop.main.add(pulse,forMode:.common);timer=pulse
    }
    func ready()->Bool {
        if handleOutputChange() {return false}
        if !engine.isRunning {
            do {try engine.start()}catch{message="Audio device unavailable";return false}
            audioWatch.connected(engine)
        }
        return true
    }
    func levels(){
        if exchange != nil {return}
        if let a=auto,decks[a.to].edit != nil {return}
        for i in 0...1 {
            let d=decks[i]
            let distance=abs(Double(i)-cross)
            d.programGain=distance>=1 ? 0:Float(d.volume*d.stems.laneGain*cos(distance*pi/2))
        }
        syncScratchGain()
    }
    func tick(){
        gallery?.protectSound()
        if handleOutputChange() {return}
        program.checkLevel(clock)
        audioWatch.update(self)
        let lighten=audioWatch.pressure(clock)
        for d in decks where d.running && d.stems.ended {d.seek(0,play:false)}
        if wasRecording && !recorder.recording {message=recorder.status}
        wasRecording=recorder.recording
        if let j=jog,!j.vinyl,clock-j.lastTime>0.08 {
            decks[j.i].speed.rate=j.base
        }
        trackPlayback();pollSplits();records.completed.check(self);tickPitch();pad.tick();driveAlignment();driveLater();driveMashup();driveSet();driveFullAuto()
        if records.needsRescan && !deferDiscovery {records.discover(in:self)}
        if !arrivals.pending.isEmpty && clock>=arrivals.next {prepareArrivals()}
        audition.updateMonitor()
        if !listening && !audition.isPlaying {
            if previewSetIndex != nil {setStatus="Preview finished"}
            previewSetIndex=nil;cueMix=nil;trials.clear()
        }
        if !lighten && assist && !showSet {bankTips.update(self)}
        if !lighten && clock-lastRead>12 && !isBusy && !hasLater {lastRead=clock;refreshWordsAsync()}
        if (!lighten || picks.isEmpty) && clock-lastRank>1.0 && assist && !showSet && !isBusy {
            lastRank=clock;rank()
            if !hasLater && !chosen && !performingSet && !listening && !audition.isPlaying && direction==0 {
                let i=programSide
                if style==9 || verifiedBridge(decks[i],decks[1-i]) != nil {recommend()}
            }
        }
        if let mix=exchange {tickExchange(mix)}
        else if let a=auto,let e=decks[a.to].edit {
            liveRemix(e,to:a.to,from:a.from)
        }else if let a=auto,clock<a.at {
            prepareDesk(at:clock)
        }else if let a=auto {
            // The destination may have changed during the quantized wait.
            if let issue=assistIssue(to:a.to,route:.move(a.kind)){
                let volume=decks[a.to].volume
                cancel()
                decks[a.to].volume=volume;levels()
                message=issue
                return
            }
            finishMatch()
            let d=decks[a.to],out=decks[1-a.to]
            if !d.running {
                if !performingSet && (a.kind==0 || a.kind>=10) && syncDeck(a.to,assisted:true) && d.loopStart==nil {
                    let current=d.position
                    let correction=beatCorrection((current-d.grid)/d.beat,(out.position-out.grid)/out.beat)
                    let aligned=current+correction*d.beat
                    d.seek(aligned>=0 && aligned<d.duration ? aligned:current,play:true)
                } else if !performingSet,let entry=entryForMix(a.to,lead:0) {d.seek(entry,play:true)}
                else {d.toggle()}
            }
            followLivePhase()
            let progress=clamp((clock-a.at)/a.len)
            if a.kind>=10 {runDesk(progress,kind:a.kind,to:a.to,from:a.from)}
            else {
                let f=DeskMotion.fader(progress,kind:a.kind)
                if a.kind==1 {out.echo.wetDryMix=DeskMotion.echo(progress,base:previousEcho)}
                cross=a.from+(Double(a.to)-a.from)*f;levels()
            }
            if progress>=1 {
                if chosen && fullAuto==nil && !CommandLine.arguments.contains("--check") {
                    advisor.learn(out,d,style:a.kind)
                }
                out.loopStart=nil;out.seek(out.cue,play:false)
                if a.kind==1 {out.echo.wetDryMix=previousEcho}
                releaseLivePhase();active=a.to;auto=nil;restoreDesk();chosenPair=nil
                if performingSet {setArrived(setIndex+1)}else{recommend();rank()}
            }
        }
        let busy=performingSet || isBusy || jog != nil || drag != nil || clock-pressTime<0.36 || (releaseTime>0 && clock-releaseTime<0.22) ||
            pitchPads.contains{$0.lit != nil} || decks.contains{$0.running}
        if let window,window.occlusionState.contains(.visible),busy || clock-lastPaint>0.24 {
            lastPaint=clock;needsDisplay=true
        }
        if !lighten || clock-lastWallPaint>0.064 {
            lastWallPaint=clock
            if stage?.occlusionState.contains(.visible)==true {projector?.needsDisplay=true}
            if ledWindow?.occlusionState.contains(.visible)==true {ledProjector?.needsDisplay=true}
        }
    }
    func cancel(){
        stopFullAuto()
        for d in decks {d.stems.cancelHotCue()}
        clearLater()
        releaseJog()
        if mashup != nil {stopMashup();return}
        if performingSet {takeOver();return}
        releaseExchange();releaseLivePhase(cancelled:true);abortMatch();releaseRemix();if audition.monitoring==nil {stopListen()};listening=false;lastHeard=nil
        if let a=auto,a.kind==1 {decks[1-a.to].echo.wetDryMix=previousEcho}
        auto=nil;restoreDesk()
    }
    func recommend(reset:Bool=true){
        guard assist, !isBusy,!hasLater else{return}
        let i=programSide
        (suggested,rationale)=advisor.suggest(decks[i],decks[1-i])
        if reset {chosen=false;chosenPair=nil;pairRoutine=nil;generated=nil}
        let a=decks[i],b=decks[1-i]
        let close=DeckMatch(a,b).synced
        if !rationale.hasPrefix("Your") && !close {suggested=18;rationale="Tempo change • echo to downbeat"}
        if suggested==3 && !rationale.hasPrefix("Your") {
            let overlap=collision(i,1-i)
            if overlap.y>0.55 && overlap.y>overlap.z {
                suggested=14;rationale="Dense mids • clear space"
            } else {
                suggested=10;rationale="Matched tempo • trade lows"
            }
        }
        switch direction {
        case 1:suggested=close ? 16:5;rationale="Tighten the loop into the drop"
        case 2:suggested=close ? 17:18;rationale="One lead vocal at a time"
        case 3:
            let ratio=a.track.bpm*Double(a.speed.rate)/max(1,b.track.bpm*Double(b.speed.rate))
            suggested=close ? 6:MetricPivot(ratio) != nil ? 19:24;rationale="Rhythmic switch"
        case 4:suggested=close ? 3:18;rationale="Keep the pulse moving"
        default:break
        }
        if close && direction==0 && !rationale.hasPrefix("Your") && [3,10,14].contains(suggested) {
            let fit=DeckMatch(a,b)
            suggested=fit.compatible ? 3:18
            rationale=fit.compatible ? "Phrase match • bass on the downbeat":"Separate melodies • short echo"
        }
        if !chosen {pairRoutine=nil}
        if direction==0,!chosen,!b.manualCue,a.stems.ready,b.stems.ready,!a.stems.changed,!b.stems.changed,
           let routine=PairRoutine.find(a.track,b.track),attachedRoutine(routine) != nil {
            pairRoutine=routine;chosenPair=nil;suggested=routine.style;rationale=routine.detail
        }else if direction==0,!chosen,let link=verifiedBridge(a,b) {
            chosenPair=link;suggested=9;rationale="“"+link.word.uppercased()+"” • "+timeString(link.outTime)+" → "+timeString(link.inTime)
        }else if !chosen,let line=pitchSuggestion(a,b) {
            chosenPair=nil;suggested=PitchArrange.style;rationale=line.why+" "+timeString(line.hit)
        }else if suggested==9 || suggested==PitchArrange.style {
            suggested=close ? 3:18;rationale="Keep the vocals separate"
        }
        if customStems && AssistRoute.move(suggested).needsAll {
            suggested=close ? 0:1
            rationale="Live "+moveNames[suggested]+" • keeps stem settings"
            if !chosen {chosenPair=nil;pairRoutine=nil}
        }
        if direction==0,!chosen,HoliBreak.plan(a,b) != nil {
            suggested=HoliBreak.style;rationale="Holi Break • dhol into the title"
            chosenPair=nil;pairRoutine=nil
        }
        if direction==0,!chosen,TunakPivot.plan(a,b) != nil {
            suggested=19;rationale="Dhol into the chant"
            chosenPair=nil;pairRoutine=nil
        }
        if !chosen {style=suggested}
    }
    func choose(_ value:Int) {
        guard assist,allowTransportTouch() else{return}
        stopListen();listening=false;lastHeard=nil;message=""
        loadedCue=nil;generated=nil;style=value;chosen=true;chosenPair=nil;pairRoutine=nil
    }
    func launch(queuedDelay:Double?=nil,placement:DeskTiming?=nil){
        if !isBusy && !performingSet && transportHeld {message="Release cue, roll or jog before mixing";return}
        driveMixerReturn(at:.infinity)
        clearLater()
        if performingSet {takeOver();return}
        if isBusy {cancel();return}
        guard assist,preview==nil,loading.isEmpty else{return}
        let i=programSide,d=decks[i]
        guard d.running else {
            guard allowAssist(to:i,route:.move(0)),ready() else{return}
            stopListen();d.toggle();active=i;return
        }
        let next=decks[1-i],match=DeckMatch(d,next)
        if let placement,placement.kind != style || (placement.synced && !match.synced) {
            message="The beat match changed • choose a new phrase";return
        }
        if !chosen && customStems && AssistRoute.move(style).needsAll {
            style=match.synced ? 0:1
        }
        if !chosen && !match.synced && !next.running && (liveBank || style==0 || longOverlap(style)) {style=customStems ? 1:18}
        guard allowAssist(to:1-i,route:.move(style)),ready() else{return}
        stopListen()
        if renderedMove(style) {armRemix(i);return}
        let unit=d.beat*(style==0 || style>=10 ? 4:1)
        let wait=d.track.bpm==0 ? 0:(unit-(d.position-d.grid).truncatingRemainder(dividingBy:unit))/Double(d.speed.rate)
        if style==1 {previousEcho=d.echo.wetDryMix}
        let len=DeskMotion.length(style,pulse:d.beat/Double(d.speed.rate))
        let left=d.loopStart==nil ? (d.duration-d.position)/Double(d.speed.rate):999
        var delay=min(queuedDelay ?? wait,max(0,left-len))
        var move=placement
        if queuedDelay==nil,d.loopStart==nil,next.loopStart==nil,!next.running,left>len+0.2 {
            var receiver=SongSide(next)
            if DeskTiming.lead(style)>0 && match.synced {receiver.speed=match.rate}
            let words=(d.stems.values.first ?? 1)>0.02 ? transcripts[d.track.index] ?? []:[]
            let request=EditRequest(source:SongSide(d),incoming:receiver,style:style,match:match,
                entries:CueLibrary.shared.hints(next.track),wordsA:words,wordsB:transcripts[next.track.index] ?? [],
                manual:next.manualCue || abs(next.position-next.cue)>0.02)
            move=request.deskTiming()
        }
        if liveBank {strips=decks.map(Strip.init);generated=deskPlan(i,at:move)}
        let stageDesk=liveBank && !next.running
        if let move {
            guard let scheduled=armDesk(move,to:1-i,match:match) else{
                strips=[];generated=nil;return
            }
            delay=scheduled
        }else if (style==0 || liveBank) && match.synced {
            guard let scheduled=armLivePhase(to:1-i,match:match,delay:delay,room:left-len,fixed:queuedDelay != nil || delay>wait+0.01) else{
                strips=[];generated=nil;return
            }
            delay=scheduled
        }
        if phaseLock?.original==nil,next.stems.changed {
            let position=next.running ? next.position+delay*Double(next.speed.rate):
                (entryForMix(1-i,lead:0) ?? next.position)
            if !checkSelectedPart(1-i,at:position+len*Double(next.speed.rate)) {
                releaseLivePhase(cancelled:true);strips=[];generated=nil;return
            }
        }
        let now=clock
        deskReadyFrom=stageDesk ? now:nil
        auto=(now+delay,max(0.02,min(left-delay,len)),cross,1-i,style)
    }
    func toggle(_ i:Int){
        guard ready(),!loading.contains(i) else{return}
        cancel();active=i
        if preview==i {preview=nil;return}
        decks[i].toggle()
    }
    func setAssist(){
        cancel();assist.toggle();if !assist {showSet=false}
        if !assist {generated=nil}
        recommend(reset:false)
    }
    func load(_ t:Track,_ i:Int,pick:Pick?=nil,fromAuto:AutoRun?=nil){
        guard !performingSet else {message="Take over before loading";return}
        guard !hasLater else{message="Cancel Later before replacing a deck";return}
        guard !decks[i].running,!isBusy,!loading.contains(i) else {message="Pause deck "+(i==0 ? "A":"B")+" before loading";return}
        if fromAuto==nil {stopFullAuto()}
        stopListen();listening=false;lastHeard=nil
        loadedCue=nil
        let partner=decks[1-i].track.key
        clearLater();loading.insert(i);message="Loading "+t.title
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result{ () throws -> (AVAudioPCMBuffer,Double,Double,Double,Spectrum,SongParts?,[Double],PhraseMap) in
                let b=try t.decode()
                let (bpm,grid)=t.analysis.map{($0.bpm,$0.grid)} ?? (t.file==nil ? (t.bpm,0.0):beatGrid(b))
                return (b,bpm,grid,t.analysis?.opening ?? (t.file==nil ? 0:entrance(b,bpm,grid)),Spectrum(b),SongParts.prepare(t,b),Deck.overview(b),t.analysis?.phrases ?? PhraseMap(b,bpm:bpm,grid:grid))
            }
            DispatchQueue.main.async {
                self.loading.remove(i)
                if let fromAuto,self.fullAuto !== fromAuto {return}
                guard self.library.indices.contains(t.index),self.library[t.index].key==t.key,
                      !self.hiddenTracks.contains(t.key) else{
                    self.message="Track changed while loading";return
                }
                guard !self.decks[i].running,!self.performingSet,!self.isBusy else{
                    self.message="Load canceled • deck in use";return
                }
                if pick != nil && (self.decks[1-i].track.key != partner || self.programSide != 1-i) {
                    self.message="Mix changed • choose the next song again";return
                }
                switch result {
                case .success(let (b,bpm,grid,entry,spectrum,parts,overview,map)):
                    self.chosen=false;self.chosenPair=nil;self.pairRoutine=nil;self.generated=nil
                    self.resetPitch();self.spectra[i]=spectrum;self.splits.next=0
                    let info=self.library[t.index].withBPM(bpm)
                    self.library[t.index]=info
                    self.decks[i].grid=grid
                    self.manual[i]=ManualState();self.decks[i].load(info,b,parts:parts,overview:overview,measured:map)
                    if entry>0 {

                        if self.assist {self.decks[i].cue=entry;self.decks[i].seek(entry,play:false)}
                    }
                    self.installCues(i)
                    self.message=t.file==nil ? "":(bpm==0 ? "No clear beat detected • free timing":"Estimated beat grid • check by ear")
                    self.recommend();self.rank()
                    if let choice=pick,self.assist {
                        if let expected=choice.link {
                            guard let valid=self.verifiedBridge(self.decks[1-i],self.decks[i]),
                                  valid.word==expected.word,valid.outTime==expected.outTime,valid.inTime==expected.inTime else {
                                self.message="Word cue no longer fits • "+self.rationale;return
                            }
                            self.choose(9);self.chosenPair=valid
                        } else {
                            if let cue=choice.cue,cue.album != nil,
                               !cue.fits(self.decks[1-i],self.decks[i],choice.style) {
                                self.message="The custom break passed • "+self.rationale;return
                            }
                            if let special=choice.routine,self.attachedRoutine(special)==nil {
                                self.message="The custom entry passed • "+self.rationale;return
                            }
                            self.choose(choice.style);self.pairRoutine=choice.routine
                            if let special=choice.routine {self.suggested=special.style;self.rationale=special.detail}
                            if let album=choice.cue?.album {self.suggested=album.style;self.rationale=album.detail}
                        }
                        self.loadedCue=choice.cue
                        self.message=choice.why
                    }
                case .failure:self.message="Could not read "+t.title
                }
            }
        }
    }
    func add(_ record:SetPick?=nil){
        let panel=NSOpenPanel();panel.allowedContentTypes=[.audio];panel.allowsMultipleSelection=record==nil
        if let record {panel.message="Locate a playable copy of "+record.title+" by "+record.artist}
        guard panel.runModal() == .OK else{return}
        let urls=panel.urls
        message="Checking audio…"
        DispatchQueue.global(qos:.utility).async {
            let playable=urls.filter(RecordPool.readable)
            DispatchQueue.main.async {
                let before=self.library.count
                var saved=UserDefaults.standard.stringArray(forKey:"importedFiles") ?? []
                for url in playable {
                    let release=record ?? SetPick.fileMatch(url)
                    self.register(url,release?.title,release?.artist ?? "Local file",pick:release)
                    if let release,let i=self.library.firstIndex(where:{$0.file==url}) {
                        do {
                            try self.records.save(self.library[i],with:release)
                            var t=self.library[i];self.records.update(&t,assigned:release);self.library[i]=t
                        }catch{self.message="Couldn’t save file match"}
                    }
                    if !saved.contains(url.path) {saved.append(url.path)}
                }
                guard !playable.isEmpty else {self.message="No readable local audio • check file format";return}
                UserDefaults.standard.set(saved,forKey:"importedFiles")
                self.records.updateList(self.library);self.updateRequestLibrary();self.prepareCues()
                self.arrivals.queue(self.library.dropFirst(before),at:self.clock)
                if record==nil && !self.showSet {
                    self.changeRecords(.all);self.scroll=max(0,self.recordCount-self.page-4)
                }else{self.rank()}
                self.message="Imported \(playable.count) • skipped \(urls.count-playable.count)"
            }
        }
    }
    override func scrollWheel(with e:NSEvent){
        let cursor=convert(e.locationInWindow,from:nil)
        if cursor.x<0 || cursor.x>=1400 {
            navigator.scroll(self,cursor,e.scrollingDeltaY)
            return
        }
        if showSet && assist && scrollSetPanel(e) {return}
        if !showSet && assist && cursor.x>=859 && cursor.y>=libraryTop+34 {
            scrollPicks(e)
            return
        }
        if e.scrollingDeltaY != 0 {scroll=Int(clamp(Double(scroll)+(e.scrollingDeltaY>0 ? -1:1),0,Double(max(0,recordCount-page))))}
    }
    @objc func finishPress(_ note:Notification) {
        if let w=note.object as? NSWindow,w !== window {return}
        releaseFace()
    }
    func releaseFace(){
        guard releaseTime==0,pressRect != .zero else{return}
        releaseTime=clock
        needsDisplay=true
    }
    var down=NSPoint.zero,clicks=1
    override func mouseDown(with e:NSEvent){
        window?.makeFirstResponder(self)
        down=convert(e.locationInWindow,from:nil);clicks=e.clickCount
        if e.modifierFlags.contains(.option),beginLyricSlide(down,reset:clicks>=2,stretch:e.modifierFlags.contains(.shift)) {return}
        if down.x>=0 && down.x<1400 && down.y>46 && down.y<libraryTop && !loading.isEmpty && ((loading.contains(0) && down.x<700) || (loading.contains(1) && down.x>=700)) {return}
        if let h=hits.last(where:{$0.0.contains(down)}) {
            pressRect=h.0;pressTime=clock;releaseTime=0
            h.1()
            // Includes file panels and menus opened in another view.
            if NSEvent.pressedMouseButtons & 1 == 0 {releaseFace()}
            drag?(down);needsDisplay=true
        }
    }
    override func mouseDragged(with e:NSEvent){
        let point=convert(e.locationInWindow,from:nil)
        if lyricSlide != nil {moveLyricSlide(point.x)}else{drag?(point)}
        needsDisplay=true
    }
    override func mouseUp(with e:NSEvent){
        if lyricSlide != nil {finishLyricSlide();return}
        releaseFace()
        if !pad.ownsJog {releaseJog()}
        for side in manual.indices where !pad.holdsRoll(side){manualRelease(side)}
        if !pad.ownsCue {cueUp()}
        if drag != nil {recommend(reset:false)};drag=nil
    }
    override func keyDown(with e:NSEvent){
        if e.isARepeat {return}
        if e.keyCode==53,lyricSlide != nil {finishLyricSlide(cancel:true);return}
        if !pad.ownsJog {releaseJog()}
        if e.charactersIgnoringModifiers=="/"{closeSetPanel();window?.makeFirstResponder(search);return}
        let k=e.charactersIgnoringModifiers?.lowercased() ?? ""
        switch k {
        case "\t":expand()
        case "a":toggle(0)
        case "b":toggle(1)
        case " ":toggle(active)
        case "m":setAssist()
        case "s":toggleSetPanel()
        case "j":stageScene=(stageScene+1)%sceneList.count;visuals();message=sceneList[stageScene]
        case "t":stageTypography=(stageTypography+1)%typeNames.count;changeStageWords(true,recognition:allowStageSpeech);visuals();message=typeNames[stageTypography]
        case "v":changeStageWords(!stageWords,recognition:allowStageSpeech)
        case "1","2","3","4","5","6","7","8","9","0":
            let n=(Int(k)!+9)%10
            if pitchOpen[active],n<8 {playPitch(active,n);return}
            if !assist {if n<8 {sampler.trigger(n,in:self)};return}
            if n<bankRange.count {choose(bankRange.lowerBound+n)}
        case "n":selectPadBank(active,pitchOpen[active] ? 0:5)
        case "c" where pitchOpen[active]:samplePitch(active)
        case "h" where pitchOpen[active]:demoPitch(active)
        case "x":nextBank()
        case "k":choose(16)
        case "p":listen(rehearse:false)
        case "r":listen(rehearse:true)
        case "\r":if e.modifierFlags.contains(.shift) {toggleLater()} else {launch()}
        case "g":startMashup()
        case "l":if !loading.contains(active) && allowTransportTouch() && ready(){cancel();decks[active].loop()}
        case "f":setMixerKnob(active,3,decks[active].knobs[3]==0 ? -0.66:0)
        case "e":toggleFX(active)
        default:if e.keyCode==53 {sampler.stopAll();stopPitch(0);stopPitch(1);cancel();stage?.orderOut(nil);ledWindow?.orderOut(nil)}else{super.keyDown(with:e)}
        }
    }
    func pressFace(_ r:R,_ body:()->Void){
        let elapsed=clock-pressTime
        let lift=releaseTime>0 ? clock-max(pressTime+0.095,releaseTime):0
        let target=r.offsetBy(dx:shiftX,dy:shiftY)
        guard pressRect==target && lift<0.17 && elapsed<20 else{body();return}
        let depth=clamp(elapsed/0.042)*(lift<=0 ? 1:exp(-lift*21)*cos(lift*36))
        box(r,bg,3)
        NSGraphicsContext.saveGraphicsState()
        let t=NSAffineTransform()
        t.translateX(by:r.midX,yBy:r.midY+2.8*depth)
        t.scaleX(by:1-0.044*depth,yBy:1-0.086*depth)
        t.translateX(by:-r.midX,yBy:-r.midY)
        t.concat()
        body()
        if depth>0 {
            box(r,C.black.withAlphaComponent(0.26*depth),3)
            line(r.minX+2,r.minY+2,r.maxX-2,r.minY+2,C.black.withAlphaComponent(0.6*depth),2)
            line(r.minX+3,r.maxY-1,r.maxX-3,r.maxY-1,white.withAlphaComponent(0.6*depth),1.5)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    func button(_ s:String,_ r:R,_ c:C=white,_ lit:Bool=false,_ size:Double=12,_ action:@escaping ()->Void){
        pressFace(r){
        if r.width==44 {
            keycap(r,fill:color(0x454649))
            label(s,r.offsetBy(dx:0,dy:2),size,white)
            box(R(x:r.minX+6,y:r.minY+5,width:r.width-12,height:3),c,1)
        } else if r.height==44 && s != "BEAT SYNC" {
            keycap(r,fill:color(0x2d2e31))
            label(s,r,size,s=="CUE" ? gold:white)
            disc(r.minX+12,r.midY,4,bg);disc(r.minX+12,r.midY,2.8,lit ? c:border)
        } else if r.height==39 {
            keycap(r,fill:color(0x63503b));label(s,r,size,gold)
        } else if r.height==26 || r.height==22 {
            label(s,r,size,c)
        } else {
            keycap(r,fill:lit ? color(0x252628):nil)
            if lit {box(R(x:r.minX+7,y:r.midY-5,width:3,height:10),gold,1)}
            label(s,r,size,lit ? gold:white)
        }
        }
        hits.append((r,action))
    }
    override func setFrameSize(_ newSize:NSSize){
        let row=setPage*tracksPerPage
        super.setFrameSize(newSize)
        guard newSize.width>0,newSize.height>0 else{return}
        bounds=BoothLayout.canvas(newSize)
        pickScroll=max(0,min(pickScroll,picks.count-pickRowsVisible))
        setPage=(performingSet ? setIndex:row)/tracksPerPage
        needsDisplay=true
    }
    override func draw(_ dirtyRect:R){
        hits.removeAll(keepingCapacity:true)
        box(bounds,bg)
        surface(R(x:0,y:0,width:1400,height:46),color(0x393a3b),color(0x212223))
        text("RELAY",18,9,22,white,105,.left,false,.black)
        cueHeader()
        for i in 0...1 {
            let x=Double(418+i*114),d=decks[i],c=colors[i]
            if assist {
                button(i==0 ? "PFL A":"PFL B",R(x:x-2,y:8,width:43,height:30),c,audition.monitoring===d,11){[unowned self] in
                    self.cueChannel(i,canSelect:true)
                }
            }else{text(i==0 ? "A":"B",x,15,13,c,20)}
            let index=Int(max(0,d.position-d.grid)/d.beat)%4
            for j in 0...3{
                let lit=d.running && d.track.bpm>0 && j==index
                box(R(x:x+(assist ? 45:19)+Double(j)*(assist ? 8:15),y:18,width:assist ? 6:12,height:10),lit ? c:border,2)
            }
            button(d.running ? "Ⅱ":"▶",R(x:x+79,y:10,width:28,height:26),d.running ? c:muted,false,13){[unowned self] in self.toggle(i)}
        }
        if assist {
            button((direction==0 ? "MIX STYLE":intents[direction].uppercased())+" ▾",R(x:650,y:8,width:106,height:30),white,direction != 0,12){[unowned self] in self.plannerMenu()}
        }
        drawProgramLevel()
        performanceToolbar()
        for i in 0...1 {wave(i)}
        line(700,124,700,224,white,1.5)
        if !expanded {
            fxStrip(0);fxStrip(1);shifted(-44,80){deckUI(0);deckUI(1);mixer()}
        }
        shifted(expanded ? -349:-44){assistBar()}
        drawMusic()
        if bounds.minX<0 || bounds.maxX>1400 {navigator.draw(self)}
    }
    private func shifted(_ dy:Double,_ dx:Double=0,_ drawBlock:()->Void){
        let index=hits.count
        NSGraphicsContext.saveGraphicsState()
        let t=NSAffineTransform();t.translateX(by:dx,yBy:dy);t.concat();shiftX=dx;shiftY=dy
        drawBlock()
        NSGraphicsContext.restoreGraphicsState()
        shiftX=0;shiftY=0;for j in index..<hits.count {hits[j].0=hits[j].0.offsetBy(dx:dx,dy:dy)}
    }
}
