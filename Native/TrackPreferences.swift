import AppKit

extension Track {
    // Locally supplied songs start in the familiar pool. A star can promote
    // a discovery to it without relying on a streaming or popularity service.
    var discovery:Bool {file?.deletingLastPathComponent().lastPathComponent=="Party"}
}
extension Booth {
    var availableTracks:[Track] {library.filter{!hiddenTracks.contains($0.key)}}

    func updateRequestLibrary(){
        func songs(_ tracks:[Track])->[RequestSong] {
            tracks.compactMap{t in
                guard let file=t.file else{return nil}
                return RequestSong(id:t.index,title:t.title,artist:t.genre,localKey:t.key,
                                   localStamp:t.analysis?.stamp ?? TrackAnalysis.stamp(file))
            }
        }
        requests.updateLibrary(songs(availableTracks),hidden:songs(library.filter{hiddenTracks.contains($0.key)}))
    }
    func setHidden(_ track:Track,_ hide:Bool) {
        guard track.file != nil,hiddenTracks.contains(track.key) != hide else{return}
        var updated=hiddenTracks
        if hide {updated.insert(track.key)} else {updated.remove(track.key)}
        do {
            let data=try JSONEncoder().encode(updated.sorted())
            try data.write(to:dataRoot.appendingPathComponent("hidden-tracks.json"),options:.atomic)
        }catch{message="Couldn't save music preferences";return}
        hiddenTracks=updated
        if hide,setPins.keys.contains(track.key) {setPins.apply(.remove,to:track.key)}
        updateRequestLibrary()
        if hide,preparingSet {stopBuilding();setStatus="Song hidden • rebuild to update the set"}
        if hide,let plan=later,decks[1-plan.from].track.key==track.key {clearLater()}
        scroll=min(scroll,max(0,recordCount-page))
        rank();needsDisplay=true
        message=hide ? "Hidden • "+track.title:"Restored • "+track.title
        if hide && setRows.contains(where:{$0.track.key==track.key}) {
            setStatus="Hidden from future sets • rebuild to replace it in a new copy"
        }else if showSet {setStatus=message}
    }
    private func preferenceItem(_ t:Track,hide:Bool)->NSMenuItem {
        let name=hide ? "Hide from library, suggestions and future sets":t.title+"   —   "+t.genre
        let item=NSMenuItem(title:name,action:#selector(changeHidden(_:)),keyEquivalent:"")
        item.target=self;item.tag=t.index;item.representedObject=hide
        return item
    }
    @objc private func changeHidden(_ sender:NSMenuItem) {
        guard library.indices.contains(sender.tag),let hide=sender.representedObject as? Bool else{return}
        setHidden(library[sender.tag],hide)
    }
    private func hiddenMenu()->NSMenu {
        let menu=NSMenu(title:"Restore Hidden Songs")
        for t in library where hiddenTracks.contains(t.key) {menu.addItem(preferenceItem(t,hide:false))}
        if menu.items.isEmpty {menu.addItem(withTitle:"No hidden songs",action:nil,keyEquivalent:"")}
        return menu
    }
    @objc func showHiddenMenu() {
        hiddenMenu().popUp(positioning:nil,at:NSPoint(x:20,y:libraryTop+34),in:self)
    }
    override func menu(for event:NSEvent)->NSMenu? {
        let p=convert(event.locationInWindow,from:nil)
        return cueMenu(at:p) ?? libraryMenu(at:p)
    }
    func libraryMenu(at p:NSPoint)->NSMenu? {
        guard p.x>=0,p.x<1400,p.y>=libraryTop else{return nil}
        var candidate:Track?,setSlot:Int?
        if showSet && assist {
            let y=p.y-libraryTop-130
            if p.x>368,y>=0,y<CGFloat(tracksPerPage)*38 {
                let pool=setRows.isEmpty ? eligibleTracks:setRows.map(\.track)
                let i=tracksPerPage*min(setPage,max(0,pool.count-1)/tracksPerPage)+Int(y/38)
                if pool.indices.contains(i){
                    candidate=pool[i]
                    if !setRows.isEmpty {setSlot=i}
                }
            }
        }else if assist && p.x>859 {
            let shown=visiblePicks()
            if let i=shown.indices.first(where:{pickRowRect($0).contains(p)}) {candidate=shown[i].track}
        }else if p.y>=libraryTop+50 {
            let rows=visibleTracks,index=scroll+Int((p.y-libraryTop-50)/20)
            if index<scroll+page && rows.indices.contains(index){candidate=rows[index]}
        }
        let menu=NSMenu()
        if let t=candidate,t.file != nil {
            menu.addItem(withTitle:t.title+"   —   "+t.genre,action:nil,keyEquivalent:"")
            let option=menu.addItem(withTitle:FilmLibrary.shared.contains(t) ? "Preview video…":"Preview light show…",
                                    action:#selector(showRehearsals(_:)),keyEquivalent:"")
            option.target=self;option.representedObject=t.key
            filmOption(menu,track:t)
            appendPinChoices(t,to:menu)
            if let setSlot {appendSetRequests(to:menu,at:setSlot)}
            if assist && !showSet && p.x>859 {appendPickMoves(to:menu,track:t,at:p)}
            let genres=menu.addItem(withTitle:"Genres",action:nil,keyEquivalent:"")
            genres.submenu=genreTagMenu(t)
            menu.addItem(preferenceItem(t,hide:!hiddenTracks.contains(t.key)))
            if !setRows.isEmpty && showSet && !performingSet && !preparingSet && !hiddenTracks.contains(t.key) {
                let new=menu.addItem(withTitle:"Hide and rebuild as a new set",action:#selector(hideAndRebuild(_:)),keyEquivalent:"")
                new.target=self;new.tag=t.index
            }
            menu.addItem(.separator())
        }
        let restore=menu.addItem(withTitle:"Restore Hidden Songs",action:nil,keyEquivalent:"")
        restore.submenu=hiddenMenu()
        return menu
    }
    @objc private func hideAndRebuild(_ sender:NSMenuItem){
        guard library.indices.contains(sender.tag),!performingSet,!preparingSet else{return}
        let track=library[sender.tag]
        setHidden(track,true)
        if hiddenTracks.contains(track.key){buildSet()}
    }
}
