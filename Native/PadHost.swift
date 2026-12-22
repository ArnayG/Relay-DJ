import AppKit
import MultipeerConnectivity

// The Mac alone owns playback. A controller can only operate this allow-list.
final class PadHost:NSObject, MCNearbyServiceAdvertiserDelegate, MCSessionDelegate {
    weak var booth:Booth?
    weak var menuItem:NSMenuItem?
    private var advertiser:MCNearbyServiceAdvertiser?,session:MCSession?,guest:MCPeerID?
    private var prompted=false,lastSent=0.0,lastSeen=0.0
    private var sequence=0
    private var sentShelf: PadShelf?
    private var wire: PadWire?
    private var dialing=false,nextProbe=0.0
    private var commands=PadCommandOrder()
    private var heldJog:Int?,heldCue:Int?,rolls=[Int:Int]()
    var ownsJog:Bool {booth?.jog?.remote==true}
    var ownsCue:Bool {heldCue != nil && heldCue==booth?.preview}
    func holdsRoll(_ i:Int)->Bool {
        guard let pad=rolls[i],let b=booth else{return false}
        return b.manual[i].roll?.pad==pad
    }
    private let local=MCPeerID(displayName:"Relay Mac "+String(Int.random(in:1000...9999)))
    var active:Bool {advertiser != nil}
    init(_ b:Booth){booth=b}
    func toggle(){
        if active {stop();return}
        let a=MCNearbyServiceAdvertiser(peer:local,discoveryInfo:nil,serviceType:"relay-dj")
        advertiser=a;a.delegate=self;a.startAdvertisingPeer()
        booth?.message="Pair on iPad • "+local.displayName
    }
    func release(){
        guard let b=booth else{return}
        if let i=heldJog,ownsJog,b.jog?.i==i {b.releaseJog()}
        if let i=heldCue,b.preview==i {b.cueUp()}
        for i in rolls.keys where holdsRoll(i) {b.manualRelease(i)}
        heldCue=nil;heldJog=nil;rolls.removeAll()
    }
    func stop(){
        release();menuItem?.state = .off;menuItem?.title="iPad Controller"
        wire?.stop();wire=nil;dialing=false;nextProbe=0
        commands=PadCommandOrder();sentShelf=nil
        advertiser?.stopAdvertisingPeer();advertiser?.delegate=nil;advertiser=nil
        session?.delegate=nil;session?.disconnect();session=nil;guest=nil
        booth?.message="iPad disconnected • Mac controls"
    }
    func advertiser(_ a:MCNearbyServiceAdvertiser,didNotStartAdvertisingPeer error:Error){
        DispatchQueue.main.async {
            guard a===self.advertiser else{return}
            self.stop();self.booth?.message="Check Local Network access for Relay"
        }
    }
    func advertiser(_ a:MCNearbyServiceAdvertiser,didReceiveInvitationFromPeer p:MCPeerID,withContext context:Data?,invitationHandler:@escaping(Bool,MCSession?)->Void){
        DispatchQueue.main.async {
            guard a===self.advertiser,!self.prompted,self.session==nil,let window=self.booth?.window else{invitationHandler(false,nil);return}
            self.prompted=true
            let alert=NSAlert()
            alert.messageText="Connect \(p.displayName) as a DJ controller?"
            alert.informativeText="Check the name on your iPad. This device will see the loaded tracks and control playback, levels and projector visuals."
            alert.addButton(withTitle:"Decline");alert.addButton(withTitle:"Connect")
            alert.beginSheetModal(for:window){response in
                self.prompted=false
                guard response == .alertSecondButtonReturn,a===self.advertiser else{invitationHandler(false,nil);return}
                let s=MCSession(peer:self.local,securityIdentity:nil,encryptionPreference:.required)
                self.session=s;self.guest=p;s.delegate=self
                self.lastSeen=ProcessInfo.processInfo.systemUptime
                invitationHandler(true,s)
            }
        }
    }
    func session(_ s:MCSession,peer p:MCPeerID,didChange state:MCSessionState){
        DispatchQueue.main.async {
            guard self.session===s,self.guest==p else{return}
            if state == .notConnected && self.wire?.ready != true {self.stop()}
            if state == .connected {
                self.lastSeen=ProcessInfo.processInfo.systemUptime
                if self.wire?.ready != true {self.sequence=0}
                self.advertiser?.stopAdvertisingPeer()
                self.menuItem?.title="iPad Controller • Wi-Fi"
                self.booth?.message="Connected • "+p.displayName
            }
        }
    }
    func session(_ s:MCSession,didReceive data:Data,fromPeer p:MCPeerID){
        guard data.count<512 else{return}
        if let command=try? JSONDecoder().decode(PadCommand.self,from:data) {
            DispatchQueue.main.async {
                guard self.session===s,self.guest==p else{return}
                self.accept(command)
            }
        } else if let offer=try? JSONDecoder().decode(PadWireOffer.self,from:data),offer.valid {
            DispatchQueue.main.async {
                guard self.session===s,self.guest==p else{return}
                self.connectWire(offer)
            }
        }
    }
    func session(_ s:MCSession,didReceive stream:InputStream,withName name:String,fromPeer p:MCPeerID){stream.close()}
    func session(_ s:MCSession,didStartReceivingResourceWithName name:String,fromPeer p:MCPeerID,with progress:Progress){progress.cancel()}
    func session(_ s:MCSession,didFinishReceivingResourceWithName name:String,fromPeer p:MCPeerID,at url:URL?,withError error:Error?){}
    private func connectWire(_ offer:PadWireOffer) {
        guard offer.valid, let s=session, wire==nil, !dialing, let b=booth,
              b.clock>=nextProbe else { return }
        dialing=true
        nextProbe=b.clock+1.5
        DispatchQueue.global(qos:.userInitiated).async { [weak self,weak s] in
            let fd=PadUSB.connect(port:offer.port)
            DispatchQueue.main.async {
                guard let self,let s,self.session===s else {
                    if let fd { Darwin.close(fd) }
                    return
                }
                self.dialing=false
                guard let fd else { return }
                self.wire=PadWire(fd:fd,offer:offer,isPad:false,receive:{ [weak self] link,data in
                    guard let self,self.wire===link else { return }
                    if data.isEmpty {
                        self.sentShelf=nil
                        self.lastSent=0
                        self.menuItem?.title="iPad Controller • USB"
                        self.booth?.message="iPad • USB connected"
                    } else if data.count<512,let command=try? JSONDecoder().decode(PadCommand.self,from:data) {
                        self.accept(command)
                    }
                },close:{ [weak self] link in
                    guard let self,self.wire===link else { return }
                    self.dropWire()
                })
            }
        }
    }

