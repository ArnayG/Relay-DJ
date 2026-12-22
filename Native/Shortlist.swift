import Foundation

// This identity is for avoiding repeat performances only. File imports,
// analysis and saved audio always use the exact recording and edition.
struct SongIdentity:Hashable {
    let artist:String,record:String
    init(_ title:String,_ by:String) {
        let lead=by.replacingOccurrences(of:#"(?i)(?:,| feat\.? | ft\.? | featuring | x ).*$"#,with:"",options:.regularExpression)
        artist=by=="Local file" ? "":SetPick.normalized(lead)
        let stem=title.replacingOccurrences(of:#"(?i)\s*(?:[\[(]|\s[-–]\s)[^()\[\]]*(?:remix|mix|edit|version|remaster(?:ed)?|clean|explicit|live|sped up|slowed|radio|acoustic|instrumental)\b.*$"#,with:"",options:.regularExpression)
        let key=SetPick.titleKey(stem)
        record=artist+"|"+(key.isEmpty ? SetPick.normalized(title):key)
    }
}

struct Shortlist {
    static let size=12
    private struct Slot:Equatable {
        let id:Int,style:Int
        let song:String,key:String
        let cue:PickCue?
        let routine:String?,word:String?,outTime:Double?,inTime:Double?
        init(_ p:Pick){
            cue=p.cue;id=p.track.index;style=p.style;song=p.track.song.record;key=p.track.key
            routine=p.routine?.id;word=p.link?.word;outTime=p.link?.outTime;inTime=p.link?.inTime
        }
        func matches(_ list:[Pick]?)->Bool {
            guard let track=list?.first?.track else{return false}
            return track.index==id && track.key==key && track.song.record==song
        }
    }
    static func sameMove(_ a:Pick,_ b:Pick)->Bool {Slot(a)==Slot(b)}
    private struct Page {
        var slots=[Slot]()
        var offset=0
    }
    private struct Context:Equatable {
        let source:Int,filter:String,intent:Int
    }
    private var context:Context?
    private var pages=[Page](),page=0
    private var exposed=Set<String>()
    private var wheel=0.0,ignoreMomentum=false
    private(set) var shown=[String]()
    private(set) var version=0
    var back:Bool {page>0}
    var number:Int {page+1}
    var offset:Int {pages.indices.contains(page) ? pages[page].offset:0}
    private(set) var more=false
    private(set) var rows=[Pick]()
    // Count only unlocked rows that actually reached the screen. Repainting,
    // moving one row or going back cannot repeatedly age the same choices.
    @discardableResult mutating func observe(_ picks:[Pick])->Bool {
        var changed=false
        for p in picks where exposed.insert(p.track.song.record).inserted {
            let song=p.track.song.record
            shown.removeAll{$0==song};shown.append(song);changed=true
        }
        if shown.count>40 {shown.removeFirst(shown.count-40)}
        return changed
    }
    mutating func restore(_ songs:[String]){
        var seen=Set<String>()
        shown=Array(songs.suffix(40).reversed().filter{seen.insert($0).inserted}.reversed())
    }
    mutating func reset(clearHistory:Bool=false) {
        pages=[];page=0;rows=[];context=nil;more=false;version &+= 1
        exposed=[];wheel=0;ignoreMomentum=true
        if clearHistory {shown=[]}
    }
    mutating func enter(source:Int,filter:String,intent:Int) {
        let next=Context(source:source,filter:filter,intent:intent)
        if next != context {reset();context=next}
    }

    // Scroll in points on a trackpad and rows on a detented mouse. Momentum
    // belongs to the page where the gesture started.
    mutating func scroll(_ offset:Int,delta:Double,precise:Bool,starts:Bool,momentum:Bool,
                         height:Double,limit:Int)->Int {
        guard limit>0 else{wheel=0;return 0}
        if starts {wheel=0}
        if momentum && ignoreMomentum {return offset}
        if !momentum {ignoreMomentum=false}
        guard delta.isFinite,delta != 0,height>0 else{return offset}
        if !precise {
            wheel=0
            return max(0,min(limit,offset+(delta>0 ? -1:1)))
        }
        if delta*wheel<0 {wheel=0}
        wheel+=delta
        let steps=Int(max(-Double(limit),min(Double(limit),wheel/height)))
        wheel-=Double(steps)*height
        let next=max(0,min(limit,offset-steps))
        if next==0 && wheel>0 || next==limit && wheel<0 {wheel=0}
        return next
    }

    // Refresh time-dependent fit in place. A timer may update the cue or
    // recommend a safer move, but cannot reshuffle songs under a finger.
    mutating func refresh(_ choices:[Int:[Pick]],playing:Track,starred:Set<String>,navigate:Int=0,scroll:Int=0) {
        let old=rows.map(Slot.init)
        if pages.isEmpty {pages=[Page()]}
        pages[page].offset=scroll
        let previousPage=page,previousSlots=pages[page].slots
        // Clear invalid files from every page. Otherwise a stale slot on
        // Back can indefinitely block a valid alternate recording.
        for j in pages.indices {pages[j].slots.removeAll{!$0.matches(choices[$0.id])}}
        let known=Set(pages.flatMap{$0.slots.map(\.song)})
        let fresh=choices.values.contains{group in
            guard let p=group.first else{return false}
            return !known.contains(p.track.song.record)
        }
        let live=pages.indices.filter{!pages[$0].slots.isEmpty || ($0==previousPage && fresh)}
        let here=live.firstIndex(of:previousPage)
        let before=live.lastIndex(where:{$0<previousPage})
        let after=live.firstIndex(where:{$0>previousPage})
        pages=live.map{pages[$0]}
        if navigate<0,let before {page=before}
        else if navigate>0,let after {page=after}
        else if navigate>0,let here,fresh,!pages[here].slots.isEmpty {page=pages.count}
        else {page=here ?? before ?? after ?? 0}
        if page==pages.count {pages.append(Page())}
        let staying=here==page && navigate==0
        if !staying {wheel=0;ignoreMomentum=true}
        var selected=[Pick](),missing=[Int]()
        var blocked=Set<String>()
        for i in pages.indices where i != page {
            for item in pages[i].slots {blocked.insert(item.song)}
        }
        let original=staying ? previousSlots:pages[page].slots
        var slots=[Pick?](repeating:nil,count:Self.size)
        for (i,slot) in original.enumerated() {
            guard let list=choices[slot.id],let first=list.first,slot.matches(list),
                  !blocked.contains(slot.song) else{missing.append(i);continue}
            let pick=slot.cue.flatMap{cue in list.first{$0.cue==cue}} ?? (first.arrangementTitle != nil ? first:list.first{$0.style==slot.style && $0.score>=first.score-1.45} ?? first)
            selected.append(pick);slots[i]=pick;blocked.insert(slot.song)
        }
        var previous=[String:Int](),artists=[String:Int]()
        for (i,song) in shown.reversed().enumerated() {
            previous[song,default:0]+=i<15 ? 1:0
            let artist=String(song.prefix(while:{$0 != "|"}))
            if i<10 && !artist.isEmpty {artists[artist,default:0]+=1}
        }
        var pool=choices.values.compactMap { list -> [Pick]? in
            guard let p=list.first,!blocked.contains(p.track.song.record) else{return nil}
            return list
        }
        // A very small crate yields a short page rather than recycling a
        // recording or padding it with plays the DJ explicitly ruled out.
        for slot in missing+Array(original.count..<Self.size) {
            guard !pool.isEmpty else{break}
            let used=Set(selected.map{$0.track.song.artist})
            let moves=Dictionary(grouping:selected,by:\.style)
            let banks=Set(selected.map{MoveBank.index($0.style)})
            let genres=Set(selected.compactMap{$0.track.crates.first})
            var best:Pick?,high = -Double.infinity
            for list in pool {
                let top=list[0],t=top.track,song=t.song
                let recent=previous[song.record]
                // A verified custom arrangement always leads a freshly
                // dealt page. Use recency only to order within that tier.
                var score=top.score
                // Keep hits ahead of discoveries. Discount recent displays
                // even when the DJ loaded a different song from that page.
                if let recent {score-=recent>0 ? 6.25:1.75}
                if !song.artist.isEmpty {
                    if used.contains(song.artist) {score-=5.25}
                    if song.artist==playing.song.artist {score-=3.15}
                    score-=min(1.45,Double(artists[song.artist] ?? 0)*0.53)
                }
                if let genre=t.crates.first,!genres.contains(genre),!selected.isEmpty {score+=0.48}
                if t.discovery && !starred.contains(t.key) {
                    if slot<4 {score-=2}
                    else if selected.filter({$0.track.discovery}).count<(slot<9 ? 1:2) && recent==nil {score+=2.50}
                }
                let crowded=(moves[top.style]?.count ?? 0)>=2
                let allowance=crowded ? 1.64:1.22
                for p in list {
                    if p.score<top.score-allowance {break}
                    if top.arrangementTitle != nil && p.arrangementTitle==nil {continue}
                    // Do not promote a hard cut just to vary the buttons.
                    if p.style==2 && top.style != 2 && p.score<top.score-0.55 {continue}
                    // Limit a third or fourth repeat even when the first
                    // candidate in every pool happens to be a vocal ride.
                    // Distinct authored routines can share a mixer curve.
                    let times=p.arrangementTitle==nil ? (moves[p.style]?.count ?? 0):0
                    let crowding=times==0 ? 0.0:min(7.5,1.54+Double(times-1)*1.65)
                    let adjacent=selected.last?.style==p.style && times>0 ? 0.7:0.0
                    let repeatCost=crowding+adjacent+(banks.contains(MoveBank.index(p.style)) ? 0.25:0)
                    let value=score+(p.score-top.score)-repeatCost
                    let named=p.arrangementTitle != nil,leadingNamed=best?.arrangementTitle != nil
                    let ahead=value>high || (value==high && t.index<(best?.track.index ?? Int.max))
                    if (named && !leadingNamed) || (named==leadingNamed && ahead) {
                        best=p;high=value
                    }
                }
            }
            guard let p=best else{break}
            selected.append(p);slots[slot]=p
            let song=p.track.song.record
            pool.removeAll{$0[0].track.song.record==song}

        }
        rows=slots.compactMap{$0}
        pages[page].slots=rows.map(Slot.init)
        pages[page].offset=min(pages[page].offset,max(0,rows.count-1))
        more=page+1<pages.count || !pool.isEmpty
        if !staying || old != pages[page].slots {version &+= 1}
    }
}
