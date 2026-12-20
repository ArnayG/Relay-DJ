import AppKit

struct MoveBank {
    let title:String,indices:Range<Int>
    static let banks=[Self(title:"Edits",indices:0..<10),
                      Self(title:"Live desk",indices:10..<16),
                      Self(title:"Loops + FX",indices:16..<20),
                      Self(title:"Club",indices:20..<26),
                      Self(title:"Remix",indices:26..<32),
                      Self(title:"Stems + pads",indices:32..<moveNames.count)]
    static func index(_ style:Int)->Int {banks.firstIndex{$0.indices.contains(style)} ?? 0}
}

extension Booth {
    @objc private func chooseFromMenu(_ item:NSMenuItem) {
        guard moveNames.indices.contains(item.tag) else{return}
        if let index=item.representedObject as? Int {
            reviseTransition(index,kind:item.tag)
        }else{choose(item.tag)}
    }
    func transitionMenu(_ row:Int?=nil)->NSMenu {
        let menu=NSMenu()
        menu.autoenablesItems=false
        let current=row.map{setRows[$0].style} ?? style
        if let i=row {
            menu.addItem(withTitle:"Mix \(i+1)   /   Keeps timings and saves a copy",action:nil,keyEquivalent:"").isEnabled=false
        }
        for bank in MoveBank.banks {
            let options=bank.indices.filter { kind in
                guard let i=row else{return true}
                return kind==current || setRows[i].accepts(kind,to:setRows[i+1])
            }
            guard !options.isEmpty else{continue}
            if !menu.items.isEmpty {menu.addItem(.separator())}
            menu.addItem(withTitle:bank.title.uppercased(),action:nil,keyEquivalent:"").isEnabled=false
            for n in options {
                let title=moveNames[n]+"     ·     "+moveSteps[n]
                let item=menu.addItem(withTitle:title,action:#selector(chooseFromMenu(_:)),keyEquivalent:"")
                item.indentationLevel=1;item.tag=n;item.target=self
                if let i=row {item.representedObject=i}
                if n==current {item.state = .on}
            }
        }
        return menu
    }
    func showMoves(at position:NSPoint,row:Int?=nil) {
        guard assist,!isBusy,!performingSet else{return}
        if let i=row {
            guard setRows.indices.contains(i),setRows.indices.contains(i+1),!preparingSet else{return}
        }
        let menu=transitionMenu(row)
        let current=row.map{setRows[$0].style} ?? style
        let item=menu.items.first{$0.tag==current && $0.action != nil}
        menu.popUp(positioning:item,at:position,in:self)
    }
}