    private func dropWire() {
        let wasReady=wire?.ready==true
        wire?.stop();wire=nil
        guard wasReady else {return}
        release()
        sentShelf=nil;lastSent=0
        guard let guest,session?.connectedPeers.contains(guest)==true else {stop();return}
        menuItem?.title="iPad Controller • Wi-Fi"
        booth?.message="iPad • wireless"
    }

    private func accept(_ command:PadCommand) {
        lastSeen=ProcessInfo.processInfo.systemUptime
        guard commands.accepts(command) else {return}
        handle(command)
        // On cable, acknowledge a tap immediately instead of waiting for
        // another 25 ms mixer tick. One frame covers a burst of fingers.
        if command.action != "heartbeat",wire?.ready==true {tick(input:true)}
    }
    func tick(input:Bool=false){
        guard let s=session,let b=booth,let p=guest else{return}
        if let wire, b.clock-wire.lastRead>1.65 {dropWire()}
        let wired=wire?.ready==true
        guard b.clock-lastSeen<(!wired && s.connectedPeers.isEmpty ? 30:3.5) else{stop();return}
        // The booth ticks at 40 Hz. Cable frames follow each pulse, without
        // doubling the redraw cost for a wireless-only user.
        guard b.clock-lastSent >= (wired ? (input ? 1.0/64:0.012):0.043),wired || s.connectedPeers.contains(p) else{return}
        lastSent=b.clock
        // A changed page gets reliable delivery. Keep all other meter and
        // fader frames small, with periodic refresh for a rejoining iPad.
        let refresh = sequence % 100 == 0
        var frame=snapshot(b,after:refresh ? nil : sentShelf)
        let pageChanged = frame.shelf != sentShelf
        sentShelf = frame.shelf
        sequence+=1
        frame.sequence=sequence
        frame.wired=wired;frame.supportsWire=true
        frame.acknowledged=commands.latest
        if wired,let wire { wire.send(frame);return }
        guard let data=try? JSONEncoder().encode(frame) else{return}
        // Keep the live meters responsive. The first frame and regular
        // refreshes also work on links that lose larger state datagrams.
        if !pageChanged && sequence%10 != 1 {
            do {try s.send(data,toPeers:[p],with:.unreliable);return}
            catch { /* Retry on the ordered channel below. */ }
        }
        do {try s.send(data,toPeers:[p],with:.reliable)}
        catch {stop()}
    }
    private func visuals(_ b:Booth)->PadVisuals {
        PadVisuals(screen:b.stage?.isVisible==true && b.stage?.isMiniaturized != true,
            scene:b.stageScene,names:b.sceneList,order:WallScenes.manualOrder,
            group:b.stageGroup.name,words:b.stageWords,recognition:b.allowStageSpeech,
            motion:typeNames.indices.contains(b.stageTypography) ? typeNames[b.stageTypography]:"Auto",roman:b.romanScript,
            projection:b.projectionMode.rawValue,ledScreen:b.ledWindow?.isVisible==true && b.ledWindow?.isMiniaturized != true,
            focus:b.filmFinish.rawValue,wall:b.wallProgram == .glass ? 0:b.wallProgram.rawValue,
            curtain:true,glass:b.wallProgram == .glass)
    }

