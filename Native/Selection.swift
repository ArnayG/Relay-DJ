import AppKit
struct Connection {
    let word:String,outTime:Double,inTime:Double
    var quality=0.0
}
struct Pick {
    let track:Track,style:Int,why:String,score:Double,link:Connection?
    var routine:PairRoutine?
    var cue:PickCue?
    var forecastReason:String?
    var shortReason:String {forecastReason ?? why.components(separatedBy:"   /   ").first ?? why}
    func expires(beat:Double)->Double? {
        if let cue {return cue.deadline}
        return link.map{$0.outTime-4*beat-1.1}
    }
    func displayTime(beat:Double)->Double? {
        cue?.starts ?? link.map{$0.outTime-4*beat}
    }
    func available(at seconds:Double,beat:Double)->Bool {
        guard let until=expires(beat:beat) else{return true}
        return until>seconds
    }
    var arrangementTitle:String? {cue?.album?.title ?? routine?.title}
    var technique:String {arrangementTitle ?? (cue?.wordEcho != nil ? "Word echo":moveNames[style])}
}
struct Info:Decodable {
    let key:String,bpm:String,gain:String
    var pitch:Int? {NoteKey(key)?.family}
}
let dataRoot=Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".build")
let partyRoot=dataRoot.deletingLastPathComponent().appendingPathComponent("Party")
func decodeLocal<T:Decodable>(_ type:T.Type,at file:URL)->T? {
    guard let data=try? Data(contentsOf:file) else{return nil}
    return try? JSONDecoder().decode(T.self,from:data)
}
let metadata=decodeLocal([String:Info].self,at:dataRoot.appendingPathComponent("collection.json")) ?? [:]
let partyMetadata=decodeLocal([String:Info].self,at:partyRoot.appendingPathComponent("metadata.json")) ?? [:]
let partyTags=decodeLocal([String:[String]].self,at:partyRoot.appendingPathComponent("catalog.json")) ?? [:]
let filler=Set("they that this with from like your know just have here there down when into yeah what then been only where want some ever about gonna gotta don't dont cause them come would could should these those need which more make take said will really than while around".split(separator:" ").map(String.init))
extension Track {
    var originalTags:Info? {
        guard let file else{return nil}
        if file.deletingLastPathComponent().lastPathComponent=="Party",let row=partyMetadata[file.lastPathComponent] {return row}
        return metadata[file.lastPathComponent]
    }
    var tags:Info? {
        guard let analysis else{return originalTags}
        return Info(key:analysis.key,bpm:String(analysis.bpm),gain:String(analysis.gain))
    }
}
extension Booth {
    func bridge(_ a:Deck,_ t:Track)->Connection? {
        guard let list=lyrics[a.track.index],let byWord=wordIndex[t.index] else{return nil}
        let p=a.position
        var best:Connection?,high=0.0
        for w in list where w.end>p+4*a.beat+1 && w.end<p+55 {
            let key=w.token
            guard let hits=byWord[key] else{continue}
            for v in hits where v.start>1 && v.end<(lengths[t.index] ?? 0)-4 {
                let score=w.confidence*v.confidence+min(0.26,Double(key.count)*0.034)-(w.end-p)*0.008
                if score>high {best=Connection(word:key,outTime:w.end+0.025,inTime:max(0,v.start-0.06));high=score}
            }
        }
        return best
    }
    func rank(){updatePicks()}
    private var pickHeight:Double {expanded ? 49:40}
    var pickRowsVisible:Int {max(1,min(Shortlist.size,Int((bounds.height-libraryTop-98)/pickHeight)))}
    func scrollPicks(_ event:NSEvent){
        let limit=max(0,picks.count-pickRowsVisible)
        let next=shortlist.scroll(pickScroll,delta:Double(event.scrollingDeltaY),
                                  precise:event.hasPreciseScrollingDeltas,starts:event.phase.contains(.began),
                                  momentum:!event.momentumPhase.isEmpty,height:pickHeight,limit:limit)
        if next != pickScroll {pickScroll=next;needsDisplay=true}
    }
    func pickRowRect(_ n:Int)->R {
        // Exclude the scrollbar from loading and from the track context menu.
        let width:Double=picks.count>pickRowsVisible ? 524:537
        return R(x:861,y:libraryTop+71+Double(n)*pickHeight,width:width,height:pickHeight-1)
    }
    func drawPicks(_ top:Double){
        box(R(x:859,y:top,width:541,height:bounds.height-top),color(0x16181a))
        line(859,top,859,bounds.height,border)
        let target=1-programSide,dest=target==1 ? "B":"A",lock=pickLock
        let rows=visiblePicks(),version=shortlist.version
        if lock==nil,!rows.isEmpty && (version != observedShelf || pickScroll != observedOffset || rows.count != observedCount) {
            if shortlist.observe(rows) {liveUpdates.save(played,recentMoves,shortlist.shown,browsing:true)}
            observedShelf=version;observedOffset=pickScroll;observedCount=rows.count
        }
        text("SUGGESTED NEXT",871,top+9,14,gold,132)
        button("?",R(x:1001,y:5+top,width:24,height:25),muted,false,13){[unowned self] in
            let legend=NSMenu()
            for (line,ink) in [("Blue   •   Load on deck A",blue),("Red   •   Load on deck B",red),
                    ("Gold stripe   •   Custom routine for this pair",gold),("Gold text   •   Wordplay",gold),
                    ("IN   •   Time until the mix starts",mint),("PLAN   •   Loaded suggestion. Press ARM to queue",mint),
                    ("MIX   •   The handoff is queued",gold),("MAIN   •   Preview on speakers",white),
                    ("CUE   •   Preview on headphones",white),("OUT   •   Select headphone output",white)] {
                let item=legend.addItem(withTitle:line,action:nil,keyEquivalent:"")
                item.attributedTitle=NSAttributedString(string:line,attributes:[.foregroundColor:ink])
            }
            legend.popUp(positioning:nil,at:NSPoint(x:995,y:top+31),in:self)
        }
        let count=rows.isEmpty ? 0:picks.count
        let detail=count==1 ? "1 pick":"\(count) picks"
        text(lock ?? ("LOAD "+dest+"   •   "+detail),1031,top+10,12,lock==nil ? muted:gold,125,.left,true)
        func pageKey(_ name:String,_ x:Double,_ step:Int,_ enabled:Bool){
            let r=R(x:x,y:top+4,width:103,height:27)
            if enabled && lock==nil {
                button(name,r,white,false,12){[unowned self] in self.showPage(step,version:version)}
            }else{keycap(r,fill:color(0x26282a));label(name,r,12,color(0x818385))}
        }
        pageKey("‹   BACK",1174,-1,shortlist.back)
        pageKey("NEW PICKS   ›",1285,1,shortlist.more)
        if rows.isEmpty {
            let pool=suggestionCrate.filter{$0.file != nil}
            let exhausted=pool.allSatisfy{ t in played.contains(t.key) || decks.contains(where:{$0.track.index==t.index})}
            let prompt=scoringPicks ? "Checking phrases and cues…":pool.isEmpty ?
                "No playable tracks here yet. Use Locate or switch to Party.":exhausted ?
                "No fresh songs left here. Try another genre or the full library.":"No clean matches here yet. Try the next phrase or another genre."
            text(prompt,874,top+51,14,muted,508)
        }
        let route=trialOutput
        for (n,p) in rows.enumerated(){
            let area=pickRowRect(n),y=area.minY
            let focus=lock==nil ? white:muted
            let title=p.track.title,artist=p.track.genre
            let technique=p.technique.uppercased()
            let note=p.shortReason
            let bpm=p.track.bpm>0 ? String(format:"%.1f",p.track.bpm):"—"
            let key=p.track.tags?.key ?? ""
            let ink=lock==nil ? (p.arrangementTitle != nil || p.link != nil ? gold:colors[target]):muted
            box(area,n%2==0 ? color(0x222529):consoleColor)
            if p.arrangementTitle != nil {box(R(x:862,y:y,width:3,height:area.height),gold)}
            pressFace(area){
                let x=936.0
                let gap=expanded ? 4.0:0
                text(title,x,y+2+gap,14,focus,210)
                text(artist,1152,y+3+gap,12,muted,137)
                text(bpm,1292,y+3+gap,12,focus,51,.right,true)
                text(key,1345,y+3+gap,12,muted,37,.right,true)
                let detail=y+20+gap
                text(technique,x,detail,p.arrangementTitle==nil ? 12:11,ink,125)
                let source=decks[programSide],deadline=p.expires(beat:decks[programSide].beat)
                text(note,1064,detail,p.arrangementTitle==nil ? 13:12,muted,deadline==nil ? 319:243)
                if let deadline {
                    let left=((p.displayTime(beat:source.beat) ?? deadline)-source.position)/max(0.01,Double(source.speed.rate))
                    let time=deadline>source.position ? "IN "+timeString(ceil(left)):"PASSED"
                    text(time,1309,detail,11,left<6 ? gold:mint,72,.right,true)
                }
            }
            if lock==nil {hits.append((area,{[unowned self] in
                self.loadPick(p.track.index,style:p.style,version:version,row:n,target:target)
            }))}
            let trying=trials.matches(p)
            let listen=R(x:870,y:y+4,width:59,height:area.height-8)
            if lock==nil || trying {
                let label=trying ? (listening ? "CANCEL":"■ STOP"):route.label
                button(label,listen,trying || route == .main ? gold:muted,trying,11){ [unowned self] in
                    self.auditionSuggestion(p,version:version,row:n,to:target,route:route)
                }
            }else{keycap(listen,fill:color(0x26282a))}
        }
        let footer=pickRowRect(pickRowsVisible-1).maxY+7
        if count>pickRowsVisible {
            let rail=pickRowRect(0).minY,length=footer-7-rail
            let size=length*Double(pickRowsVisible)/Double(picks.count),travel=length-size
            let limit=picks.count-pickRowsVisible
            box(R(x:1390,y:rail,width:6,height:length),consoleColor,2)
            box(R(x:1390,y:rail+travel*Double(pickScroll)/Double(limit),width:6,height:size),muted,2)
            hits.append((R(x:1385,y:rail,width:15,height:length),{[unowned self] in
                self.drag={ [unowned self] point in
                    guard self.shortlist.version==version,self.picks.count-self.pickRowsVisible==limit else{return}
                    self.pickScroll=Int((clamp((point.y-rail-size/2)/travel)*Double(limit)).rounded())
                }
            }))
        }
        guard !rows.isEmpty else{return}
        let hint=rows.contains(where:hasOtherMoves) ? "Right-click for moves.":"Use mixer to change move."
        let help=lock==nil ? "Preview or click title to load "+dest+". "+hint:"Loading resumes when the other deck is free."
        text(help,874,footer,12,muted,348)
        let range="\(pickScroll+1)–\(pickScroll+rows.count) / \(count)"
        text("Page \(shortlist.number)   •   "+range,1225,footer,12,muted,158,.right,true)
    }
}

