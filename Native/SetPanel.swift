import AppKit

// The checkbox list stays open while the DJ combines several genres.
// Commit a single edit on Apply so dismissing the menu preserves a built set.
@MainActor private final class GenrePicker:NSViewController, NSPopoverDelegate {
    weak var booth:Booth?
    private var popup:NSPopover?
    private var genres=[String]()
    private var checks=[NSButton]()
    private let all=NSButton(checkboxWithTitle:"All genres",target:nil,action:nil)
    private let apply=NSButton(title:"Apply",target:nil,action:nil)
    private var selected:Set<String> {
        Set(genres.indices.filter{checks[$0].state == .on}.map{genres[$0]})
    }

    func show(in booth:Booth,at rect:R) {
        self.booth=booth
        let counts=booth.genreCounts
        // A saved filter can outlive a moved or removed song. Keep zero-count
        // selections visible so the DJ can clear them individually.
        genres=Set(counts.keys).union(booth.setGenres).sorted{$0.localizedCaseInsensitiveCompare($1) == .orderedAscending}
        let listHeight=CGFloat(max(1,genres.count))*25
        let height=min(listHeight,275)+88
        let panel=NSView(frame:R(x:0,y:0,width:290,height:height))
        all.title="All genres  (\(booth.eligibleTracks(for:[]).count))"
        all.frame=R(x:14,y:height-34,width:263,height:25)
        all.target=self;all.action=#selector(checkEveryGenre)
        all.state=booth.setGenres.isEmpty ? .on:.off
        panel.addSubview(all)
        let scroll=NSScrollView(frame:R(x:10,y:46,width:270,height:min(275,listHeight)))
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.drawsBackground=false
        let content=NSView(frame:R(x:0,y:0,width:247,height:listHeight))
        for (n,name) in genres.enumerated(){
            let check=NSButton(checkboxWithTitle:"\(name)  (\(counts[name] ?? 0))",target:self,action:#selector(updateAll))
            check.frame=R(x:6,y:listHeight-25*CGFloat(n+1),width:240,height:25)
            check.state=booth.setGenres.contains(name) ? .on:.off
            check.toolTip=name
            checks.append(check)
            content.addSubview(check)
        }
        scroll.documentView=content
        panel.addSubview(scroll)
        scroll.contentView.scroll(to:NSPoint(x:0,y:max(0,listHeight-275)))
        apply.target=self;apply.action=#selector(commit)
        apply.frame=R(x:134,y:8,width:145,height:30);apply.keyEquivalent="\r"
        panel.addSubview(apply)
        let cancel=NSButton(title:"Cancel",target:self,action:#selector(dismissPicker))
        cancel.frame=R(x:30,y:8,width:99,height:30);cancel.keyEquivalent="\u{1b}"
        panel.addSubview(cancel)
        updateAll()
        view=panel
        let pop=NSPopover()
        popup=pop;pop.contentViewController=self;pop.behavior = .transient
        pop.delegate=self;pop.animates=false
        pop.show(relativeTo:rect,of:booth,preferredEdge:.maxY)
    }

    @objc private func checkEveryGenre(){
        checks.forEach{$0.state = .off};updateAll()
    }
    @objc private func updateAll(){
        let picked=selected
        all.state=picked.isEmpty ? .on:.off
        guard let booth else{return}
        // One song can be in several crates. Show the union before committing.
        let count=booth.eligibleTracks(for:picked).count
        apply.title="Apply   ·   \(count) "+(count==1 ? "song":"songs")
    }
    @objc private func commit(){
        defer{dismissPicker()}
        guard let booth,!booth.preparingSet,!booth.performingSet else{return}
        let chosen=selected
        guard chosen != booth.setGenres else{return}
        booth.clearSet();booth.setGenres=chosen;booth.setPage=0
    }
    @objc private func dismissPicker(){popup?.close()}
    func popoverDidClose(_ notification:Notification){popup=nil;booth?.window?.makeFirstResponder(booth)}
}

extension Booth {
    // Keeping the panel inside the crate leaves both decks live and visible.
    private typealias SetPool=(count:Int,seconds:Double,grids:Int,splits:Int,words:Int)
    var tracksPerPage:Int {max(1,Int((bounds.height-libraryTop-162)/38))}
    private var savedPerPage:Int {max(1,Int((bounds.height-libraryTop-269)/(expanded ? 39:40)))}
    private var setShelf:Double {368}
    private var transportReady:Bool {
        !performingSet && !preparingSet && !isBusy && loading.isEmpty && !decks.contains{$0.running}
    }

    private var paceDetail:String {
        switch setPace {
        case 1:return "Quick    /    About 45–75 seconds per song"
        case 2:return "Extended    /    About 2–3 minutes per song"
        default:return "Adaptive    /    Usually 1–2 minutes per song, following the music"
        }
    }

    func followSetTrack(){setPage=max(0,setIndex/tracksPerPage)}

    @discardableResult
    func scrollSetPanel(_ event:NSEvent)->Bool {
        let point=convert(event.locationInWindow,from:nil)
        guard point.y>=libraryTop+34 else{return false}
        // Advance once per touch gesture. A wheel mouse has no gesture phase.
        guard event.momentumPhase.isEmpty,event.phase.isEmpty || event.phase.contains(.began),
              event.scrollingDeltaY != 0 else{return true}
        let direction=event.scrollingDeltaY>0 ? -1:1
        if point.x<setShelf {
            if point.y>=libraryTop+234 {
                let last=max(0,savedSets.count-1)/savedPerPage
                savedSetPage=min(last,max(0,savedSetPage+direction))
            }
        } else {
            let last=max(0,(setRows.isEmpty ? eligibleCount:setRows.count)-1)/tracksPerPage
            setPage=min(last,max(0,setPage+direction))
        }
        needsDisplay=true
        return true
    }

    // A wall clock has enough digits for two-hour sets. Source positions on
    // the decks keep the shorter minutes and seconds readout.
    func setClock(_ seconds:Double)->String {
        let s=max(0,Int(seconds.rounded()))
        return String(format:"%d:%02d:%02d",s/3600,s/60%60,s%60)
    }

    private func setKey(_ title:String,_ r:R,ink:C=white,lit:Bool=false,enabled:Bool=true,
                        size:Double=13,_ action:@escaping ()->Void) {
        func face(){
            let cap=lit ? (ink==mint ? color(0x294336):color(0x58412a)):nil
            keycap(r,fill:cap)
            label(title,r,size,enabled || lit ? ink:color(0x888a8b))
            if lit {
                line(r.minX+6,r.maxY-3.5,r.maxX-6,r.maxY-3.5,ink,1.5)
            }
        }
        if enabled {
            pressFace(r){face()}
            hits.append((r,action))
        } else {face()}
    }

    private func setupControls(_ top:Double,_ pool:SetPool) {
        let locked=preparingSet || performingSet
        let width=setShelf-28
        text("PREPARE SET",14,top+8,17,gold,132)
        let arc=R(x:142,y:top+3,width:212,height:26)
        let arcName=setArc.title.uppercased()+(skipPlayed ? "   /   FRESH":"")+"   ▾"
        setKey(arcName,arc,enabled:!locked,size:12){[unowned self] in
            self.setArcMenu(at:NSPoint(x:arc.minX,y:arc.maxY))
        }

        let presets=[(5,"5m",35.0),(15,"15m",40),(30,"30m",40),(45,"45m",40),
                     (60,"1 HOUR",72),(90,"90m",42),(120,"2h",35)]
        var x=14.0
        for (minutes,title,w) in presets {
            let picked=setMinutes==minutes
            setKey(title,R(x:x,y:top+34,width:w,height:35),ink:picked ? gold:white,
                   lit:picked,enabled:!locked,size:minutes==60 ? 15:13){[unowned self] in
                guard !self.preparingSet,!self.performingSet,self.setMinutes != minutes else{return}
                self.clearSet();self.setMinutes=minutes
            }
            x+=w+6
        }

        let menu=R(x:14,y:top+77,width:width,height:34)
        let genres:String
        if setGenres.count>3 {
            genres=setGenres.sorted().prefix(2).joined(separator:" + ")+"   +\(setGenres.count-2) more"
        } else {genres=setGenres.isEmpty ? "All genres":setGenres.sorted().joined(separator:" + ")}
        func genreFace(){
            keycap(menu)
            text("GENRES",24,top+87,12,muted,57)
            text(genres,83,top+84,15,locked ? muted:white,238)
            text("▾",326,top+84,15,muted,18,.center)
        }
        if locked {genreFace()} else {
            pressFace(menu){genreFace()}
            hits.append((menu,{[unowned self] in
                guard !self.preparingSet,!self.performingSet else{return}
                GenrePicker().show(in:self,at:menu)
            }))
        }
        text("PACE",14,top+126,12,muted,46)
        for (pace,name) in ["Adaptive","Quick","Extended"].enumerated(){
            let r=R(x:60+Double(pace)*100,y:top+118,width:94,height:30)
            let picked=pace==setPace
            setKey(name,r,ink:picked ? gold:white,lit:picked,enabled:!locked,size:13){[unowned self] in
                guard !self.preparingSet,!self.performingSet,self.setPace != pace else{return}
                self.clearSet();self.setPace=pace
            }
        }
        let build=R(x:14,y:top+156,width:width,height:37)
        if preparingSet {
            setKey("CANCEL PREPARATION",build,ink:gold){[unowned self] in self.stopBuilding()}
        } else if performingSet {
            let first=build.divided(atDistance:120,from:.minXEdge)
            let canSkip=setDeckReady && !isBusy && setRows.indices.contains(setIndex+1)
            setKey("NEXT   ›",first.slice,enabled:canSkip){[unowned self] in self.nextSet()}
            setKey("TAKE OVER",first.remainder.insetBy(dx:4,dy:0),ink:gold,lit:true){[unowned self] in self.takeOver()}
        } else {
            let canBuild = !setRows.isEmpty || pool.count>0
            let verb=setRows.isEmpty ? "BUILD SET":"REBUILD SET"
            setKey(verb+"     /     "+setClock(Double(setMinutes)*60),build,ink:gold,
                   lit:canBuild && setRows.isEmpty,enabled:canBuild,size:15){[unowned self] in self.buildSet()}
        }
        drawSavedSets(top+202,locked:locked)
    }

    private func drawSavedSets(_ y:Double,locked:Bool){
        line(0,y,setShelf,y,bg,2)
        text("SAVED PERFORMANCES",14,y+7,13,muted,176)
        let last=max(0,savedSets.count-1)/savedPerPage
        let page=min(max(0,savedSetPage),last)
        if last>0 {
            text("\(page+1) / \(last+1)",210,y+7,12,muted,60,.right,true)
            setKey("‹",R(x:278,y:y+2,width:35,height:24),enabled:page>0,size:16){[unowned self] in
                self.savedSetPage=page-1
            }
            setKey("›",R(x:319,y:y+2,width:35,height:24),enabled:page<last,size:16){[unowned self] in
                self.savedSetPage=page+1
            }
        }
        if savedSets.isEmpty {
            text("Built sets are saved here automatically.",14,y+37,14,muted,setShelf-30)
            return
        }
        let step=expanded ? 39.0:40.0
        for (j,item) in savedSets.dropFirst(page*savedPerPage).prefix(savedPerPage).enumerated(){
            let rect=R(x:6,y:y+29+Double(j)*step,width:setShelf-12,height:step-1)
            let selected=item.id==currentSetID
            let genres=item.genres.isEmpty ? "All genres":item.genres.joined(separator:" + ")
            pressFace(rect){
                box(rect,selected ? color(0x3c3124):color(0x1b1c1e))
                if selected {box(R(x:6,y:rect.minY,width:3,height:rect.height),gold)}
                text(item.title,15,rect.minY+2,14,selected ? gold:locked ? muted:white,250)
                text(setClock(item.seconds),267,rect.minY+3,14,selected ? gold:muted,71,.right,true)
                text("\(item.count) tracks    /    "+genres,15,rect.minY+20,12,muted,315)
                if !locked {text("›",340,rect.midY-12,18,muted,17,.center)}
            }
            if !locked {hits.append((rect,{[unowned self] in self.openSet(item)}))}
        }
    }

    private func setHeader(_ top:Double,_ duration:Double,_ elapsed:Double?,_ pool:SetPool) {
        let ready = !setRows.isEmpty && !preparingSet
        let current=savedSets.first{$0.id==currentSetID}
        if preparingSet {
            let progress=setProgress.isFinite ? clamp(setProgress):0
            text("PREPARING",384,top+9,16,gold,110)
            let strip=R(x:493,y:top+15,width:624,height:8)
            box(strip,bg,1)
            if setRows.isEmpty && progress>0 {
                box(R(x:strip.minX,y:strip.minY,width:progress*strip.width,height:8),gold,1)
                text("\(Int(progress*100))%",1124,top+9,16,gold,62,.right,true)
            } else {
                // Opening a saved set and saving a copy do not report a fraction.
                let phase=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.5:
                    (1-cos(ProcessInfo.processInfo.systemUptime*3.5))/2
                box(R(x:strip.minX+phase*(strip.width-94),y:strip.minY,width:94,height:8),gold,1)
            }
        } else if ready {
            if performingSet {
                text(elapsed==nil ? "LOADING":"ON AIR",384,top+9,17,mint,94)
                text(setRows.indices.contains(setIndex) ? setRows[setIndex].track.title:"Opening set…",
                     470,top+8,17,white,300)
                if let left=timeToMix,setIndex+1<setRows.count {
                    let next=setRows[setIndex].transitionTitle.uppercased()
                    let cue=(left>0 ? "  IN "+timeString(ceil(left)):"  LIVE")
                    text(next+cue,774,top+11,13,left<8 ? gold:muted,210,.right,true)
                }
                text(setClock(elapsed ?? 0)+"   /   "+setClock(duration),988,top+9,16,mint,214,.right,true)
            } else {
                let readyTag=transportReady && previewSetIndex==nil
                if readyTag {let short=duration+1<Double(setMinutes)*60;text(short ? "SHORT":"READY",384,top+10,14,short ? gold:mint,55)}
                let titleX=readyTag ? 443.0:384.0
                let refresh=current != nil && setRows.contains(where:{$0.legacyMix})
                let edge=refresh ? 599.0:716.0
                text(current?.title ?? "Performance",titleX,top+8,17,white,edge-titleX)
                let short=duration+1<Double(setMinutes)*60
                text("\(setRows.count) "+(setRows.count==1 ? "track":"tracks")+"   /   "+setClock(duration),edge+2,top+10,14,short ? gold:muted,203,.right)
                if refresh {
                    setKey("REFRESH COPY",R(x:816,y:top+3,width:117,height:32),ink:gold,enabled:readyTag,size:12){[unowned self] in
                        self.refreshSetCopy()
                    }
                }
                setKey("SAVE AS…",R(x:941,y:top+3,width:105,height:32)){[unowned self] in self.saveSetAs()}
                let play=R(x:1053,y:top+3,width:148,height:32)
                if let i=previewSetIndex {
                    setKey("■  STOP PREVIEW",play,ink:gold,lit:true){[unowned self] in self.previewSetRow(i)}
                } else {
                    setKey("▶  PLAY SET",play,ink:mint,lit:transportReady,enabled:transportReady,size:15){[unowned self] in self.playSet()}
                }
            }
        } else {
            let source=partyOnly ? "PARTY":"ALL TRACKS"
            let noun=pool.count==1 ? "TRACK":"TRACKS"
            text(source+"   /   \(pool.count) ELIGIBLE "+noun,384,top+8,17,white,410)
            let flag=R(x:794,y:top+3,width:150,height:31)
            let n=setPins.keys.count
            setKey("MUST PLAY  \(n)  ▾",flag,ink:n>0 ? gold:white,lit:n>0,size:12){[unowned self] in
                self.pinMenu().popUp(positioning:nil,at:NSPoint(x:flag.minX,y:flag.maxY),in:self)
            }
            if pool.count>0 {
                text("Up to "+setClock(pool.seconds)+" available",951,top+10,14,muted,250,.right)
            } else if !setGenres.isEmpty {
                setKey("SHOW ALL GENRES",R(x:1040,y:top+3,width:161,height:32),ink:gold){[unowned self] in
                    guard !self.performingSet,!self.preparingSet else{return}
                    self.clearSet();self.setGenres.removeAll()
                }
            }
        }
        setKey("‹   BACK TO LIBRARY    S",R(x:1217,y:top+3,width:169,height:32)){[unowned self] in
            self.closeSetPanel()
        }
    }

    // Each segment spans the actual excerpt on the set clock. Its height
    // shows matched BPM. Selecting a segment only changes the visible page.
    private func setOverview(_ y:Double,_ duration:Double,_ elapsed:Double?,_ pool:SetPool) {
        let rect=R(x:384,y:y,width:1002,height:33)
        box(rect,bg)
        guard !preparingSet,!setRows.isEmpty,duration>0 else{
            let prompt:String
            if preparingSet {prompt=setStatus}
            else if pool.count==0 && !setGenres.isEmpty {prompt="No tracks match. Change genres or import more songs."}
            else if pool.count==0 {prompt=partyOnly ? "Switch to All Tracks or import local songs longer than 40 seconds.":"Import local songs longer than 40 seconds to build a set."}
            else if pool.seconds<Double(setMinutes)*60 {prompt="This selection falls short of your target. Add genres or choose a shorter set."}
            else {prompt="\(pool.grids) beat grids    /    \(pool.splits) split    /    \(pool.words) with lyrics        •        "+setArc.detail}
            let concern=preparingSet || pool.seconds<Double(setMinutes)*60
            text(prompt,395,y+7,14,concern ? gold:white,980)
            return
        }
        let scale=rect.width/duration
        let activePage=min(max(0,setPage),(setRows.count-1)/tracksPerPage)
        for (j,row) in setRows.enumerated() {
            let left=rect.minX+row.at*scale
            let w=max(0.75,row.span*scale-1)
            let h=8+21*clamp((row.track.bpm*row.tempo-75)/100)
            let tint=colors[j%2]
            let selected=j/tracksPerPage==activePage
            box(R(x:left,y:y+1,width:w,height:31),tint.withAlphaComponent(selected ? 0.29:0.08))
            box(R(x:left,y:rect.maxY-h-1,width:w,height:h),tint.withAlphaComponent(selected ? 0.92:0.56))
            if j==previewSetIndex {
                line(left,y+2,left+w,y+2,gold,3)
            }
        }
        if let elapsed {
            let x=rect.minX+min(elapsed,duration)*scale
            line(x,y,x,rect.maxY,bg,5)
            line(x,y,x,rect.maxY,white,2.5)
        }
        hits.append((rect,{[unowned self] in
            let mark=Double(self.down.x-rect.minX)/scale
            if let i=self.setRows.lastIndex(where:{$0.at<=mark}) {self.setPage=i/self.tracksPerPage}
        }))
    }

    private func timelineRows(_ top:Double,_ first:Int) {
        for (label,x) in [("#",384.0),("START",417),("LENGTH",484),("TRACK / ARTIST",542),
                          ("BPM / KEY",868),("TRANSITION TO NEXT TRACK",950)] {
            text(label,x,top+1,11,muted,288)
        }
        let phones=audition.privateSetPreview
        let routeTitle=phones ? (audition.deviceName==nil ? "NO PHONES":"PHONES"):"MAIN OUT"
        setKey(routeTitle+"  ▾",R(x:1276,y:top-1,width:110,height:19),ink:phones && audition.deviceName != nil ? mint:gold,
               enabled:!preparingSet && !performingSet,size:11){[unowned self] in self.previewMenu()}
        for (j,row) in setRows.enumerated().dropFirst(first).prefix(tracksPerPage) {
            let y=top+19+Double(j-first)*38
            let playing=performingSet && j==setIndex
            let preview=j==previewSetIndex
            let accent=playing || preview
            let deck=colors[j%2]
            let bar=R(x:370,y:y,width:1030,height:37)
            box(bar,accent ? color(0x382e23):j%2==0 ? color(0x232527):consoleColor)
            box(R(x:370,y:y,width:3,height:37),accent ? gold:deck)
            text(String(j+1),384,y+10,13,deck,30,.left,true)
            text(setClock(row.at),417,y+10,14,accent ? gold:white,64,.left,true)
            text(timeString(row.span.rounded()),484,y+10,14,muted,54,.left,true)
            text(row.track.title,542,y+1,15,accent ? gold:white,309)
            text(row.track.genre,542,y+19,13,muted,309)
            let bpm=row.track.bpm>0 ? String(format:"%.1f",row.track.bpm*row.tempo):"—"
            let key=row.track.tags.flatMap{NoteKey($0.key)}?.name(row.shift) ?? "—"
            text(bpm,868,y+2,14,white,66,.left,true)
            text(key,868,y+20,12,muted,66)
            let outward=j+1<setRows.count && moveNames.indices.contains(row.style)
            let move=outward ? row.transitionTitle.uppercased():"FADE OUT"
            let editable=outward && transportReady
            let slot=R(x:943,y:y,width:356,height:37)
            pressFace(slot){
                let review=outward ? row.inspection:nil
                text(move+(editable ? "  ▾":""),950,y+2,13,accent ? gold:deck,review==nil ? 337:264,.left,true)
                if let review {
                    let tint=review.label==nil ? deck:gold
                    for (j,v) in review.profile.enumerated() {
                        let h=Double(v)*12+1
                        box(R(x:1232+Double(j)*3,y:y+10-h/2,width:2,height:h),tint)
                    }
                }
                let note=review?.label.map{$0+" • "} ?? ""
                text(note+row.reason,950,y+19,12,note.isEmpty ? muted:gold,350)
            }
            if editable {
                hits.append((slot,{[unowned self] in
                    self.showMoves(at:NSPoint(x:950,y:y+16),row:j)
                }))
            }
            if outward {
                setKey(preview ? "■ STOP":"▶ LISTEN",R(x:1310,y:y+4,width:76,height:29),
                       ink:preview ? gold:white,lit:preview,enabled:preview || transportReady,size:12){[unowned self] in
                    self.previewSetRow(j)
                }
            }
        }
    }

    private func candidateRows(_ top:Double,_ first:Int,_ tracks:[Track]) {
        for (name,x) in [("PIN",382.0),("TRACK",425),("ARTIST",785),("GENRES",1005),("BPM",1251),("LENGTH",1323)] {
            text(name,x,top+1,11,muted,150)
        }
        for (j,t) in tracks.enumerated().dropFirst(first).prefix(tracksPerPage) {
            let y=top+19+Double(j-first)*38
            box(R(x:370,y:y,width:1030,height:37),j%2==0 ? color(0x232527):consoleColor)
            let role=setPins.role(t.key)
            let label=role == .first ? "IN":role == .last ? "END":role==nil ? "+":"✓"
            setKey(label,R(x:376,y:y+4,width:39,height:29),ink:role==nil ? white:gold,
                   lit:role != nil,enabled:!preparingSet,size:label.count==1 ? 16:11){[unowned self] in
                self.setPin(role==nil ? .include:.remove,for:t)
            }
            text(t.title,425,y+9,15,role==nil ? white:gold,348)
            text(t.genre,785,y+10,14,muted,205)
            text(t.crates.joined(separator:" + "),1005,y+10,13,muted,238)
            text(t.bpm>0 ? String(format:"%.1f",t.bpm):"—",1251,y+10,14,blue,65,.left,true)
            text(lengths[t.index].map(timeString) ?? "—",1323,y+10,14,muted,62,.left,true)
        }
    }

    func drawSet(_ top:Double) {
        let total=setRows.last?.end ?? 0
        var elapsed:Double?
        if performingSet,setRows.indices.contains(setIndex){
            elapsed=setTime.map{clamp($0,0,total)}
        }
        box(R(x:0,y:top,width:1400,height:bounds.height-top),color(0x161719))
        surface(R(x:0,y:top,width:setShelf,height:bounds.height-top),color(0x313233),color(0x242527))
        line(setShelf,top,setShelf,bounds.height,bg,3)
        // Crate and genre filters can inspect the metadata of every local track.
        // Resolve them once per frame and only before a performance exists.
        let candidates=setRows.isEmpty ? eligibleTracks:[]
        var pool=SetPool(candidates.count,eligibleSeconds(candidates),0,0,0)
        for track in candidates {
            if track.analysis != nil && track.bpm>0 {pool.grids+=1}
            if track.splittable {pool.splits+=1}
            if transcripts[track.index]?.isEmpty==false {pool.words+=1}
        }
        setupControls(top,pool)
        setHeader(top,total,elapsed,pool)
        setOverview(top+40,total,elapsed,pool)
        let count=setRows.isEmpty ? candidates.count:setRows.count
        let last=max(0,count-1)/tracksPerPage
        let page=min(last,max(0,setPage)),first=page*tracksPerPage
        if !setRows.isEmpty {timelineRows(top+77,first)}
        else if !candidates.isEmpty {candidateRows(top+77,first,candidates)}

        let status:String
        if preparingSet {status=paceDetail}
        else if !performingSet && !setRows.isEmpty && !transportReady {
            status=loading.isEmpty ? "Pause both decks before listening to a transition or starting the set.":"Loading decks…"
        } else if setRows.isEmpty && (setStatus.isEmpty || setStatus=="Choose genres and length") {status=paceDetail}
        else {status=setStatus}
        let foot=bounds.height-32
        line(370,foot,1400,foot,border)
        let offscreen=elapsed != nil && setIndex/tracksPerPage != page
        let showLegend = !offscreen && !preparingSet && !setRows.isEmpty && status.count<=46
        text(status,384,foot+9,13,muted,showLegend ? 351:602)
        if offscreen {
            setKey("ON AIR",R(x:995,y:foot+3,width:90,height:26),ink:mint){[unowned self] in self.followSetTrack()}
        } else if showLegend {
            let requestsReady = !performingSet && !requests.approvals.isEmpty
            text(requestsReady ? "Right-click a track for approved requests":"Click a bar to browse or a move to edit",
                 741,foot+9,13,requestsReady ? gold:muted,337,.right)
        }
        if count>0 {
            text("\(first+1)–\(min(first+tracksPerPage,count))  /  \(count)",1090,foot+9,13,muted,139,.right,true)
        }
        if last>0 {
            setKey("‹",R(x:1245,y:foot+3,width:42,height:26),enabled:page>0,size:18){[unowned self] in self.setPage=page-1}
            text("\(page+1) / \(last+1)",1290,foot+9,13,white,50,.center,true)
            setKey("›",R(x:1344,y:foot+3,width:42,height:26),enabled:page<last,size:18){[unowned self] in self.setPage=page+1}
        }
    }
}
