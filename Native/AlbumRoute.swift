import Foundation

/// These two arrangements use fixed musical events in particular masters.
/// The crate, headphone cue and both mix buttons must agree on the events.
enum AlbumRoute:CaseIterable {
    case holi,tunak

    var record:String {self == .holi ? HoliBreak.record:TunakPivot.record}
    var style:Int {self == .holi ? HoliBreak.style:19}
    var title:String {self == .holi ? "Holi Break":"Dhol pivot"}
    var detail:String {self == .holi ? "Dembow into dhol, then the title":"Three beats into four, then the chant"}
    static func match(_ a:Track,_ b:Track)->Self? {
        guard a.song.record=="badbunny|dakiti" else{return nil}
        return allCases.first{$0.record==b.song.record}
    }

    struct Cue {
        let start,exit,hit:Double
        var prepareAt:Double {start-QueuedMix.scheduleLead}
    }

    // A new downbeat estimate can move grid zero by whole beats. Locate the
    // same sample on that lattice. A re-edit or a real phase shift fails closed.
    private func origin(_ side:ScoredSide,_ expected:Double)->Double? {
        guard side.known,side.beat>0,side.speed==1,
              let map=side.bassMap,map.stereoReady,map.frames==side.frames else{return nil}
        let at=side.grid+((expected-side.grid)/side.beat).rounded()*side.beat
        return abs(at-expected)<0.03 ? at:nil
    }

    func cue(_ a:ScoredSide,_ b:ScoredSide,near:Double?=nil,window:AutoWindow?=nil)->Cue? {
        guard abs(a.length-205.09)<0.15,abs(b.length-(self == .holi ? 288.90:303.13))<0.15,
              abs(60/a.beat-110)<0.01,abs(60/b.beat-(self == .holi ? 120:150.049))<0.02,
              let left=origin(a,0.35227),let right=origin(b,self == .holi ? 1.28125:1.11213) else{return nil}
        let hit=right+(self == .holi ? 152:88)*b.beat
        var best:Cue?
        // The first four beats precede the vocal break. Never sample a
        // later unaccompanied passage just to stretch a mix to the file end.
        for n in [96.0,168,176,184,188,284] {
            let cut=left+n*a.beat
            let point=Cue(start:cut-4*a.beat,exit:cut+12*a.beat,hit:hit)
            guard let near else {
                if point.start>a.position+0.9 && cut-a.position<54 {return point}
                continue
            }
            guard point.prepareAt>a.position else{continue}
            if let window,point.exit<window.low-3 || point.exit>window.high+3 {continue}
            if best.map({abs($0.exit-near)>abs(point.exit-near)}) ?? true {best=point}
        }
        return best
    }

    func plan(_ a:SongSide,_ b:SongSide,near:Double?=nil,window:AutoWindow?=nil)->Edit? {
        guard a.shift==0,b.shift==0,let point=cue(a,b,near:near,window:window),
              var e=Edit(prepared:a,next:b,style:style,exit:point.exit,hit:point.hit,bars:4) else{return nil}
        switch self {
        case .holi:e.holi=true
        case .tunak:
            guard e.pivot?.old==3 else{return nil}
            e.tunak=true;e.drumSource = .pickup
        }
        return e
    }

    func plan(_ a:Deck,_ b:Deck)->Edit? {
        guard a.buffer != nil,b.buffer != nil,Self.match(a.track,b.track)==self,
              !b.running,!b.manualCue,abs(b.position-b.cue)<0.02,a.loopStart==nil,b.loopStart==nil,
              !a.stems.changed,!b.stems.changed else{return nil}
        return plan(SongSide(a),SongSide(b))
    }
}