    private func changeVisuals(_ cmd:PadCommand,_ b:Booth) {
        let current=visuals(b)
        guard let change=current.change(cmd) else{return}
        // Only the two output switches may show or hide a window. A DJ
        // can choose a treatment before connecting a screen.
        switch change {
        case .screen(let on):
            guard current.screen != on,!CommandLine.arguments.contains("--check") else{return}
            if on {
                if b.stage?.isMiniaturized==true {b.stage?.deminiaturize(nil)}
                b.visuals()
            } else {b.stage?.orderOut(nil)}
        case .ledScreen(let on):
            guard current.ledScreen != on,!CommandLine.arguments.contains("--check") else{return}
            if on {b.showLEDWindow()} else {b.ledWindow?.orderOut(nil)}
        case .projection(let id):
            guard let mode=ProjectionMode(rawValue:id) else{return}
            b.setProjectionMode(mode)
        case .focus(let id):
            if let finish=FilmFinish(rawValue:id) {b.setFilmFinish(finish)}
        case .wall(let id):
            if let look=WallProgram(rawValue:id) {b.setWallProgram(look)}
        case .scene(let id):
            if b.projectionMode == .led {b.setProjectionMode(.directed)}
            b.stageScene=id
        case .autoGroup:
            let groups=SceneGroup.allCases
            guard let index=groups.firstIndex(of:b.stageGroup) else{return}
            if b.projectionMode == .led {b.setProjectionMode(.directed)}
            b.stageGroup=groups[(index+1)%groups.count]
            b.stageScene=0
        case .words(let on): b.changeStageWords(on,recognition:b.allowStageSpeech)
        case .roman(let on): b.useRomanScript(on)
        case .motion:
            guard !typeNames.isEmpty else{return}
            b.stageTypography=(b.stageTypography+1)%typeNames.count
            if !b.stageWords {b.changeStageWords(true,recognition:b.allowStageSpeech)}
        }
        b.needsDisplay=true
        b.projector?.needsDisplay=true
        b.ledProjector?.needsDisplay=true
    }
    // Never send paths, library handles or the whole ranked candidate pool.
    // The iPad gets this same page in full even when the Mac window is short.
    private func shelf(_ b: Booth) -> PadShelf? {
        guard b.assist, b.decks.count == 2, b.mashup == nil else { return nil }
        let lead = b.programSide
        guard let source = b.decks[lead].track else { return nil }
        let ready = b.hasLivePickSource
        return PadShelf(version:b.shortlist.version,source:source.index,target:1-lead,
                        page:b.shortlist.number,count:ready ? min(12,b.picks.count) : 0,
                        back:ready && b.shortlist.back,more:ready && b.shortlist.more)
    }

