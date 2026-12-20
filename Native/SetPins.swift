import AppKit

/// Explicit choices for the next build. Keep the precise recording, including
/// the version chosen by the DJ. Saved performances already contain their audio
/// and order. Changing pins does not rewrite them or mark anything as played.
struct SetPins {
    enum Role:Int {case include,first,last,remove}
    private(set) var keys=Set<String>()
    private(set) var opener:String?,closer:String?

    mutating func apply(_ role:Role,to key:String) {
        if opener==key {opener=nil}
        if closer==key {closer=nil}
        switch role {
        case .remove:keys.remove(key);return
        case .include:break
        case .first:opener=key
        case .last:closer=key
        }
        keys.insert(key)
    }
    func role(_ key:String)->Role? {
        if opener==key {return .first}
        if closer==key {return .last}
        return keys.contains(key) ? .include:nil
    }
}

extension Booth {
    func setPin(_ role:SetPins.Role,for t:Track) {
        guard !preparingSet,!performingSet,t.file != nil,!hiddenTracks.contains(t.key) else{return}
        // Two editions of one song have a single place in a set.
        for other in library where other.key != t.key && other.song.record==t.song.record && setPins.keys.contains(other.key) {
            setPins.apply(.remove,to:other.key)
        }
        setPins.apply(role,to:t.key)
        let what:String
        switch role {
        case .include:what="Must play"
        case .first:what="Open with"
        case .last:what="Close with"
        case .remove:what="Removed"
        }
        message=what+" • "+t.title+"  /  "+String(setPins.keys.count)+" pinned"
        if showSet {setStatus=message+(setRows.isEmpty ? "":" • Rebuild to apply")}
        needsDisplay=true
    }

    func appendPinChoices(_ t:Track,to menu:NSMenu){
        guard !performingSet,!preparingSet,!hiddenTracks.contains(t.key),t.file != nil else{return}
        let group=NSMenu()
        let title=setPins.keys.contains(t.key) ? "Must play ✓":"Next set"
        menu.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=group
        addRoles(t,to:group)
    }

