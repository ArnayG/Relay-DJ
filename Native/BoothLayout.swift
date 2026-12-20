import AppKit

/// The board has one physical scale on both axes. Fixed control coordinates
/// keep every audio gesture unchanged. New space belongs to actual controls
/// on its sides, or to extra browser rows below it.
enum BoothLayout {
    static func canvas(_ size:NSSize)->R {
        guard size.width>0,size.height>0 else{return R(x:0,y:0,width:1400,height:980)}
        let aspect=size.width/size.height
        if aspect<1.54 {
            return R(x:0,y:0,width:1400,height:1400/aspect)
        }
        let width=max(1578,aspect*980)
        let spare=width-1400
        let left = spare<535 ? spare:min(345,max(202,(spare*0.39).rounded()))
        return R(x:-left,y:0,width:width,height:width/aspect)
    }
}

/// Cached browser counts. There is no disk access or library-wide search
/// on a normal display tick. Rows refer back to live track IDs.
final class RecordNavigator {
    private var revision:Int?
    private var crates=[(RecordFilter,Int)]()
    private var saved=[Int](),ready=[Int](),recent=[Int]()
    private var crateStart=0,listStart=0
    private var crateLimit=0,listLimit=0
    private var listMode=0
    private var currentFilter:RecordFilter?

    private func update(_ b:Booth){
        if revision==b.records.filterRevision {return}
        let tracks=b.availableTracks.filter{$0.file != nil}
        let party=b.partyTracks.filter{$0.file != nil}
        var counts=[String:Int]()
        for t in tracks {for genre in t.crates {counts[genre,default:0]+=1}}
        counts[RecordFilter.all.key]=tracks.count
        counts[RecordFilter.party.key]=party.count
        crates=RecordFilter.options(tracks).map{($0,counts[$0.key] ?? 0)}
        saved=tracks.filter{b.starred.contains($0.key)}.map(\.index)
        ready=party.filter{!b.played.contains($0.key)}.map(\.index)
        recent=tracks.filter{b.played.contains($0.key)}.map(\.index)
        revision=b.records.filterRevision
    }

    func scroll(_ b:Booth,_ at:NSPoint,_ delta:Double){
        guard delta != 0 else{return}
        let step=delta>0 ? -1:1
        if at.x<0 {crateStart=min(crateLimit,max(0,crateStart+step))}
        else {listStart=min(listLimit,max(0,listStart+step))}
        b.needsDisplay=true
    }

    func draw(_ b:Booth){
        update(b)
        if b.bounds.minX < -1 {navigation(b,b.bounds.minX,-b.bounds.minX,b.bounds.height)}
        let right=b.bounds.maxX-1400
        if right>1 {sideList(b,1400,right,b.bounds.height)}
    }

