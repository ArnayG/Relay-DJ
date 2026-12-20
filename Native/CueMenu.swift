import AppKit

extension Booth {
    /// The overview hit regions mirror the two strips in drawReadout.
    /// On the scrolling lanes, use the heard playhead rather than an
    /// arbitrary location in the other deck's overview.
    func cueMenu(at point:NSPoint)->NSMenu? {
        guard (97..<224).contains(point.y),point.x>=0,point.x<1400 else{return nil}
        let overview=point.y<121
        let i=overview ? (point.x<700 ? 0:1):(point.y<174 ? 0:1)
        guard let track=decks[i].track,track.file != nil,track.analysis != nil else{return nil}
        let d=decks[i]
        let menu=NSMenu(title:"Mark a drop")
        func add(_ name:String,_ at:Double?) {
            let item=menu.addItem(withTitle:name,action:#selector(applyDropMarker(_:)),keyEquivalent:"")
            item.target=self
            item.representedObject=MarkerPosition(deck:i,key:track.key,position:at)
        }
        let heard=clamp(d.heardPosition,0,d.duration-1/rate)
        menu.addItem(withTitle:(i==0 ? "A   ":"B   ")+track.title,action:nil,keyEquivalent:"")
        if overview {
            let pos=clamp((point.x-Double(i)*700-14)/670*d.duration,0,d.duration-1/rate)
            let mark=track.bpm>0 ? clamp(d.grid+((pos-d.grid)/d.beat).rounded()*d.beat,0,d.duration-1/rate):pos
            add("Mark drop here   "+timeString(mark),mark)
        }
        add("Mark drop at playhead   "+timeString(heard),heard)
        appendAlternates(menu,i)
        if CueLibrary.shared.correctedDrop(track) != nil {
            menu.addItem(.separator())
            add("Restore detected marker",nil)
        }
        menu.addItem(.separator())
        let grid=menu.addItem(withTitle:"Edit beat grid…",action:#selector(showBeatGrid(_:)),keyEquivalent:"")
        grid.target=self;grid.tag=i;grid.representedObject=track.key
        return menu
    }
    @objc private func showBeatGrid(_ sender:NSMenuItem){
        guard decks.indices.contains(sender.tag),sender.representedObject as? String==decks[sender.tag].track.key else{return}
        editGrid(sender.tag)
    }
    private struct MarkerPosition {
        let deck:Int,key:String,position:Double?
    }
    @objc private func applyDropMarker(_ sender:NSMenuItem){
        guard let m=sender.representedObject as? MarkerPosition,
              let t=decks[m.deck].track,t.key==m.key else{return}
        setDropMarker(t,m.position)
    }

    func setDropMarker(_ t:Track,_ at:Double?) {
        let cues=CueLibrary.shared
        let prior=cues.correctedDrop(t)
        guard prior != at else{return}
        if let at {
            guard let duration=t.analysis?.seconds,at.isFinite,at>=0,at<duration else{return}
        }
        undoManager?.registerUndo(withTarget:self){$0.setDropMarker(t,prior)}
        undoManager?.setActionName("Change drop marker")
        cues.setCorrection(t,at)
        for i in decks.indices where decks[i].track.key==t.key {installCues(i)}
        rank()
        message=at.map{"Drop saved at "+timeString($0)+" • manual cues preserved"} ?? "Restored detected marker"
        needsDisplay=true
    }
}