    private func addRoles(_ t:Track,to group:NSMenu) {
        let current=setPins.role(t.key)
        for (label,role) in [("Must play",SetPins.Role.include),("Open with this",.first),("Close with this",.last),("Remove from must play",.remove)] {
            if role == .remove && current==nil {continue}
            let item=group.addItem(withTitle:label,action:#selector(applyPin(_:)),keyEquivalent:"")
            item.target=self;item.tag=role.rawValue;item.representedObject=t.key
            item.state=current==role ? .on:.off
        }
    }
    @objc private func applyPin(_ sender:NSMenuItem){
        guard let key=sender.representedObject as? String,let t=library.first(where:{$0.key==key}),
              let role=SetPins.Role(rawValue:sender.tag) else{return}
        setPin(role,for:t)
    }
    @objc private func clearPins(){
        guard !performingSet,!preparingSet else{return}
        setPins=SetPins()
        message="Must play cleared";setStatus=message
        needsDisplay=true
    }

    func pinMenu()->NSMenu {
        let menu=NSMenu(title:"Next performance")
        menu.addItem(withTitle:"Use + to include a song. Right-click to set the opener or closer.",action:nil,keyEquivalent:"")
        guard !setPins.keys.isEmpty else{return menu}
        let inPool=Set(eligibleTracks.map(\.key))
        menu.addItem(.separator())
        let group=library.filter{setPins.keys.contains($0.key)}
        func order(_ t:Track)->Int {t.key==setPins.opener ? 0:t.key==setPins.closer ? 2:1}
        for t in group.sorted(by:{(order($0),$0.title)<(order($1),$1.title)}) {
            let flag=inPool.contains(t.key) ? "":"   •   Outside current filter"
            let prefix=["OPEN    ","","CLOSE    "][order(t)]
            let item=menu.addItem(withTitle:prefix+t.title+"  /  "+t.genre+flag,action:nil,keyEquivalent:"")
            let choices=NSMenu()
            addRoles(t,to:choices);item.submenu=choices
        }
        menu.addItem(.separator())
        menu.addItem(withTitle:"Clear must play",action:#selector(clearPins),keyEquivalent:"").target=self
        return menu
    }

    func missingPin(_ pool:[Track])->String? {
        guard !setPins.keys.isEmpty else{return nil}
        let have=Set(pool.map(\.key))
        guard let missing=setPins.keys.subtracting(have).sorted().first else{return nil}
        guard let t=library.first(where:{$0.key==missing}) else{return "Unavailable pinned track • remove it in Must Play"}
        if skipPlayed,library.contains(where:{$0.song.record==t.song.record && played.contains($0.key)}){
            return t.title+" was played • allow encores or unpin"
        }
        if setVideoOnly,!FilmLibrary.shared.contains(t) {return t.title+" has no matched video • clear Video or unpin"}
        if !setGenres.isEmpty,setGenres.isDisjoint(with:t.crates) {return t.title+" • change genres or unpin"}
        if partyOnly && !partyTracks.contains(where:{$0.key==missing}) {return t.title+" • select All Tracks or unpin"}
        return t.title+" is unavailable • check the local file and analysis or unpin"
    }
}

extension Booth {
    func checkPins(_ shot:(NSView,String)->Void)throws {
        guard CommandLine.arguments.contains("--check") else{return}
        let previous=played
        defer{played=previous}
        played=[];setGenres=[];partyOnly=true;skipPlayed=true
        openSetPanel();clearSet()
        let pool=eligibleTracks.filter{$0.analysis != nil}
        guard pool.count>=12 else{throw BuildFailure("Must play check needs 12 local songs")}
        let group=Array(pool.prefix(12))
        let opening=group[0],middle=group[2],closing=group[4]
        func require(_ ok:Bool,_ why:String)throws {
            if !ok {throw BuildFailure("Must play • "+why)}
        }
        shot(self,"BeforePins")
        let toggle=NSPoint(x:390,y:libraryTop+144)
        guard let hit=hits.last(where:{$0.0.contains(toggle)}) else{throw BuildFailure("Missing +")}
        hit.1()
        try require(setPins.keys.count==1,"button hit")
        clearPins()
        setPin(.first,for:opening)
        setPin(.last,for:closing)
        setPin(.include,for:middle)
        try require(setPins.keys.count==3 && missingPin(pool)==nil,"eligibility")
        shot(self,"MustPlay")
        let program=group.map(\.key)
        var checks=0
        for length in [5,30,60] {
            for arc in SetArc.allCases {
                for seed:UInt64 in [7,62,831] {
                    let order=SetOrder(pool,lengths:lengths,genres:[],pace:SetPace(0),seconds:Double(length*60),
                        seed:seed,arc:arc,pins:setPins,recent:[program])
                    let built=try order.plan{false}
                    try require(built.first?.key==opening.key && built.last?.key==closing.key,"bookends")
                    try require(built.filter{$0.key==middle.key}.count==1 && Set(built.map(\.key)).count==built.count,"interior and duplicates")
                    checks+=1
                }
            }
        }
        var bad=SetOrder(pool.filter{$0.index != opening.index},lengths:lengths,genres:[],pace:SetPace(0),seconds:1800,seed:9,pins:setPins)
        var denied=false
        do {_=try bad.plan{false}}catch is BuildFailure {denied=true}
        try require(denied,"ineligible pin")
        played=[opening.key];try require(missingPin(eligibleTracks) != nil,"already played")
        skipPlayed=false;try require(missingPin(eligibleTracks)==nil,"encore")
        played=[];skipPlayed=true
        setPin(.include,for:group[7])
        bad=SetOrder(pool,lengths:lengths,genres:[],pace:SetPace(0),seconds:300,seed:9,pins:setPins)
        denied=false
        do {_=try bad.plan{false}}catch is BuildFailure {denied=true}
        try require(denied,"too many pins")
        setPin(.last,for:opening)
        try require(setPins.opener==nil && setPins.closer==opening.key && setPins.keys.contains(closing.key),"changing roles")
        clearPins()
        let reference=try SetOrder(pool,lengths:lengths,genres:[],pace:SetPace(0),seconds:1800,seed:32).plan{false}
        let alternate=try SetOrder(pool,lengths:lengths,genres:[],pace:SetPace(0),seconds:1800,seed:32,recent:[reference.map(\.key)]).plan{false}
        try require(reference.first?.key != alternate.first?.key && reference.last?.key != alternate.last?.key,"fresh beginning and finish")
        print("Must play passed •",checks,"plans, openers, closers, inclusion, duplicate protection, unavailable, played, capacity and roles")
        print("Same seed rebuild •",Set(reference.map(\.key)).subtracting(alternate.map(\.key)).count,"new tracks out of",reference.count)
    }
}
