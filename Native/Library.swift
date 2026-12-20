import AVFoundation
import AppKit
extension Booth {
    func addLocalMusic(){
        let party=dataRoot.deletingLastPathComponent().appendingPathComponent("Party")
        for url in ((try? FileManager.default.contentsOfDirectory(at:party,includingPropertiesForKeys:nil)) ?? []).sorted(by:{$0.path<$1.path}) where ["mp3","m4a","flac","wav","aif","aiff"].contains(url.pathExtension.lowercased()) {register(url)}
        // Keep artist and title metadata when the source file has a numbered album name.
        for path in records.overrides.keys.sorted() where FileManager.default.isReadableFile(atPath:path) {
            guard let info=records.overrides[path],let title=info.title,let artist=info.artist else{continue}
            register(URL(fileURLWithPath:path),title,artist)
        }
        for path in UserDefaults.standard.stringArray(forKey:"importedFiles") ?? [] where FileManager.default.isReadableFile(atPath:path) {
            register(URL(fileURLWithPath:path))
        }
    }
    func register(_ url:URL,_ name:String?=nil,_ artist:String="Local file",pick:SetPick?=nil){
        guard !library.contains(where:{$0.file==url}) else{return}
        let id=library.count
        let raw=url.deletingPathExtension().lastPathComponent
        let parts=raw.components(separatedBy:" - ")
        let title=parts.dropFirst().joined(separator:" - ").replacingOccurrences(of:#"(?i)\s*[\(\[]((official|full)( music)?( video)?|audio)[\)\]]"#,with:"",options:.regularExpression)
        let trackName=name ?? (parts.count>1 ? title:raw)
        let performer=name==nil && parts.count>1 ? parts[0]:artist
        var t=Track(title:trackName,genre:performer,bpm:0,file:url,index:id)
        t.analysis=GridOverride.read(url,under:dataRoot) ?? TrackAnalysis.read(url,under:dataRoot)
        t.stem=VocalStem.find(url,in:dataRoot)
        t.bassMap=BassMap.read(url,in:dataRoot)
        t.bpm=t.analysis?.bpm ?? Double(t.originalTags?.bpm ?? "") ?? 0
        if let info=t.analysis {lengths[id]=info.seconds}
        else {
            guard let seconds=RecordPool.durationIfReadable(url) else{return}
            lengths[id]=seconds
        }
        records.update(&t,assigned:pick)
        library.append(t)
    }
    func prepareMusic(){
        for (i,t) in availableTracks.filter({$0.file != nil}).prefix(2).enumerated() {load(t,i)}
    }
}

extension Booth:NSSearchFieldDelegate {
    func controlTextDidChange(_ obj:Notification){scroll=0;needsDisplay=true}
    func control(_ control:NSControl,textView:NSTextView,doCommandBy commandSelector:Selector)->Bool{
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) || commandSelector == #selector(NSResponder.insertNewline(_:)){
            if commandSelector == #selector(NSResponder.cancelOperation(_:)){search.stringValue="";scroll=0}
            window?.makeFirstResponder(self);return true
        }
        return false
    }
}
extension Track {
    var key:String {file?.path ?? title}
}
extension Booth {
    func drawMusic(){
        let top=libraryTop,browser=records.browse(self),rows=browser.tracks
        let end=max(0,browser.count-page)
        scroll=max(0,min(end,scroll))
        surface(R(x:0,y:top,width:1400,height:34),color(0x383938),color(0x272826))
        let scope=displayedChoice
        let selector=R(x:9,y:top+3,width:149,height:28)
        button(scope.title.uppercased()+"  ▾",selector,gold,scope != .all,12){[unowned self] in
            self.recordMenu().popUp(positioning:nil,at:NSPoint(x:9,y:top+31),in:self)
        }
        text(String(showSet ? eligibleCount:browser.count),161,top+8,13,gold,38,.center,true)
        if !showSet {
            button(hidePlayed ? "✓  Fresh":"Fresh",R(x:462,y:top+4,width:62,height:26),hidePlayed ? gold:muted,hidePlayed,12){[unowned self] in self.hidePlayed.toggle();self.scroll=0}
            button(onlyStars ? "★  Saved":"☆  Saved",R(x:388,y:top+4,width:80,height:26),onlyStars ? gold:white,false,13){[unowned self] in self.onlyStars.toggle();self.scroll=0}
        }
        if showSet {
            let busy=preparingSet || performingSet
            button(setVideoOnly ? "✓ Video":"Video",R(x:205,y:top+4,width:69,height:26),
                   busy ? muted:(setVideoOnly ? gold:white),setVideoOnly,12){[unowned self] in
                guard !self.preparingSet,!self.performingSet else{return}
                self.setVideoOnly.toggle()
                self.clearSet()
                self.setStatus=self.setVideoOnly ? "Only tracks with matched footage • choose genres and length":"Choose genres and length"
                self.needsDisplay=true
            }
        } else if records.choice != .missing {
            button(onlyVideo ? "✓ Video":"Video",R(x:529,y:top+4,width:61,height:26),onlyVideo ? gold:muted,onlyVideo,12){[unowned self] in
                self.onlyVideo.toggle()
                self.scroll=0
                self.rank()
                self.needsDisplay=true
            }
        }
        let prep=CueLibrary.shared
        let arrivals=records.completed.pendingCount
        let processing=libraryStep ?? "Split  \(splitCount)/\(localCount)  /  Words  \(transcripts.count)"
        let status=prep.running ? "Analyzing  \(prep.completed) / \(prep.total)":(processingLibrary || splits.busy && (message.isEmpty || message.hasPrefix("Splitting") || message.hasPrefix("Estimated"))) ? processing:message
        let x=showSet ? 282.0:(records.choice == .missing ? 529.0:596.0)
        let note=arrivals>0 && status.isEmpty ? "Import queued   \(arrivals)":status
        text(note,x,top+9,12,muted,778-x)
        button(showSet ? "‹  LIBRARY   S":performingSet ? "ON AIR   S":preparingSet ? "BUILDING   S":"PREPARE SET   S",
               R(x:790,y:top+3,width:153,height:28),showSet ? white:gold,!showSet,14){[unowned self] in self.toggleSetPanel()}
        button(recorder.recording ? recorder.status:"●  REC",R(x:953,y:3+top,width:125,height:28),white,recorder.recording,12){[unowned self] in
            do {try self.recorder.toggle(self.engine);if self.engine.isRunning {self.audioWatch.connected(self.engine)};self.message=self.recorder.recording ? "Recording master • WAV":self.recorder.status}
            catch {self.message=error.localizedDescription}
        }
        button("+  Import",R(x:1092,y:top+4,width:111,height:26)){[unowned self] in self.add()}
        button(expanded ? "Show mixer   ⇥":"Expand crate   ⇥",R(x:1222,y:top+3,width:165,height:28),white,false,13){[unowned self] in self.expand()}
        let y0=top+50
        if showSet && assist {drawSet(top+34);return}
        if assist {drawPicks(top+34)}
        let artist=assist ? 382.0:620, length=assist ? 582.0:902,bpmX=length+65,loadX=assist ? 709.0:1170
        let edge=assist ? 858.0:1400
        for (k,entry) in [(scroll>=rows.count && !browser.references.isEmpty ? "Year":"Deck",12.0),("Title",91),("Artist",artist),(rows.isEmpty ? "Availability":"Length",length),(rows.isEmpty ? "":"BPM",bpmX),(rows.isEmpty ? "Find":"Load",loadX+43)].enumerated(){
            let (name,x)=entry
            text(name+(sortColumn==k && k != 0 ? "  •":""),x,top+34,12,sortColumn==k && k != 0 ? gold:muted,144)
            if k>0 && k<=4 {hits.append((R(x:x,y:top+34,width:96,height:16),{[unowned self] in self.sortColumn=self.sortColumn==k ? 0:k;self.scroll=0}))}
        }
        if browser.count==0 {
            text(onlyVideo ? "No matched videos here. Clear Video or choose another genre.":onlyStars ? "No saved songs in this selection.":"No matches • try another genre or clear the search.",66,y0+14,14,muted,470)
            button("ALL TRACKS",R(x:545,y:y0+7,width:116,height:28),gold,false,12){[unowned self] in self.changeRecords(.all)}
            button("IMPORT",R(x:672,y:y0+7,width:94,height:28),white,false,12){[unowned self] in self.add()}
        }
        if end>0{
            let span=Double(page)*20-23
            let offset=span*Double(scroll)/Double(end)
            box(R(x:edge-9,y:y0+offset,width:6,height:23),muted,2)
            hits.append((R(x:edge-14,y:y0,width:15,height:span+23),{[unowned self] in
                self.drag={ [unowned self] p in self.scroll=Int(clamp((Double(p.y)-y0-11)/span)*Double(end)) }
            }))
        }
        for n in scroll..<min(scroll+page,browser.count) where n>=rows.count {
            drawReference(browser.references[n-rows.count],y0+Double(n-scroll)*20,n,artist,length,loadX,edge)
        }
        for (j,t) in rows.dropFirst(scroll).prefix(page).enumerated(){
            let y=y0+Double(j)*20
            let a=decks[0].track.index==t.index,b=decks[1].track.index==t.index
            let c=a ? blue:b ? red:muted
            box(R(x:0,y:y,width:edge-14,height:20),j%2==0 ? color(0x242526):color(0x1c1d1e))
            if a || b {box(R(x:0,y:y,width:4,height:20),c)}
            text(a && b ? "AB":a ? "A":b ? "B":String(scroll+j+1),12,y+2,13,c,32,.center,true)
            let saved=starred.contains(t.key)
            text(saved ? "★":"☆",51,y+1,13,saved ? gold:color(0x999995),26,.center)
            hits.append((R(x:41,y:y,width:45,height:20),{[unowned self] in
                if saved {self.starred.remove(t.key)}else{self.starred.insert(t.key)}
                UserDefaults.standard.set(Array(self.starred),forKey:"booth.starred")
            }))
            let heard=played.contains(t.key)
            if heard {text("✓",75,y+1,13,mint,14,.center)}
            let film=FilmLibrary.shared.contains(t)
            if film {text("MV",artist-31,y+3,10,heard ? muted:gold,24,.center,true)}
            text(t.title,91,y+1,14,heard ? muted:white,artist-(film ? 123:99))
            text(t.genre,artist,y+2,13,muted,length-artist-5)
            text(lengths[t.index].map(timeString) ?? "—",length,y+2,13,muted,78,.left,true)
            text(t.bpm>0 ? String(format:"%.1f",t.bpm):"—",bpmX,y+2,13,muted,65,.left,true)
            for i in 0...1 {
                let r=R(x:loadX+Double(i)*66,y:y,width:65,height:20)
                if performingSet || isBusy || decks[i].running || loading.contains(i) {
                    if a && i==0 || b && i==1 {label(decks[i].running ? "LIVE":"IN",r,11,colors[i])}
                    else{label("–",r,11,border)}
                    continue
                }
                pressFace(r){label(i==0 ? "← A":"B →",r,12,colors[i])}
                hits.append((r,{[unowned self] in self.load(t,i)}))
            }
        }
    }
}

extension Booth {
    // Keep lower-energy songs reachable without admitting them into automatic sets.
    var partyTracks:[Track] {records.partySelection.party(self)}
}

extension Booth {
    @objc func showRequests(){
        updateRequestLibrary()
        requests.show(tracks:requests.library){[weak self] id in
            guard let self,self.library.indices.contains(id),!self.hiddenTracks.contains(self.library[id].key) else{return}
            let t=self.library[id]
            // Search may temporarily show songs outside Party. Leave the set
            // preparation pool and the live decks exactly as the DJ set them.
            self.closeSetPanel();self.changeRecords(.all)
            self.search.stringValue=t.title
            self.window?.makeKeyAndOrderFront(nil);self.needsDisplay=true
            self.message="Requested • "+t.genre
        }
    }
}