    private func addSuggestions(_ state: inout PadState, _ b: Booth, after previous: PadShelf?) {
        guard let head = shelf(b) else { return }
        state.shelf = head
        state.pickLock = b.showSet ? "SET BUILDER" : b.pickLock
        if case .phones(let output)=b.trialOutput {
            state.previewOutput=output
            if b.trials.path == .phones(output) {state.trialTrack=b.trials.pick?.track.index}
        }
        if head.count == 0 {
            state.pickPrompt = b.scoringPicks ? "Checking the next phrases…" : "No fresh matches in this selection."
        }
        if state.pickLock == nil, state.canQueue == true, let cue = b.upcoming {
            state.pickArm = PadArm(track:b.decks[head.target].track.index,style:cue.style,at:cue.at)
        }
        guard previous != head else { return }
        state.suggestions = b.picks.prefix(head.count).map { pick in
            let t = pick.track
            // Bound strings by UTF-8 bytes even for imported, untrusted tags.
            func label(_ text:String, _ limit:Int) -> String {
                String(decoding:text.utf8.prefix(limit),as:UTF8.self)
                    .components(separatedBy:.newlines).joined(separator:" ")
            }
            return PadSuggestion(track:t.index,style:pick.style,title:label(t.title,120),
                artist:label(t.genre,100),bpm:t.bpm>0 ? String(format:"%.1f",t.bpm) : "—",
                key:label(t.tags?.key ?? "",14),move:label(pick.arrangementTitle ?? moveNames[pick.style],70),
                reason:label(pick.shortReason,160),
                special:pick.arrangementTitle != nil,word:pick.link != nil,at:pick.expires(beat:b.decks[1-head.target].beat))
        }
    }

    private func handleSuggestion(_ cmd:PadCommand, _ b:Booth) {
        guard let head = shelf(b), head == cmd.shelf, head.target == cmd.deck,
              !b.showSet, b.pickLock == nil, !b.decks[head.target].running else { return }
        switch cmd.action {
        case "pickPage":
            guard cmd.value == -1 || cmd.value == 1 else { return }
            b.showPage(Int(cmd.value),version:head.version)
        case "pickLoad","pickTrial":
            guard cmd.value >= 0, cmd.value < Double(head.count), cmd.value.rounded() == cmd.value else { return }
            let pick = b.picks[Int(cmd.value)],source=b.decks[1-head.target]
            guard cmd.pickTrack == pick.track.index, cmd.pickStyle == pick.style,
                  cmd.pickTime == pick.expires(beat:source.beat),
                  pick.available(at:source.position,beat:source.beat) else { return }
            // Row numbers on the Mac refer to visible rows after scrolling.
            // The absolute slot was checked above. Reuse every other load guard.
            if cmd.action=="pickLoad" {
                b.loadPick(pick.track.index,style:pick.style,version:head.version,target:head.target)
            }else{
                guard let output=cmd.previewOutput,b.trialOutput == .phones(output),
                      cmd.stopTrial==b.trials.matches(pick) else{return}
                b.auditionSuggestion(pick,version:head.version,row:nil,to:head.target,route:.phones(output))
            }
        case "pickArm":
            guard let cue = b.upcoming, b.canQueue, cmd.queueToken == b.laterToken,
                  cmd.pickTrack == b.decks[head.target].track.index, cmd.pickStyle == b.style,
                  cmd.pickTime == cue.at, cmd.value == 0 else { return }
            b.queueSuggestion(cue)
        default: return
        }
    }