    private func navigation(_ b:Booth,_ x:Double,_ w:Double,_ h:Double){
        let locked=b.showSet && (b.performingSet || b.preparingSet)
        box(R(x:x,y:0,width:w,height:h),color(0x18191a))
        surface(R(x:x,y:0,width:w,height:46),color(0x393a3b),color(0x212223))
        text("BROWSE",x+14,14,15,white,w-79)
        b.button("•••",R(x:-54,y:8,width:44,height:30),muted,false,12){[unowned b] in
            b.recordMenu().popUp(positioning:nil,at:NSPoint(x:x+9,y:43),in:b)
        }
        let step=28.0
        let n=min(crates.count,max(3,Int((h-304)/step)))
        let bottom=54+step*Double(n)
        crateLimit=max(0,crates.count-n)
        if currentFilter != b.displayedChoice {
            currentFilter=b.displayedChoice
            if let row=crates.firstIndex(where:{$0.0==currentFilter}) {
                crateStart=max(0,min(row,max(crateStart,row-n+1)))
            }
        }
        crateStart=min(crateStart,crateLimit)
        func row(_ f:RecordFilter,_ count:Int,_ y:Double){
            let rect=R(x:x+1,y:y,width:w-3,height:step-1)
            let selected=b.displayedChoice==f
            let accent=f == .party ? gold : f == .missing ? red : (f == .all ? white:muted)
            b.pressFace(rect){
                if selected {box(rect,color(0x383b3c));box(R(x:x,y:y,width:4,height:rect.height),gold)}
                if f.genre == nil {
                    box(R(x:x+12,y:y+8,width:13,height:10),accent,1)
                    line(x+13,y+7,x+18,y+7,accent,2)
                }else{
                    line(x+16,y+8,x+16,y+14,border)
                    line(x+16,y+14,x+23,y+14,border)
                }
                text(f.title,x+32,y+5,f.key==RecordFilter.iconic && w<217 ? 12:14,selected ? gold:(locked ? muted:white),w-78)
                text(String(count),-47,y+6,13,selected ? gold:muted,34,.right,true)
            }
            if !locked {
                b.hits.append((rect,{[unowned b] in b.changeRecords(f)}))
            }
        }
        for (j,pair) in crates.dropFirst(crateStart).prefix(n).enumerated(){
            row(pair.0,pair.1,54+Double(j)*step)
        }
        if crateLimit>0 {
            let span=Double(n)*step,length=max(12,span*Double(n)/Double(crates.count))
            box(R(x:-7,y:54+(span-length)*Double(crateStart)/Double(crateLimit),width:4,height:length),muted,2)
        }
        line(x+9,bottom+3,-9,bottom+3,border)
        row(.missing,b.records.outstanding.count,bottom+9)
        let header=bottom+48
        surface(R(x:x,y:header,width:w,height:30),color(0x353738),color(0x252627))
        text("SAVED SETS",x+13,header+7,13,muted,w-55)
        text(String(b.savedSets.count),-47,header+7,13,muted,34,.right,true)
        let slots=min(6,max(1,Int((h-header-89)/46)))
        for (j,set) in b.savedSets.prefix(slots).enumerated(){
            let r=R(x:x+2,y:header+33+46*Double(j),width:w-5,height:45)
            let chosen=b.currentSetID==set.id && b.showSet
            b.pressFace(r){
                box(r,chosen ? color(0x36312a):consoleColor)
                text(set.title,x+12,r.minY+4,14,chosen ? gold:white,w-26)
                text("\(set.count) tracks",x+12,r.minY+24,12,muted,w-104)
                text(b.setClock(set.seconds),-84,r.minY+24,12,muted,71,.right,true)
            }
            if !b.performingSet && !b.preparingSet {
                b.hits.append((r,{[unowned b] in b.openSetPanel();b.openSet(set)}))
            }
        }
        if b.savedSets.isEmpty {
            b.button("PREPARE SET",R(x:x+12,y:header+42,width:w-24,height:32),white,false,13){[unowned b] in b.openSetPanel()}
        }
        let votes=b.requests.queue.count
        b.button(votes>0 ? "REQUESTS   \(votes)":"SONG REQUESTS",R(x:x+10,y:h-45,width:w-20,height:36),gold,b.requests.active,13){[unowned b] in b.showRequests()}
        line(-1,0,-1,h,bg,2)
    }


    /// The second browser on particularly wide screens stays independent
    /// from search, crate choice, and suggestion refreshes.
    private func sideList(_ b:Booth,_ x:Double,_ w:Double,_ h:Double){
        let ids=listMode==0 ? ready:listMode==1 ? saved:recent
        box(R(x:x,y:0,width:w,height:h),color(0x18191a))
        surface(R(x:x,y:0,width:w,height:46),color(0x393a3b),color(0x212223))
        let labels=["FRESH","★  SAVED","PLAYED"]
        for (i,label) in labels.enumerated(){
            let step=(w-16)/3
            let r=R(x:x+9+step*Double(i),y:8,width:step-4,height:30)
            b.button(label,r,gold,i==listMode,12){[unowned self] in self.listMode=i;self.listStart=0}
        }
        let caption=["UNPLAYED PARTY TRACKS","STARRED IN LIBRARY","PLAYED THIS SESSION"][listMode]
        text(caption,x+13,57,13,muted,w-79)
        text(String(ids.count),x+w-63,57,13,gold,47,.right,true)
        let rowCount=Int((h-94)/44)
        listLimit=max(0,ids.count-rowCount)
        listStart=min(listStart,listLimit)
        if ids.isEmpty {
            let hint=listMode==0 ? "All party tracks played":listMode==1 ? "Star a library track to see it here.":"Tracks appear after 8 seconds on air."
            text(hint,x+12,92,14,muted,w-26)
        }
        let showTempo=w>=385
        for (j,index) in ids.dropFirst(listStart).prefix(rowCount).enumerated() where b.library.indices.contains(index) {
            let t=b.library[index],y=82+Double(j)*44
            let edge=x+w-12
            let on=b.decks.firstIndex{$0.track.key==t.key}
            let ink=on.map{colors[$0]} ?? white
            box(R(x:x+1,y:y,width:w-11,height:43),j%2==0 ? color(0x252627):consoleColor)
            if on != nil {box(R(x:x+1,y:y,width:3,height:43),ink)}
            let width=w-(showTempo ? 163:108)
            text(t.title,x+13,y+3,14,ink,width)
            text(t.genre,x+13,y+23,13,muted,width)
            if showTempo {
                text(t.bpm>0 ? String(format:"%.1f",t.bpm):"—",edge-142,y+4,13,white,52,.right,true)
                text(t.tags?.key ?? "—",edge-142,y+23,13,muted,52,.right,true)
            }
            for side in 0...1 {
                let r=R(x:edge-80+Double(side)*39,y:y+7,width:36,height:29)
                let name=side==0 ? "A":"B"
                if b.isBusy || b.performingSet || b.decks[side].running || b.loading.contains(side) || on==side {
                    label(on==side ? name:"–",r,13,on==side ? ink:muted)
                }else{
                    b.pressFace(r){keycap(r,fill:color(0x303234));label(name,r,13,colors[side])}
                    b.hits.append((r,{[unowned b] in
                        guard b.library.indices.contains(index),b.library[index].key==t.key,!b.hiddenTracks.contains(t.key) else{return}
                        b.load(b.library[index],side)
                    }))
                }
            }
        }
        if listLimit>0 {
            let span=h-94,length=max(22,span*Double(rowCount)/Double(ids.count))
            let rail=R(x:x+w-11,y:82,width:11,height:span)
            let top=82+(span-length)*Double(listStart)/Double(listLimit)
            box(R(x:rail.minX+2,y:top,width:6,height:length),muted,2)
            b.hits.append((rail,{[unowned b,unowned self] in b.drag={ [unowned self] point in
                self.listStart=Int((clamp((point.y-82-length/2)/(span-length))*Double(self.listLimit)).rounded())
            }}))
        }
        line(x,0,x,h,bg,2)
    }
}


