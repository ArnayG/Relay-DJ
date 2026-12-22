import AppKit
import AVFoundation

extension Booth {
    func pitchTargetMenu()->NSMenuItem {
        let item=NSMenuItem(title:"Pitch Play",action:nil,keyEquivalent:"")
        let menu=NSMenu(title:item.title)
        for part in LeadPhrase.Part.allCases {
            let row=menu.addItem(withTitle:part.title,action:#selector(pickPitchPart(_:)),keyEquivalent:"")
            row.representedObject=part.rawValue;row.target=self
            row.state=part == .selected ? .on:.off
        }
        item.submenu=menu
        return item
    }

    @objc private func pickPitchPart(_ item:NSMenuItem) {
        guard let key=item.representedObject as? String,let part=LeadPhrase.Part(rawValue:key) else{return}
        setPitchPart(part)
    }

    func setPitchPart(_ part:LeadPhrase.Part) {
        guard part != .selected else{return}
        LeadPhrase.Part.selected=part
        if let menu=NSApp.mainMenu?.item(withTitle:"Performance")?.submenu?.item(withTitle:"Pitch Play")?.submenu {
            for row in menu.items {row.state=(row.representedObject as? String)==part.rawValue ? .on:.off}
        }
        if lastHeard?.kind==PitchArrange.style {lastHeard=nil}
        for i in 0...1 where pitchOpen[i] {
            stopPitch(i);pitchPads[i].checkAfter=0
            refreshPitch(i)
        }
        pickWorker.invalidate()
        if !chosen && !decks.isEmpty && loading.isEmpty && !performingSet {recommend(reset:false)}
        message="Pitch Play • "+part.title+(isBusy || hasLater ? " for the next mix":"")
        needsDisplay=true
    }

    func selectPadBank(_ side:Int,_ mode:Int){
        guard decks.indices.contains(side),(0...5).contains(mode) else{return}
        decks[side].stems.cancelHotCue()
        active=side;manualRelease(side)
        pitchOpen[side]=mode==5;manual[side].mode=mode
        if mode==5 {
            pitchPads[side].checkAfter=0
            message="C to capture • 1–8 to play • gold shows the next beat • H for demo"
        }else{stopPitch(side)}
        needsDisplay=true
    }
    func stopPitch(_ side:Int) {
        let bank=pitchPads[side]
        if bank.privateTicket==previewJob {stopListen()}
        bank.privateTicket=nil
        pitchRun[side] &+= 1;bank.stop()
    }
    private func refreshPitch(_ i:Int) {
        let bank=pitchPads[i]
        guard bank.ready,!bank.preparing,loading.isEmpty,preview==nil else{return}
        bank.checkAfter=clock+0.18
        bank.update(pitchPlan(i)) { [weak self] in
            guard let self else{return}
            if self.pitchOpen[i] {self.refreshPitch(i)}
            self.needsDisplay=true
        }
    }

    /// Called with the booth's regular display tick so the iPad receives
    /// the advance light even if the Mac panel is covered or collapsed.
    func tickPitch(){
        guard pitchOpen[0] || pitchOpen[1] else{return}
        let now=clock
        for i in 0...1 where pitchOpen[i] {
            let bank=pitchPads[i]
            guard bank.ready else{continue}
            if bank.privateTicket != nil && (bank.privateTicket != previewJob || (!listening && !audition.isPlaying)) {
                bank.privateTicket=nil
            }
            let marker=auto?.at ?? later?.start ?? mashup?.anchor
            if now>=bank.checkAfter || bank.transportMarker != marker {
                bank.transportMarker=marker;refreshPitch(i)
            }
            let before=bank.preLit
            let lead=decks[programSide]
            var phase:Double?
            if lead.running && lead.track.bpm>0 {
                phase=(lead.heardPosition-lead.grid)/lead.beat
                if let q=later,q.from==i {
                    let offset=q.edit.map{e in
                        let bars=liveExchange(e.kind) ? e.beats/2:e.beats
                        return e.start+bars*e.a.beat
                    } ?? q.start
                    phase=(lead.heardPosition-offset)/lead.beat
                } else if let run=auto,run.to==1-i {
                    if let e=exchange?.edit ?? decks[run.to].edit {
                        let beats=liveExchange(e.kind) ? e.beats/2:e.beats
                        phase=(now-run.at)/(e.a.beat/e.a.speed)-beats
                    } else {phase=(now-run.at)*Double(lead.speed.rate)/lead.beat}
                }
            }
            bank.updateGuide(now:now,phase:phase)
            if before != bank.preLit {needsDisplay=true}
        }
    }
    func resetPitch(){
        for i in 0...1 {
            stopPitch(i);pitchPads[i].clear()
        }
    }
    func samplePitch(_ side:Int){
        guard loading.isEmpty,preview==nil else{return}
        let source=decks[side],target=decks[1-side],length=pitchLength[side]
        let position=source.heardPosition
        let start:Double
        if let loop=source.loopStart {start=loop}
        else if let passage=source.mixLoop,source.loopLit {start=passage.point}
        else if source.running && manual[side].quantize && source.track.bpm>0 {
            // Sample from the last beat edge, never from the middle of an attack.
            start=max(0,source.grid+floor((position-source.grid)/source.beat)*source.beat)
        }else{start=position}
        active=side;stopPitch(side)
        let vocal:Bool?=pitchSource[side]==0 ? nil:pitchSource[side]==1
        message="Pitch Play • measuring the backing in "+target.track.title
        pitchPads[side].capture(source,target:target,plan:pitchPlan(side),at:start,beats:length,vocal:vocal){ [weak self] status in
            self?.refreshPitch(side)
            self?.message=status;self?.needsDisplay=true
        }
    }
    func playPitch(_ side:Int,_ pad:Int) {
        guard decks.indices.contains(side),(0..<8).contains(pad) else{return}
        guard printedPitch(side)==nil else{message="Take over to play the pads";return}
        let bank=pitchPads[side]
        guard bank.ready else{message=bank.preparing ? "Preparing pads…":"Press Capture on a vocal or melody";return}
        guard ready() else{return}
        stopPitch(side);active=side
        bank.trigger(pad);needsDisplay=true
    }
    func demoPitch(_ side:Int,headphones:Bool=false) {
        let bank=pitchPads[side]
        if headphones,bank.privateTicket==previewJob {stopPitch(side);return}
        refreshPitch(side)
        guard !bank.preparing else{message="Checking the incoming notes…";return}
        guard bank.ready,!bank.suggested.isEmpty else{
            message=bank.ready ? LeadPhrase.Part.selected.missing:"Capture a clip first";return
        }
        let program=decks[programSide],clockDeck=program.running ? program:decks[1-side]
        let beat=clockDeck.beat/Double(clockDeck.speed.effectiveRate)
        guard beat.isFinite,(0.10...4).contains(beat) else{return}
        if headphones {
            guard !isBusy,!performingSet,!listening else{message="Finish the current preview or mix first";return}
            if audition.deviceName==nil {audition.selectOutput()}
            guard audition.deviceName != nil else {message="Choose a separate headphone output first";return}
            stopPitch(side);stopListen();active=side
            let ticket=previewJob
            bank.privateTicket=ticket;listening=true
            let hit=bank.landing
            bank.preview(beat:beat,output:false) { [weak self] clip,_ in
                guard let self,self.previewJob==ticket,bank.privateTicket==ticket else{return}
                self.listening=false
                guard let clip,!self.isBusy,!self.performingSet,bank.landing==hit else {
                    bank.privateTicket=nil;return
                }
                do {
                    try self.audition.play(clip,rehearsalOnMain:false)
                    bank.beginGuide(at:self.clock,beat:beat)
                    self.message="Pitch Play • headphones only"
                }catch{bank.privateTicket=nil;self.message=error.localizedDescription}
            }
            return
        }
        guard ready() else{return}
        stopPitch(side);active=side
        let ticket=pitchRun[side],landing=bank.landing
        bank.preview(beat:beat,output:true) { [weak self] _,demo in
            guard let self,self.pitchRun[side]==ticket,bank.landing==landing else{return}
            guard let demo else{self.message="Capture a clean, steady note for the demo";return}
            let current=clockDeck.beat/Double(clockDeck.speed.effectiveRate)
            guard abs(current-beat)<0.001 else {self.message="Tempo changed • press Demo again";return}
            let phase=(clockDeck.heardPosition-clockDeck.grid)/clockDeck.beat
            let delay=clockDeck.running ? (4*ceil((phase+0.19)/4)-phase)*beat:0.105
            bank.startDemo(demo,delay:delay,now:self.clock,beat:beat)
            self.message="Pitch Play • "+String(Int(bank.span))+" beats on "+(side==0 ? "A":"B")
        }
    }
    func drawPitch(_ i:Int,_ side:Double){
        let bank=pitchPads[i],c=colors[i],goal=decks[1-i].effectiveKey
        func cap(_ name:String,_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ lit:Bool=false,_ action:@escaping ()->Void){
            let r=R(x:side+x,y:y,width:w,height:h)
            pressFace(r){
                keycap(r,fill:lit ? color(0x232629):color(0x414244))
                label(name,r,11,lit ? gold:white)
            }
            hits.append((r,action))
        }
        cap("‹ PADS",0,278,53,24){[unowned self] in self.selectPadBank(i,0)}
        let part=LeadPhrase.Part.selected
        cap(part.toggle+"  ›",56,278,72,24,true){[unowned self] in
            self.setPitchPart(part == .keys ? .bass:.keys)
        }
        text("→ "+(bank.ready ? bank.targetKey:goal),side+130,283,12,c,65,.right)
        let duration=pitchLength[i]
        cap(bank.preparing ? "WAIT":"CAPTURE",0,306,71,27,bank.preparing){[unowned self] in self.samplePitch(i)}
        cap(duration==0.5 ? "½ BEAT":String(Int(duration))+" BEAT"+(duration==1 ? "":"S"),74,306,65,27){[unowned self] in
            self.pitchLength[i]=duration==4 ? 0.5:duration*2
            if bank.ready {self.message="Press Capture to change the sample"}
        }
        cap(["AUTO","VOX","MIX"][pitchSource[i]],142,306,53,27,bank.isolated){[unowned self] in
            self.pitchSource[i]=(self.pitchSource[i]+1)%3
            self.message="Sample "+["one instrumental hit","only the vocal","the full mix"][self.pitchSource[i]]
        }
        for j in 0..<8 {
            let x=side+Double(j%4)*49.5,y=338+Double(j/4)*42
            let r=R(x:x,y:y,width:46,height:39)
            let live=bank.lit==j,next=bank.preLit==j
            pressFace(r) {
                keycap(r,fill:live ? c:color(next ? 0x594328:bank.ready ? 0x33373a:0x28292b))
                let ink=live ? bg:next ? gold:bank.ready ? white:muted
                box(R(x:x+5,y:y+3,width:36,height:next ? 3:2),next ? gold:live ? white:bank.ready ? c:border)
                text(String(j+1),x+4,y+7,10,live ? bg:next ? gold:muted,10)
                text(bank.ready ? bank.labels[j]:"–",x+5,y+9,14,ink,38,.center)
                let original=bank.ready && bank.shifts[j]==0
                let label=original ? "CUE":String(format:"%+d",bank.shifts[j])
                text(bank.ready ? label:"",x,y+25,10,live ? bg:original ? white:muted,46,.center,true)
            }
            hits.append((r,{[unowned self] in self.playPitch(i,j)}))
        }
        let guide=bank.suggested.prefix(8).map{String($0+1)}.joined(separator:"  ")
        let hint=bank.preparing ? "Preparing 8 notes…":!bank.ready ? "C   Capture here":guide.isEmpty ? "Play keys 1 – 8":"♪  "+guide
        text(hint,side,424,12,bank.ready ? c:muted,194,.center,true)
        cap("DEMO",0,445,44,27){[unowned self] in self.demoPitch(i)}
        cap("PFL",47,445,32,27,bank.privateTicket==previewJob){[unowned self] in self.demoPitch(i,headphones:true)}
        cap("STOP",82,445,40,27){[unowned self] in self.stopPitch(i)}
        if assist {
            cap(performingSet || isBusy ? "TAKE OVER":"MIX  ↵",125,445,70,27,true){[unowned self] in self.launch()}
        }else{
            cap("CLEAR",125,445,70,27){[unowned self] in self.stopPitch(i);bank.clear()}
        }
        let whereAt=bank.clipStart.map{timeString($0)} ?? "—"
        let destination=bank.landing.map{timeString($0.at)} ?? "—"
        let prompt=(i==0 ? "A ":"B ")+bank.sourceName+" "+whereAt+(i==0 ? " → B ":" → A ")+destination
        text(bank.ready ? prompt+(i==active ? "   1–8":""):"Cue a short note or lyric",side,478,11,muted,195,.center)
    }
    func pitchHit(_ point:NSPoint)->Bool {
        guard !expanded,point.y>=232,point.y<458 else{return false}
        return pitchOpen[0] && (94...294).contains(point.x) || pitchOpen[1] && (1108...1307).contains(point.x)
    }
}

extension Booth {
    /// Only consult the same measured hooks as the crate. Learned style
    /// preferences can never override a missing sample, an unsafe overlap
    /// or a manually set cue.
    func pitchSuggestion(_ a:Deck,_ b:Deck)->PitchArrange? {
        guard direction==0 || direction==3,a.loopStart==nil,b.loopStart==nil,
              !customStems,!b.running,!b.manualCue,abs(b.position-b.cue)<0.02,
              !recentMoves.suffix(4).contains(PitchArrange.style),
              !rationale.hasPrefix("Your") || suggested==PitchArrange.style else{return nil}
        let fit=DeckMatch(a,b)
        guard fit.synced,fit.compatible else{return nil}
        let first=SongSide(a),target=SongSide(b)
        guard let e=Edit(first,target,kind:PitchArrange.style),e.bars>=4,
              PitchArrange.ready(first,exit:e.start+16*first.beat) else{return nil}
        let entry=entryForMix(1-programSide,lead:0) ?? e.hit
        let cues=PitchArrange.source(first,start:e.start,part:target.pitchPart,from:first.cents,to:Double(fit.shift)*100)
        guard let line=PitchArrange.choose(target,cues:cues,preferred:entry,hints:CueLibrary.shared.hints(b.track),
                                           words:transcripts[b.track.index] ?? [],
                                           limit:min(target.length*0.60,target.length-35)),
              direction==3 || suggested==PitchArrange.style || line.bar.quality>=0.61 else{return nil}
        return line
    }