    func snapshot(_ b:Booth,after previous:PadShelf? = nil)->PadState {
        var state=PadState()
        state.visuals=visuals(b)
        let rehearsal=b.cueMix?.sample(b.audition.elapsed)
        state.cross=rehearsal?.cross ?? b.cross;state.master=Double(b.audition.masterLevel)
        state.pflAvailable=b.audition.deviceName != nil
        state.phonesLevel=Double(b.audition.phonesLevel)
        state.phonesMix=b.audition.roomFeed==nil ? nil:Double(b.audition.phonesMix)
        state.fullAuto=b.fullAuto != nil
        state.autoPace=b.autoPace.rawValue
        state.assist=b.assist;state.style=b.style;state.styles=moveNames;state.busy=b.isBusy
        if b.assist {
            state.recommended=b.bankTips.starred(b,b.bankTips.visible(b,allBanks:true)).sorted()
        }
        state.message=String(b.message.prefix(64))
        let i=b.programSide
        state.layering=b.mashup != nil
        state.mashup=b.mashup?.status ?? (b.canMashup ? "Ready":nil)
        state.canQueue=b.canQueue;state.queuedMix=b.laterCountdown
        state.queueToken=b.laterToken
        addSuggestions(&state,b,after:previous)
        if let a=b.auto {
            let now=b.clock,delay=max(0,a.at-now),into=b.decks[a.to]
            let progress=into.edit.map{clamp(into.renderPosition/$0.duration)} ?? clamp((now-a.at)/a.len)
            state.timing=delay>0 ? .starts(delay):.remaining((1-progress)*a.len)
            let edit=b.exchange?.edit ?? into.edit
            let step=edit.map{AssistTiming.phase($0.step(progress),from:1-a.to)}
            let detail=delay>0 ? "Waiting for entry":step ?? ("Crossfade"+b.masking)
            state.message=AssistTiming.direction(1-a.to)+"    "+(edit?.label ?? moveNames[a.kind])+"    "+detail
        } else if let queue=b.later {
            let change=queue.kind==queue.choice ? "":"Alt. "
            state.message=AssistTiming.direction(queue.from)+"    "+change+(queue.edit?.label ?? moveNames[queue.kind])+"   •   "+queue.moveLength
            switch queue.hold {
            case .ready(let bars,_):state.timing = .ready(bars)
            case .checking:state.timing = .checking
            case .used(let bars):state.timing = .held(bars)
            case .blocked(let reason):state.timing = .blocked(reason)
            }
        } else if b.searchingLater {state.timing = .checking}
        state.launchLabel=b.performingSet || b.mashup != nil ? "TAKE OVER":b.isBusy ? "CANCEL":b.decks[i].running ? "MIX NOW":"START"
        for i in 0...1 {
            let d=b.decks[i],m=b.manual[i]
            var a=PadDeck()
            a.title=String(d.track.title.prefix(60));a.bpm=d.track.bpm*Double(d.speed.rate);a.key=d.effectiveKey
            a.position=d.position;a.duration=d.duration;a.playing=d.running;a.keyLock=d.keyLock
            a.vinyl=b.vinylMode[i];a.slip=b.slipMode[i];a.loop=d.loopLit;a.echo=Double(d.fxAmount)
            a.fxLabel=d.fx.mode.name;a.fxBeat=d.fx.label
            a.tempo=Double(d.speed.rate);a.volume=rehearsal?.level(i) ?? d.volume;a.level=d.level
            a.knobs=(0...3).map{rehearsal?.knobs(i)[$0] ?? d.knobs[$0]};a.mode=m.mode
            a.dialLabels=a.knobs.enumerated().map { index,v in
                let name=["HI","MID","LOW","FILTER"][index]
                if abs(v)<=0.025 {return name}
                if index<3 {return name+String(format:" %+.0f dB",MixerEQ.gainDB(v))}
                let hz=MixerEQ.frequency(v)
                return (v>0 ? "HP ":"LP ")+(hz>1000 ? String(format:"%.1fk",hz):String(format:"%.0f Hz",hz))
            }
            a.pfl=b.audition.monitoring===d
            a.quantized=m.quantize && d.track.bpm>0
            if d.running && d.track.bpm>0 {
                a.beatIndex=Int(max(0,d.position-d.grid)/d.beat)%4
            }
            a.dropPad=b.dropPad(i);a.landingLabel=b.landingName(i)
            a.stems=d.stems.ready ? d.stems.values:nil
            a.stemSolo=d.stems.solo
            let bank=b.pitchPads[i]
            a.pitchPart=LeadPhrase.Part.selected.rawValue
            a.pitchReference=bank.ready ? bank.shifts.firstIndex(of:0):nil
            a.pitchNames=bank.labels;a.pitchReady=bank.ready;a.pitchBusy=bank.preparing
            a.pitchKey=bank.ready ? bank.targetKey:b.decks[1-i].effectiveKey
            a.pitchBeats=b.pitchLength[i];a.pitchHint=bank.suggested;a.pitchNext=bank.preLit
            if b.pitchOpen[i] {a.mode=5}
            let pending=d.stems.pendingPad
            a.pads=(0..<8).map{j in
                switch a.mode {
                case 5:return bank.lit==j
                case 1:return false
                case 2:return a.loop && abs((d.mixLoop?.period ?? d.loopLength)-d.beat*pow(2,Double(j-2)))<0.001
                case 3:return m.roll?.pad==j
                case 4:return abs((d.loopStart ?? -1)-(j<4 ? d.pads[j]:m.extra[j-4] ?? -2))<0.001
                default:return pending.map{$0==j} ?? (j<4 || m.extra[j-4] != nil)
                }
            }
            if let score=b.printedPitch(i) {
                a.mode=5;a.pitchNames=score.part.labels;a.pitchReady=true;a.pitchBusy=false
                a.pitchReference=score.part.reference
                a.pitchPart=score.part.lead;a.pitchPrinted=true
                a.pitchKey="AUTO • "+b.decks[1-i].effectiveKey
                a.pitchHint=score.part.taps.filter{$0.at+$0.gate>score.beat}.prefix(8).map(\.pad)
                a.pitchNext=score.part.next(score.beat)
                let played=score.part.active(score.beat)
                a.pads=(0..<8).map{played==$0}
            }
            state.decks[i]=a
        }
        return state
    }
    func handle(_ cmd:PadCommand){
        let i=cmd.deck,v=cmd.value
        guard let b=booth,b.decks.indices.contains(i),v.isFinite else{return}
        if cmd.action.hasPrefix("vj") {changeVisuals(cmd,b);return}
        let d=b.decks[i]
        switch cmd.action {
        case "heartbeat":return
        case "pickPage","pickLoad","pickArm","pickTrial":handleSuggestion(cmd,b);return
        case "release":release();return
        case "master":b.audition.masterLevel=Float(clamp(v));return
        case "phonesLevel":b.audition.phonesLevel=Float(clamp(v));return
        case "phonesMix":
            guard b.audition.deviceName != nil,b.audition.roomFeed != nil else{return}
            b.audition.phonesMix=Float(clamp(v));return
        case "cross":b.setMixerCross(v);return
        case "autoPace":
            if b.assist,(0...2).contains(v),v.rounded()==v,let pace=AutoPace(rawValue:Int(v)) {
                b.changeAutoPace(pace)
            }
            return
        case "fullAuto":
            if b.assist,(b.fullAuto != nil) != (v>0) {b.toggleFullAuto()}
            return
        case "assist":if b.assist != (v>0) {b.setAssist()};return
        case "holdPhrase":
            guard b.assist,!b.performingSet,!b.isBusy,let queue=b.later,
                  case .ready(let bars,_)=queue.hold,
                  cmd.matchesHold(b.laterToken,bars:bars),let token=cmd.queueToken else{return}
            // Recheck deck identity, arrangement, remaining lead time and
            // mixer state in the exact same handler as the Mac button.
            b.holdQueuedPhrase(token);return
        case "launch":if cmd.acceptsQueue(b.laterToken) {b.launch()};return
        case "queueMix":if cmd.acceptsQueue(b.laterToken) {b.toggleLater()};return
        case "mashup":if !b.hasLater && cmd.acceptsQueue(b.laterToken) {b.startMashup()};return
        case "mashupEnd":b.endMashup(i);return
        case "takeover":b.cancel();return
        case "style":if v>=0 && v<Double(moveNames.count){b.choose(Int(v))};return
        case "cue" where v==0:if heldCue==i {if b.preview==i {b.cueUp()};heldCue=nil};return
        case "padUp":
            if let pad=rolls[i],Double(pad)==v {
                if holdsRoll(i) {b.manualRelease(i)}
                rolls[i]=nil
            }
            return
        case "jog","jogEnd":
            guard ownsJog,heldJog==i,b.jog?.i==i else{return}
            b.moveJog(NSPoint(x:90*sin(v),y: -90*cos(v)))
            if cmd.action=="jogEnd" {b.releaseJog();heldJog=nil}
            return
        default:break
        }
        guard !b.loading.contains(i) else{return}
        if (cmd.action=="pad" || cmd.action=="mode" || cmd.action.hasPrefix("pitch")),
           b.printedPitch(i) != nil {b.message="Take over to play the pads";return}
        switch cmd.action {
        case "pfl":
            b.cueChannel(i,canSelect:false)
        case "quantize":
            guard d.track.bpm>0 else{return}
            b.manual[i].quantize=v>0
            if v<=0 {d.stems.cancelHotCue()}
        case "stem" where (0...3).contains(v):b.touchStem(i,.toggle(Int(v)))
        case "stemSolo" where (0...3).contains(v):b.touchStem(i,.solo(Int(v)))
        case "stemReset":b.touchStem(i,.reset)
        case "instrumental":b.touchStem(i,.instrumental)
        case "play":b.toggle(i)
        case "cue":
            guard b.preview==nil else{return}
            b.cueDown(i)
            heldCue=b.preview==i ? i:nil
        case "sync":guard b.allowTransportTouch() else{return};b.syncDeck(i)
        case "keySync":guard b.allowTransportTouch() else{return};b.keySync(i)
        case "keyLock":guard b.allowTransportTouch() else{return};d.keyLock.toggle()
        case "vinyl":b.vinylMode[i].toggle()
        case "slip":b.slipMode[i].toggle()
        case "loop":guard b.allowTransportTouch() else{return};if b.ready(){d.loop()}
        case "mode" where (0...5).contains(v):
            b.selectPadBank(i,Int(v))
            if b.manual[i].roll==nil {rolls[i]=nil}
        case "pitchPart" where (v==0 || v==1) && b.pitchOpen[i] && b.printedPitch(i)==nil:
            b.setPitchPart(v==0 ? .keys:.bass)
        case "pitchCapture" where b.printedPitch(i)==nil:b.samplePitch(i)
        case "pitchStop":b.stopPitch(i)
        case "pitchDemo" where b.printedPitch(i)==nil:b.demoPitch(i)
        case "pitchBeats" where [0.5,1.0,2.0,4.0].contains(v):b.pitchLength[i]=v
        case "pad" where (0...7).contains(v) && b.pitchOpen[i]:b.playPitch(i,Int(v))
        case "pad" where (0...7).contains(v):
            guard b.allowTransportTouch() else{return};b.manualRelease(i);b.manualTap(i,Int(v))
            rolls[i]=b.manual[i].roll?.pad
        case "jogStart":
            guard b.jog==nil else{return}
            b.grabJog(i,at:.zero,remotePoint:NSPoint(x:0,y:-90));if b.jog?.remote==true {heldJog=i}
        case "echo":b.setMixerFX(i,v)
        case "fxNext":b.selectFX(i,mode:BeatEffect(rawValue:(d.fx.mode.rawValue+1)%BeatEffect.allCases.count)!)
        case "fxTime":b.selectFX(i,mode:d.fx.mode,division:(d.fx.division+1)%d.fx.mode.choices.count)
        case "tempo","tempoStep":
            guard b.jog?.i != i else{return}
            b.setMixerTempo(i,v,step:cmd.action=="tempoStep")
        case "volume":b.setMixerVolume(i,v)
        default:
            if let k=["high","mid","low","filter"].firstIndex(of:cmd.action) {b.setMixerKnob(i,k,v)}
        }
    }
}
extension Booth {
    @objc func toggleController(_ sender:NSMenuItem){
        pad.menuItem=sender;pad.toggle()
        sender.state=pad.active ? .on:.off
    }
}