extension Booth {
    /// Exercise AppKit view transforms as well as the pure layout calculation.
    /// This window never gets ordered on screen or changes the saved user frame.
    func checkScreens(_ shot:(NSView,String)->Void){
        let w=NSWindow(contentRect:frame,styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.contentView=self
        precondition(w.contentAspectRatio.width==0 && w.contentAspectRatio.height==0)
        for (width,height,name) in [(1400,980,"Reference"),(1512,896,"Laptop"),(1280,800,"Mac"),
                                    (1920,1080,"HD"),(2560,1080,"Wide"),(980,630,"Small"),
                                    (980,1450,"Tall"),(1375,900,"Narrow"),(990,980,"Square")] {
            let f=NSSize(width:width,height:height)
            w.setContentSize(f)
            setFrameSize(f)
            let expected=BoothLayout.canvas(f)
            precondition(abs(bounds.width-expected.width)<0.01 && abs(bounds.minX-expected.minX)<0.01)
            let scale=convert(R(x:100,y:100,width:100,height:100),to:nil)
            precondition(abs(scale.width-scale.height)<0.01)
            precondition(abs(scale.width/100*bounds.width-f.width)<0.05)
            for p in [NSPoint(x:15,y:10),NSPoint(x:700,y:352),NSPoint(x:1315,y:557),NSPoint(x:212,y:600)] {
                let q=convert(convert(p,to:nil),from:nil)
                precondition(abs(q.x-p.x)<0.01 && abs(q.y-p.y)<0.01)
            }
            for mode in 0...3 {
                assist=mode != 1;showSet=mode==2
                if (mode==3) != expanded {expand()}
                precondition(page>=13 && tracksPerPage>=4)
                precondition(50+libraryTop+Double(page)*20<=bounds.height+0.01)
                precondition(pickRowRect(pickRowsVisible-1).maxY+23<=bounds.height+0.01)
                precondition(130+libraryTop+Double(tracksPerPage)*38<=bounds.height-32+0.01)
                precondition(search.frame==R(x:203,y:libraryTop+3,width:176,height:27))
                if mode==0 || (["Laptop","Wide"].contains(name) && mode<3) {
                    let suffix=["","Manual","Set","Crate"][mode]
                    shot(self,"Screen"+name+suffix)
                    for (r,_) in hits {
                        precondition(bounds.insetBy(dx:-1,dy:-1).contains(NSPoint(x:r.midX,y:r.midY)),
                                     "Inaccessible control \(r) at \(name)")
                    }
                }
            }
            if expanded {expand()}
            print("\(width)×\(height) • \(page) tracks • \(pickRowsVisible) visible picks • \(tracksPerPage) set rows")
        }
        print("Passed flexible window, circular jogs, controls and page geometry")
        w.contentView=nil
    }
}
