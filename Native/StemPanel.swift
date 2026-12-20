import AppKit

extension Booth {
    enum StemAction {case toggle(Int),solo(Int),instrumental,reset}
    func touchStem(_ side:Int,_ action:StemAction) {
        guard decks.indices.contains(side),!loading.contains(side),allowTransportTouch() else{return}
        let d=decks[side],bank=d.stems
        guard bank.ready else{splitDecks([side]);return}
        if d.running && !bank.scheduled {message="Stems ready on the next play";return}
        if previewSetIndex==nil && audition.monitoring==nil && (listening || audition.isPlaying) {stopListen()}
        active=side
        switch action {
        case .toggle(let i):bank.toggle(i)
        case .solo(let i):bank.isolate(i)
        case .instrumental:bank.instrumental()
        case .reset:bank.set(StemRack.all)
        }
        if assist && !chosen {recommend()}
        let parts=StemRack.labels.indices.compactMap{bank.values[$0]>0.01 ? StemRack.labels[$0]:nil}
        let name=bank.solo.map{"Solo "+StemRack.labels[$0]} ?? (parts.count==4 ? "Full mix":parts.isEmpty ? "All stems muted":parts.joined(separator:" + "))
        message=(side==0 ? "A   /   ":"B   /   ")+name
    }
    func stemStrip(_ i:Int,_ x:Double){
        let d=decks[i],c=colors[i],bank=d.stems
        let ready=bank.ready && !loading.contains(i),on=bank.values
        let y=508.0
        if !ready && d.track.file != nil && !loading.contains(i) {
            let tag=i==0 ? "A":"B",waiting=splits.requested.contains(d.track.key)
            let failed=splits.failed.contains(d.track.key)
            let task=failed ? "RETRY "+tag:waiting ? "QUEUED  "+tag:"SPLIT  "+tag
            button(task,R(x:x+10,y:y,width:97,height:26),c,waiting,12){[unowned self] in
                self.splitDecks([i])
            }
            let detail=failed ? "Check the audio file or prepare again":waiting ? "Preparing "+d.track.title:
                "Separate vocals, drums, bass and backing"
            text(detail,x+116,y+6,12,waiting ? gold:muted,328)
            return
        }
        for j in 0..<4 {
            let left=x+11+Double(j)*82
            let r=R(x:left,y:y,width:57,height:26)
            let ink=ready && on[j]>0.05 ? c:muted
            pressFace(r){
                keycap(r,fill:ready && on[j]>0.05 ? color(0x303338):color(0x242527))
                if ready {box(R(x:left+4,y:y+2,width:49*on[j],height:2),ink)}
                label(StemRack.labels[j].uppercased(),r.offsetBy(dx:0,dy:1),11,ready && on[j]>0.05 ? white:color(0x989896))
            }
            hits.append((r,{[unowned self] in
                self.touchStem(i,NSEvent.modifierFlags.contains(.option) ? .solo(j):.toggle(j))
            }))
            button("S",R(x:left+58,y:y,width:20,height:26),gold,bank.solo==j,11){[unowned self] in self.touchStem(i,.solo(j))}
        }
        button("NO VOX",R(x:x+341,y:y,width:58,height:26),gold,on==[0,1,1,1],11){[unowned self] in self.touchStem(i,.instrumental)}
        button("ALL",R(x:x+402,y:y,width:42,height:26),c,ready && !bank.changed,11){[unowned self] in self.touchStem(i,.reset)}
    }
}
