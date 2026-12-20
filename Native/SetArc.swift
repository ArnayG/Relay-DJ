import AppKit

// The requested shape describes the room over the whole set. It is
// independent of how much of each song the DJ wants to play.
enum SetArc:String,Codable,CaseIterable {
    case open,steady,climb
    var title:String {
        switch self {
        case .open:return "Open format"
        case .steady:return "Steady groove"
        case .climb:return "Build to peak"
        }
    }
    var detail:String {
        switch self {
        case .open:return "Move between grooves, with space for a familiar hook"
        case .steady:return "Stay near a shared tempo and favor longer blends"
        case .climb:return "Start lower and save the biggest lifts for the end"
        }
    }
    var run:Int {self == .steady ? 10:self == .open ? 4:5}
}

struct SetCurve {
    let arc:SetArc
    let low,center,high:Double
    init(_ arc:SetArc,tempos:[Double]) {
        self.arc=arc
        // Avoid planning a 128 BPM peak for a crate of 90 BPM hip-hop.
        let ticks=tempos.filter{(65...176).contains($0)}.sorted()
        func quantile(_ fraction:Double,_ fallback:Double)->Double {
            guard !ticks.isEmpty else{return fallback}
            return ticks[Int((Double(ticks.count-1)*fraction).rounded())]
        }
        low=quantile(0.18,99);center=quantile(0.55,120);high=quantile(0.85,130)
    }
    func target(_ p:Double)->(bpm:Double,energy:Double) {
        let phase=clamp(p)
        switch arc {
        case .steady:
            return (center,0.74+0.052*sin(pi*phase))
        case .climb:
            return (low+(high-low)*(0.5-0.5*cos(pi*phase)),0.645+0.215*phase)
        case .open:
            // A second run starts near the lower end of the selected
            // catalog, then climbs into the last group of records.
            let wave=phase<0.48 ? 0.10+0.80*phase/0.48 : 0.04+0.96*(phase-0.48)/0.52
            return (low+(high-low)*wave,0.70+0.115*wave+0.035*sin(phase*6*pi))
        }
    }
}

// Cache the expensive crate, history and alternate-edition filters. The
// mixer can redraw forty times per second while the chooser stays open.
final class SetPoolCache {
    private var revision = -1,party=false,fresh=false,video=false,filmRevision = -1
    private var pool=[Track](),results=[Set<String>:[Track]]()
    func eligible(_ booth:Booth,_ genres:Set<String>)->[Track] {
        let generation=booth.setVideoOnly ? FilmLibrary.shared.generation:0
        if revision != booth.records.filterRevision || party != booth.partyOnly || fresh != booth.skipPlayed ||
           video != booth.setVideoOnly || filmRevision != generation {
            video=booth.setVideoOnly;filmRevision=generation
            revision=booth.records.filterRevision;party=booth.partyOnly;fresh=booth.skipPlayed
            results.removeAll(keepingCapacity:true)
            let played=Set(booth.library.lazy.filter{booth.played.contains($0.key)}.map{$0.song.record})
            pool=booth.crate.filter{t in
                t.file != nil && (booth.lengths[t.index] ?? 0)>40 && (!fresh || !played.contains(t.song.record)) &&
                (!video || FilmLibrary.shared.contains(t))
            }
        }
        if let hit=results[genres] {return hit}
        var entries=[Track](),bySong=[String:Int]()
        func rank(_ t:Track)->Int {
            let selected=t.crates.filter{genres.contains($0)}.count
            if booth.setPins.keys.contains(t.key) {return 10000}
            return selected*8+(booth.starred.contains(t.key) ? 4:0)+(t.splittable ? 2:0)+(t.analysis == nil ? 0:1)
        }
        for t in pool where genres.isEmpty || !genres.isDisjoint(with:t.crates) {
            let song=t.song.record
            if let old=bySong[song] {
                if rank(t)>rank(entries[old]) {entries[old]=t}
            }else{
                bySong[song]=entries.count;entries.append(t)
            }
        }
        if results.count>=12 {results.removeAll(keepingCapacity:true)}
        results[genres]=entries
        return entries
    }
}

extension Booth {
    func setArcMenu(at point:NSPoint) {
        guard !preparingSet,!performingSet else{return}
        let menu=NSMenu()
        for (i,option) in SetArc.allCases.enumerated(){
            let item=NSMenuItem(title:option.title,action:#selector(changeSetArc(_:)),keyEquivalent:"")
            item.target=self;item.state=option==setArc ? .on:.off;item.tag=i;item.toolTip=option.detail
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let history=NSMenuItem(title:"Skip songs played tonight",action:#selector(changeSetArc(_:)),keyEquivalent:"")
        history.state=skipPlayed ? .on:.off;history.target=self;history.tag = -1
        menu.addItem(history)
        menu.addItem(withTitle:"Must play (\(setPins.keys.count))",action:nil,keyEquivalent:"").submenu=pinMenu()
        menu.popUp(positioning:nil,at:point,in:self)
    }
    @objc private func changeSetArc(_ sender:NSMenuItem) {
        guard !preparingSet,!performingSet else{return}
        if sender.tag == -1 {
            skipPlayed.toggle()
        }else if SetArc.allCases.indices.contains(sender.tag) {
            let arc=SetArc.allCases[sender.tag]
            guard arc != setArc else{return}
            setArc=arc
        }else{return}
        clearSet()
        setStatus=setArc.detail
        needsDisplay=true
    }
}