    struct PrintedPitch {
        let part:PitchPerformance,beat:Double,beats:Double
    }
    func printedPitch(_ i:Int)->PrintedPitch? {
        guard let move=auto,move.kind==PitchArrange.style,move.to==1-i,
              let e=decks[move.to].edit,let part=e.pitchPerformance else{return nil}
        let t=decks[move.to].renderPosition
        guard t>0 else{return nil}
        return PrintedPitch(part:part,beat:t/e.unit,beats:e.beats)
    }

    /// A temporary readout. Manual pad captures and the selected bank stay
    /// untouched, including after a DJ cancels in the middle of a note.
    func drawPrintedPitch(_ score:PrintedPitch,_ i:Int,_ side:Double,proof:Bool=false) {
        let c=colors[i],part=score.part,t=score.beat,span=score.beats
        let current=part.active(t),upcoming=part.next(t)
        text("PITCH PLAY",side,282,13,white,95)
        let key=proof ? "A  →  B":"AUTO   → "+decks[1-i].effectiveKey
        text(key,side+95,282,12,c,99,.right)
        let source=part.singleCue ? (i==0 ? "A ":"B ")+part.sample+" · "+(part.page ?? "").uppercased():part.sample
        text(source+" / "+(part.lead.map{String(part.taps.count)+" hits · "+$0} ?? "Saved pattern"),side,305,12,muted,194)
        for j in 0..<8 {
            let x=side+Double(j%4)*49.5,y=326+Double(j/4)*40
            let r=R(x:x,y:y,width:46,height:36),on=current==j,next=upcoming==j
            keycap(r,fill:on ? c:color(next ? 0x594328:0x33373a))
            box(R(x:x+5,y:y+3,width:36,height:next ? 3:2),next ? gold:on ? white:c)
            text(String(j+1),x+4,y+7,10,on ? bg:next ? gold:muted,10)
            if part.reference==j {text("CUE",x+17,y+6,9,on ? bg:white,26,.right,true)}
            text(part.labels[j],x+2,y+15,14,on ? bg:next ? gold:white,42,.center,true)
        }
        let top=410.0
        box(R(x:side,y:top,width:194,height:34),bg)
        for k in 0..<Int(span) {
            let x=side+194*Double(k)/span
            line(x,top,x,top+(k%4==0 ? 34:4),border)
        }
        for tap in part.taps {
            let x=side+194*tap.at/span,y=top+29-Double(tap.pad)*3.7
            let lit=t>=tap.at && t<tap.at+tap.gate
            box(R(x:x,y:y,width:max(2,tap.gate*194/span),height:3),lit ? white:t>tap.at ? c:muted)
        }
        let head=side+194*clamp(t/span)
        line(head,top,head,top+34,gold)
        let status=part.section(at:t,beats:span)
        if proof {
            let figure=part.lead=="bass" ? "BASSLINE":part.lead=="riff" ? "SYNTH RIFF":"HOOK"
            let name=status=="HOOK" ? "B   /   "+figure:status=="PADS" ? "A   /   PAD SOLO":
                status=="LANDING" ? "B   /   FULL RECORD":status=="DRUMS" ? "B   /   DRUMS":"A   /   CAPTURE"
            text(name,side,455,12,status=="PADS" ? gold:status=="HOOK" || status=="LANDING" ? red:c,194)
            return
        }
        text(status=="PADS" ? "PAD SOLO":status,side,460,12,c,94)
        button("TAKE OVER",R(x:side+98,y:454,width:96,height:28),gold,false,11){[unowned self] in self.launch()}
    }
}