extension Booth {
    // Run only on a deliberate request so a scan can't start competing with playback at a party.
    @objc func scanVocals(){
        guard speechJob==nil,!processingLibrary else{message="Lyric scan already running";return}
        let files=decks.compactMap{$0.track.file?.path}
        guard !files.isEmpty else {message="Load local tracks to scan";return}
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        let script=dataRoot.deletingLastPathComponent().appendingPathComponent("Tools/transcribe.py")
        let separate=FileManager.default.fileExists(atPath:dataRoot.appendingPathComponent("stems/hub/checkpoints/955717e8-8726e21a.th").path)
        p.arguments=[script.path]+(separate ? ["--vocals"]:[])+files
        p.environment=["PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin","HOME":NSHomeDirectory()]
        p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        p.qualityOfService = .utility
        p.terminationHandler={ [weak self] task in
            DispatchQueue.main.async {
                guard let self else{return}
                self.speechJob=nil
                guard task.terminationStatus==0 else{self.message="Lyric scan failed • check Tools/transcribe.md";return}
                self.alignImportedWords(files) {
                    self.refreshWords();self.rank()
                    let usable=self.decks.filter{self.lyrics[$0.track.index] != nil}.count
                    self.message="Usable word cues on \(usable) decks"
                }
            }
        }
        do {try p.run();speechJob=p;message="Scanning loaded vocals locally…"}catch{message="Could not start the local scan"}
    }
}
