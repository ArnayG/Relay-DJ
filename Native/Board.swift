import AppKit
extension Booth {
    func wave(_ i:Int){
        let x=Double(i)*700,d=decks[i],c=colors[i],t=d.track!,p=d.heardPosition
        box(R(x:x+1,y:48,width:698,height:74),consoleColor)
        box(R(x:x+14,y:58,width:35,height:35),c,1)
        label(i==0 ? "A":"B",R(x:x+14,y:58,width:35,height:35),20,bg)
        text(loading.contains(i) ? "Analyzing…":t.title,x+62,53,21,white,275)
        button("KEY LOCK",R(x:x+442,y:56,width:84,height:31),c,d.keyLock,11){[unowned self] in
            guard self.allowTransportTouch() else{return};d.keyLock.toggle()
        }
        text(t.genre,x+62,79,12,muted,137)
        let keyText=d.speed.shift==0 ? "SYNC "+d.effectiveKey:String(format:"%@  %+d",d.effectiveKey,d.speed.shift)
        button(keyText,R(x:x+345,y:56,width:90,height:23),c,d.speed.shift != 0,11){[unowned self] in
            guard self.allowTransportTouch() else{return};self.keySync(i,reset:self.clicks==2)
        }
        if t.file != nil {
            let source=lyricSources[t.index] ?? "OFF"
            text("LYRICS  "+source+" ▾",x+204,79,11,white,100,.right)
            hits.append((R(x:x+204,y:76,width:100,height:20),{[unowned self] in self.lyricMenu(i)}))
        }
        text(String(format:"AUTO GAIN  %+.1f dB",d.buffer.trackGainDB),x+309,79,12,muted,122,.right,true)
        let tempo=t.bpm>0 ? String(format:"%.1f",t.bpm*Double(d.speed.rate)):"—"
        let original=t.bpm>0 ? String(format:t.file==nil ? "NATIVE  %.1f BPM":"NATIVE  ~%.1f BPM",t.bpm):"NO BEAT GRID"
        text(tempo,x+531,47,29,c,108,.right,true)
        text("BPM",x+645,58,16,c,41,.left,true)
        text(original,x+534,78,12,muted,143,.right,true)
        let overview=R(x:x+14,y:97,width:670,height:23)
        box(overview,bg)
        // Batch the tiny overview bars into two draw calls.
        if let ctx=NSGraphicsContext.current?.cgContext {
            var bars=[R]();bars.reserveCapacity(670)
            let split=Int(clamp(p/d.duration)*670)
            for j in 0..<670 {
                let h=d.peaks[j*d.peaks.count/670]*10
                bars.append(R(x:x+14+Double(j),y:108-h,width:1,height:1+2*h))
            }
            ctx.setFillColor(muted.cgColor);ctx.fill(Array(bars.prefix(split)))
            ctx.setFillColor(c.cgColor);ctx.fill(Array(bars.dropFirst(split)))
        }
        for j in 0..<8 {
            guard let at=(j<4 ? d.pads[j]:manual[i].extra[j-4]) else {continue}
            let sx=x+14+670*at/d.duration,drop=dropPad(i)==j
            line(sx,97,sx,120,drop ? gold:white,drop ? 2:1)
            box(R(x:sx,y:97,width:drop ? 35:11,height:12),drop ? gold:white)
            text(drop ? landingName(i):String(j+1),sx+1,97,10,bg,drop ? 34:10,.center)
        }
        let marker=x+14+670*p/d.duration
        line(marker,97,marker,120,white,2)
        hits.append((overview,{[unowned self] in
            if d.running && !NSEvent.modifierFlags.contains(.shift) {
                self.message="Playing • Shift-click to seek";return
            }
            guard self.allowTransportTouch() else{return}
            self.cancel();d.loopStart=nil;d.seek((self.down.x-x-14)/670*d.duration,play:d.running);self.active=i
        }))
        let mark=mixMark(i)
        if let alt=d.alternate,mark==nil,CueLibrary.shared.correctedDrop(t) != alt.at {
            let at=x+14+670*alt.at/d.duration
            let flag=R(x:clamp(at-10,x+14,x+658),y:109,width:25,height:11)
            line(at,97,at,120,mint,1.5)
            box(flag,mint);text("ALT",flag.minX,108,10,bg,25,.center,true)
            hits.append((flag,{[unowned self] in
                guard self.decks[i].alternate==alt else{return}
                let menu=NSMenu(title:"Alternate entry")
                self.appendAlternates(menu,i)
                if menu.items.first?.isSeparatorItem==true {menu.removeItem(at:0)}
                menu.popUp(positioning:nil,at:NSPoint(x:flag.minX,y:flag.maxY),in:self)
            }))
        }
        if let mark,d.duration>0 {
            func point(_ time:Double)->Double {x+14+670*clamp(time/d.duration)}
            let at=point(mark.start),end=point(mark.stop),accent=point(mark.accent)
            let ink=mark.armed ? gold:mint
            if end-at>2 {
                box(R(x:at,y:97,width:end-at,height:23),ink.withAlphaComponent(0.16))
                line(at,119,end,119,ink,2)
                line(end,112,end,120,ink)
                if accent-at>3 && end-accent>3 {line(accent,98,accent,106,white,1.5)}
            }
            line(at,97,at,120,ink,1.5)
            // Keep the overlap and first transient visible to the right.
            let edge=at>=x+48 ? at-33:at+2
            box(R(x:edge,y:108,width:31,height:12),mark.armed ? ink:bg,0,mark.armed ? nil:ink)
            text(mark.label,edge,108,10,mark.armed ? bg:ink,31,.center)
        }
        drawBeatDisplay(i,at:p,mark:mark)
    }
    func deckUI(_ i:Int){
        let x=Double(i)*784,d=decks[i],c=colors[i],p=d.position
        surface(R(x:x,y:271,width:456,height:303),color(0x3a3b3d),color(0x2d2e30))
        let cx=x+(i==0 ? 332:124),cy=393.0
        let side=x+(i==0 ? 16:246)
        platter.draw(in:R(x:cx-111,y:cy-111,width:222,height:222),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        arc(cx,cy,85,-90,270,border,2)
        arc(cx,cy,85,-90,-90+360*p/d.duration,c,2)
        let angle=p*pi/0.9
        line(cx+61*sin(angle),cy-61*cos(angle),cx+82*sin(angle),cy-82*cos(angle),c,4)

        recordLabel(cx,cy,i,p,d.duration,d.running)
        hits.append((R(x:cx-111,y:cy-111,width:222,height:222),{[unowned self] in
            self.grabJog(i,at:NSPoint(x:cx+80,y:cy-44))
        }))
        button(vinylMode[i] ? "VINYL":"CD",R(x:cx-115,y:cy+89,width:58,height:25),c,vinylMode[i],11){[unowned self] in
            self.vinylMode[i].toggle()
            self.message=self.vinylMode[i] ? "Vinyl • drag to scratch":"CD • drag to nudge tempo"
        }
        button("SLIP",R(x:cx+57,y:cy+89,width:57,height:25),c,slipMode[i],11){[unowned self] in
            self.slipMode[i].toggle()
            self.message=self.slipMode[i] ? "Slip • clock runs under scratch":"Slip off"
        }
        if let score=printedPitch(i) {drawPrintedPitch(score,i,side)}
        else if pitchOpen[i] {drawPitch(i,side)} else if !assist {manualPads(i,side)} else {
        text("CUES",side,289,11,muted,34)
        button("PITCH PLAY",R(x:side+35,y:280,width:84,height:27),c,false,11){[unowned self] in self.selectPadBank(i,5)}
        button("K  SWAP",R(x:side+122,y:280,width:72,height:27),c,style==16,11){[unowned self] in self.choose(16)}
        for j in 0..<8 {
            let at=j<4 ? d.pads[j]:(manual[i].extra[j-4] ?? 0)
            let r=R(x:side+Double(j%4)*49.5,y:311+Double(j/4)*36,width:44,height:33)
            button(dropPad(i)==j ? landingName(i):String(j+1),r,dropPad(i)==j ? gold:c,true,dropPad(i)==j ? 11:15){[unowned self] in
                if NSEvent.modifierFlags.contains(.shift){self.savePad(i,j,d.position);return}
                guard self.allowTransportTouch(),self.ready() else{return}
                self.cancel();self.active=i;d.loopStart=nil;d.seek(at,play:true)
            }
        }
        let loopName=d.mixLoop.map{"↻  \(Int(($0.period/d.beat).rounded())) BEATS"} ?? (d.track.bpm>0 ? "↻  4 BEATS":"↻  2 SEC")
        button(loopName,R(x:side,y:385,width:94,height:28),c,d.loopLit){[unowned self] in
            guard self.allowTransportTouch(),self.ready() else{return};self.active=i;self.cancel();d.loop()
        }
        button(d.fx.mode.name,R(x:side+100,y:385,width:94,height:28),c,d.fxAmount>0){[unowned self] in
            self.toggleFX(i)
        }
        text("TEMPO",side,428,11,muted)
        text(String(format:"%+.1f%%",(d.speed.rate-1)*100),side+96,424,15,c,98,.right,true)
        line(side,462,side+194,462,bg,7)
        for n in 0...16 {
            let a=side+Double(n)*194/16
            line(a,469,a,n%4==0 ? 479:474,n==8 ? white:muted)
        }
        let tx=side+97+(Double(d.speed.rate)-1)*485
        fader(tx,462,vertical:false)
        hits.append((R(x:side-5,y:443,width:205,height:40),{[unowned self] in
            guard self.allowTransportTouch() else{return}
            let reset=self.clicks==2
            self.drag={ [unowned self] p in self.setMixerTempo(i,reset ? 1:1+(p.x-side-177)/485)}
        }))
        }
        stemStrip(i,x)
        button("CUE",R(x:x+12,y:538,width:96,height:31),gold,true,15){[unowned self] in
            self.cueDown(i)
        }
        button(d.running ? "Ⅱ   PAUSE":"▶   PLAY",R(x:x+114,y:538,width:161,height:31),c,true,16){[unowned self] in self.toggle(i)}
        button("BEAT SYNC",R(x:x+281,y:538,width:163,height:31),white,false,13){[unowned self] in
            guard self.allowTransportTouch() else{return}
            self.cancel();self.syncDeck(i)
        }
    }
    func mixer(){
        let view=cueMix?.sample(audition.elapsed)
        box(R(x:458,y:271,width:324,height:303),color(0x252628))
        for i in 0...1 {
            let d=decks[i],c=colors[i],cx=i==0 ? 503.0:737
            for j in 0...3 {
                let y=303+Double(j)*55,v=view?.knobs(i)[j] ?? d.knobs[j]
                let lit=abs(v)>0.025
                dial(cx,y,v,c)
                var name=["HI","MID","LOW","FILTER"][j]
                if lit {
                    if j<3 {name+=String(format:" %+.0f",MixerEQ.gainDB(v))}
                    else{
                        let hz=MixerEQ.frequency(v)
                        name=(v>0 ? "HP ":"LP ")+(hz>1000 ? String(format:"%.1fk",hz/1000):String(format:"%.0f",hz))
                    }
                }
                text(name,cx-30,y+19,10,lit ? c:muted,60,.center)
                hits.append((R(x:cx-22,y:y-21,width:44,height:46),{[unowned self] in
                    let origin=self.down.y,reset=self.clicks==2,v=d.knobs[j]
                    self.drag={ [unowned self] p in self.setMixerKnob(i,j,reset ? 0:v+Double(origin-p.y)/80)}
                }))
            }
            let fx=i==0 ? 560.0:680
            text(i==0 ? "A":"B",fx-15,285,14,c,30,.center)
            line(fx,314,fx,489,bg,9)
            for n in 0...20{
                let y=314+Double(n)*8.75
                line(fx-15,y,fx-9,y,muted);line(fx+9,y,fx+15,y,muted)
                let lit=d.level>pow(10,Double(-n)*0.08)
                let bar=n<2 ? red:n<5 ? gold:mint
                box(R(x:i==0 ? 595:634,y:y,width:10,height:6),lit ? bar:bar.withAlphaComponent(0.14))
                if i==0 && n%5==0 {text(String(3-n*2),606,y-3,9,muted,27,.center,true)}
            }
            let fy=489-(view?.level(i) ?? d.volume)*175
            fader(fx,fy,vertical:true)
            hits.append((R(x:fx-21,y:303,width:42,height:199),{[unowned self] in
                self.drag={ [unowned self] p in self.setMixerVolume(i,self.clicks==2 ? 0.85:Double(445-p.y)/175)}
            }))
        }
        text("A",477,534,14,blue);text("B",752,534,14,red)
        for k in 0...20 {let x=508+Double(k)*11.2;line(x,523,x,k%5==0 ? 532:528,muted)}
        line(508,543,732,543,bg,10)
        let x=508+224*(view?.cross ?? cross)
        fader(x,543,vertical:false)
        hits.append((R(x:495,y:520,width:250,height:46),{[unowned self] in
            self.drag={ [unowned self] p in self.setMixerCross(self.clicks==2 ? 0.5:Double(p.x-588)/224)}
        }))
    }
    func assistBar(){
        box(R(x:0,y:576,width:1400,height:57),consoleColor)
        if assist {
            let count=bankRange.count
            let tips=bankTips.visible(self)
            let starred=bankTips.starred(self,tips)
            for (j,i) in bankRange.enumerated() {
                let w=777.0/Double(count),x=9+Double(j)*w
                let key=pitchOpen[active] && j<8 ? "":String((j+1)%10)+"  "
                button(key+moveNames[i].uppercased(),R(x:x,y:587,width:w-4,height:35),white,i==style,count>=9 ? 10:11){[unowned self] in self.choose(i)}
                if starred.contains(i) {
                    // A separate lamp stays visible on an amber selected key.
                    let center=x+(w-4)*0.5
                    box(R(x:center-25,y:622,width:18,height:2),mint,1)
                    box(R(x:center+7,y:622,width:18,height:2),mint,1)
                    label("★",R(x:center-8,y:614,width:16,height:16),13,mint)
                }
            }
            let lead=programSide,d=decks[lead]
            let left=794.0,width=210.0
            func status(_ title:String,_ detail:String,_ ink:C=white) {
                text(title,left,585,13,ink,width)
                text(detail,left,605,12,muted,width)
            }
            func progress(_ title:String,_ fraction:Double,_ ink:C) {
                text(title,left,586,13,white,width)
                box(R(x:left,y:611,width:width,height:5),border,2)
                box(R(x:left,y:611,width:width*fraction,height:5),ink,2)
            }
            if let m=mashup {
                status(m.status,"Mashup   /   A + B",mint)
            } else if let a=auto {
                let now=clock,delay=max(0,a.at-now),into=decks[a.to]
                let p=into.edit.map{clamp(into.heardElapsed/$0.duration)} ?? clamp((now-a.at)/a.len)
                let edit=exchange?.edit ?? into.edit
                let step=edit.map{AssistTiming.phase($0.step(p),from:1-a.to)}
                let direction=AssistTiming.direction(1-a.to)
                let waiting:String
                if delay>0 {
                    let d=decks[1-a.to],at=d.position,index=d.track.index
                    let stem=(d.track.stem?.voiced(at-0.2,at+0.25) ?? 0)>0.08
                    let text=wordTimelines[index]?.cursor(transcripts[index] ?? [],at:at+0.25,since:at-0.2).active != nil
                    waiting=stem || text ? "Finishing vocal phrase":"Waiting for entry"
                }else{waiting=step ?? ("Crossfade"+masking)}
                status(direction+"    "+(edit?.label ?? moveNames[a.kind]),waiting,mint)
                box(R(x:left,y:624,width:width,height:3),border)
                box(R(x:left,y:624,width:width*p,height:3),mint)
                // Keep the queue's Hold target inert once audio is armed.
                let seconds=delay>0 ? delay:(1-p)*a.len
                text(delay>0 ? "STARTS IN":"REMAINING",1012,584,11,muted,104,.center)
                text(String(format:"%.1f s",seconds),1012,600,17,white,104,.center,true)
            } else if let queue=later {
                let title=AssistTiming.direction(queue.from)+"    in "+(laterCountdown ?? "")
                let change=queue.kind==queue.choice ? "":"Alt. "
                status(title,change+(queue.edit?.label ?? moveNames[queue.kind])+"   •   "+queue.moveLength,mint)
            } else if searchingLater {
                status(fullAuto?.armed==true ? "Finding a phrase…":"Scanning final phrases…","Music keeps playing",mint)
            } else if let run=fullAuto,!rendering {
                status("FULL AUTO",run.detail,gold)
            } else if let cueMix {
                progress("LISTEN   /   "+moveNames[cueMix.curve.kind],clamp(audition.elapsed/cueMix.duration),gold)
            } else if rendering {
                status(message,"Preparing audio…",gold)
            } else if d.running,let issue=assistIssue(to:1-lead,route:.move(style)) {
                status("Check mixer",issue,gold)
            } else if let cue=upcoming {
                let seconds=max(0,(cue.starts-d.position)/cue.tempo)
                let name=cue.wordEcho==nil ? "ARM":"ARM WORD ECHO"
                let when=cue.wordEcho==nil ? " "+timeString(cue.starts):""
                let urgent=(cue.deadline-d.position)/cue.tempo<5
                button(name+when+"   •   IN "+timeString(ceil(seconds)),R(x:left,y:587,width:width,height:35),urgent ? gold:mint,false,13){[unowned self] in self.queueSuggestion(cue)}
            } else if let pair=pairRoutine,style==pair.style {
                status("PAIR   /   "+pair.title,pair.detail,gold)
            } else {
                if let tip=tips.first(where:{$0.style==style}) ?? tips.first {
                    text(moveSteps[style],left,585,13,white,width)
                    let why=tip.shortReason
                    text("★ "+moveNames[tip.style]+"  ·  "+why,left,605,12,mint,width)
                } else {
                    status(moveSteps[style],moveNames[suggested]+"  /  "+(rationale.components(separatedBy:" • ").first ?? rationale))
                }
            }
            if mashup != nil {
                for i in 0...1 {
                    button(i==0 ? "FINISH A":"FINISH B",R(x:1012+Double(i)*120,y:587,width:115,height:35),colors[i],mashup?.exit?.keep==i,13){[unowned self] in self.endMashup(i)}
                }
            } else if !isBusy && !performingSet {
                let slot=R(x:1012,y:587,width:104,height:35)
                if let queue=later {
                    switch queue.hold {
                    case .ready(let bars,_):
                        let token=laterToken
                        button("HOLD +\(bars) BARS",slot,white,false,12){[unowned self] in self.holdQueuedPhrase(token)}
                    case .checking:label("CHECKING…",slot,11,muted)
                    case .used(let bars):label("HELD \(bars) BARS",slot,11,mint)
                    case .blocked(let why):label(why,slot,11,muted)
                    }
                } else if !searchingLater {
                    let missing=waitingForParts.map{$0==0 ? "A":"B"}.joined(separator:"+")
                    let queued=waitingForParts.allSatisfy{splits.requested.contains(decks[$0].track.key)}
                    let title=missing.isEmpty ? "MASHUP":queued ? "QUEUED "+missing:"PREP MASHUP"
                    button(title,slot,missing.isEmpty ? white:gold,queued && !missing.isEmpty,missing.isEmpty ? 13:11){[unowned self] in self.startMashup()}
                    if canMashup {box(R(x:1029,y:624,width:70,height:2),mint)}
                }
                button(hasLater ? "CANCEL LATER":"MIX LATER",R(x:1121,y:587,width:126,height:35),white,hasLater,12){[unowned self] in self.toggleLater()}
            }
            let title=performingSet || mashup != nil ? "TAKE OVER":isBusy ? "CANCEL MIX":(!d.running ? "START "+(lead==0 ? "A":"B"):"MIX NOW")
            let start=auto != nil ? 1121.0:(performingSet || (isBusy && mashup==nil)) ? 1012.0:1252.0
            button(title+"   ↵",R(x:start,y:585,width:1391-start,height:39),mint,true,14){[unowned self] in self.launch()}
        } else {
            sampler.draw(in:self)
            button("Headphone output ▾",R(x:1062,y:588,width:308,height:34)){[unowned self] in self.audition.selectOutput()}
        }
    }
}
extension Booth {
    var sceneList:[String] {WallScenes.names}
    func stageMenu(){
        let menu=NSMenu()
        addProjectionMenu(menu)
        for i in WallScenes.manualOrder {
            if i==1 || i==32 || i==WallScenes.wall[0] || i==25 || i==34 {menu.addItem(.separator())}
            let title=sceneList[i]
            let item=menu.addItem(withTitle:title,action:#selector(selectScene(_:)),keyEquivalent:"")
            item.target=self;item.tag=i;item.state=stageScene==i ? .on:.off
            if i==0 {
                let choices=NSMenu()
                for group in SceneGroup.allCases {
                    let name=group == .musicVideo ? videoCoverage():group.name+"   /   "+String(group.range.count)
                    let option=choices.addItem(withTitle:name,action:#selector(chooseSceneGroup(_:)),keyEquivalent:"")
                    option.target=self;option.tag=group.rawValue;option.state=stageGroup==group ? .on:.off
                }
                menu.addItem(withTitle:"Auto group    "+stageGroup.name,action:nil,keyEquivalent:"").submenu=choices
                addVideoProgram(menu)
            }
        }
        menu.addItem(.separator())
        let words=NSMenu()
        for (id,name) in ["Off","Timed lyrics only","Include local speech recognition"].enumerated() {
            let option=words.addItem(withTitle:name,action:#selector(selectStageWords(_:)),keyEquivalent:"")
            option.target=self;option.tag=id
            option.state=(stageWords ? (allowStageSpeech ? 2:1):0)==id ? .on:.off
        }
        words.addItem(.separator())
        let moments=words.addItem(withTitle:"Full-scene lyric cues",action:#selector(toggleMoments),keyEquivalent:"")
        moments.target=self;moments.state=stageMoments ? .on:.off
        moments.toolTip="Let the whole scene change on selected sung phrases. Follows projector lyric timing."
        addScriptOption(words)
        menu.addItem(withTitle:"Projector lyrics    V",action:nil,keyEquivalent:"").submenu=words
        let typeMenu=NSMenu()
        for (index,name) in typeNames.enumerated() {
            let option=typeMenu.addItem(withTitle:name,action:#selector(selectType(_:)),keyEquivalent:"")
            option.target=self;option.tag=index;option.state=stageTypography==index ? .on:.off
        }
        menu.addItem(withTitle:"Lyric motion    T",action:nil,keyEquivalent:"").submenu=typeMenu
        let fx=menu.addItem(withTitle:"Transition with the decks",action:#selector(selectScene(_:)),keyEquivalent:"")
        fx.tag = -2;fx.target=self;fx.state=stageMix ? .on:.off
        let imported=menu.addItem(withTitle:"Import timed lyrics from VirtualDJ",action:#selector(importDJLyrics),keyEquivalent:"")
        imported.target=self
        let scan=menu.addItem(withTitle:speechJob==nil ? "Scan lyrics on loaded tracks":"Scanning lyrics…",action:#selector(scanVocals),keyEquivalent:"")
        scan.target=self
        menu.popUp(positioning:nil,at:NSPoint(x:BoothToolbar.screen.minX+BoothToolbar.screenSplit,y:40),in:self)
    }
    @objc private func chooseSceneGroup(_ item:NSMenuItem) {
        guard let group=SceneGroup(rawValue:item.tag) else{return}
        if projectionMode == .led {setProjectionMode(.directed)}
        stageGroup=group;stageScene=0
        message="Auto visuals • "+group.name
        visuals()
    }
    func changeStageWords(_ on:Bool,recognition:Bool){
        stageWords=on;allowStageSpeech=recognition
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(on,forKey:"booth.projectorLyrics")
            UserDefaults.standard.set(recognition,forKey:"booth.projectorRecognition")
        }
        message = !on ? "Projector lyrics off" : recognition ? "Projecting all lyrics including speech recognition":"Projecting timed lyrics only"
        needsDisplay=true
    }
    @objc func toggleMoments() {
        stageMoments.toggle()
        if !CommandLine.arguments.contains("--check") {UserDefaults.standard.set(stageMoments,forKey:"booth.projectorMoments")}
        if stageMoments && !stageWords {changeStageWords(true,recognition:allowStageSpeech)}
        message=stageMoments ? "Lyric animations on":"Lyric animations off"
        needsDisplay=true;projector?.needsDisplay=true
    }
    @objc func selectStageWords(_ item:NSMenuItem) {
        changeStageWords(item.tag != 0,recognition:item.tag==0 ? allowStageSpeech:item.tag==2)
        if stageWords {visuals()}
    }
    @objc func selectType(_ item:NSMenuItem) {
        stageTypography=item.tag;changeStageWords(true,recognition:allowStageSpeech);visuals()
    }
    @objc func selectScene(_ item:NSMenuItem){
        if item.tag == -2 {stageMix.toggle()}else if item.tag>=0 {
            if projectionMode == .led {setProjectionMode(.directed)}
            stageScene=item.tag
        }
        visuals()
    }
    func visuals(){
        StageFilm.warm()
        if stage==nil {
            let win=NSWindow(contentRect:R(x:80,y:80,width:880,height:540),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
            win.isReleasedWhenClosed=false;win.title="Relay — Visuals"
            let root=win.contentView!
            let v=Stage(frame:root.bounds);v.autoresizingMask=[.width,.height];v.booth=self
            v.wantsLayer=true;root.addSubview(v);projector=v;stage=win
            v.led.warm()
            win.collectionBehavior.insert(.fullScreenPrimary)
        }
        stage?.deminiaturize(nil)
        stage?.orderFront(nil)
    }
}
