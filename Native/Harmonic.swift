import Foundation

struct NoteKey {
    static let names=["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
    let root:Int,minor:Bool
    init?(_ name:String){
        let value=name.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:"♭",with:"b").replacingOccurrences(of:"♯",with:"#")
        minor=value.hasSuffix("m")
        let n=minor ? String(value.dropLast()):value
        guard let letter=n.first,let i=Self.names.firstIndex(of:letter.uppercased()) else{return nil}
        let sign=n.dropFirst()
        guard ["","b","#"].contains(String(sign)) else{return nil}
        root=(i+12+(sign=="b" ? -1:sign=="#" ? 1:0))%12
    }
    var family:Int {(root+(minor ? 3:0))%12}
    func name(_ shift:Int)->String {Self.names[(root+shift+12)%12]+(minor ? "m":"")}
    static func match(_ a:Int,_ b:Int)->Int? {
        // Prefer compatible unaltered keys, then the smallest pitch move.
        let delta=(a-b+24)%12
        return [0,-1,1,-2,2].first{[0,5,7].contains((delta-$0+12)%12)}
    }
}

struct DeckMatch {
    let rate:Double,shift:Int,locked:Bool,synced:Bool,compatible:Bool
    init(_ from:Track,speed:Double,shift:Int,locked:Bool,to:Track,keys:(Int?,Int?)?=nil,allowSync:Bool=true){
        let ratio=to.bpm>0 ? from.bpm*speed/to.bpm:0
        synced=allowSync && (0.94...1.06).contains(ratio)
        rate=synced ? Double(Float(ratio)):1
        let actual=locked ? Double(shift):12*log2(speed)
        var change:Int?
        let pitches=keys ?? (from.tags?.pitch,to.tags?.pitch)
        if let u=pitches.0,let v=pitches.1,abs(actual-actual.rounded())<0.2 {
            change=NoteKey.match(u+Int(actual.rounded()),v)
        }
        compatible=change.map{abs($0)<=1} ?? false
        self.shift=synced && compatible ? change ?? 0:0
        self.locked=synced
    }
    init(_ a:Deck,_ b:Deck){
        self.init(a.track,speed:Double(a.speed.rate),shift:a.speed.shift,locked:a.keyLock,to:b.track)
    }
}
extension Deck {
    var effectiveKey:String {
        guard let key=track.tags?.key,let root=NoteKey(key) else{return "—"}
        let change=keyLock ? Double(speed.shift):12*log2(Double(speed.rate))
        return root.name(Int(change.rounded()))+(abs(change-change.rounded())>0.2 ? "~":"")
    }
}
struct MatchRamp {
    let i:Int,begin:Double,duration:Double,base:Float,originalShift:Int,originalLock:Bool,target:Float
}
extension Booth {
    func keySync(_ i:Int,reset:Bool=false){
        let d=decks[i],a=decks[1-i]
        if reset {d.speed.shift=0;message="Original key";return}
        guard let u=a.track.tags?.pitch,let v=d.track.tags?.pitch else {message="Need both track keys";return}
        let delta=a.keyLock ? Double(a.speed.shift):12*log2(Double(a.speed.rate))
        guard abs(delta-delta.rounded())<0.2,let shift=NoteKey.match(u+Int(delta.rounded()),v) else{message="Lock the lead key first";return}
        d.keyLock=true;d.speed.shift=shift
        message="Key sync • "+a.effectiveKey+" / "+d.effectiveKey
    }
    func armMatch(_ i:Int,rate:Double,shift:Int,locked:Bool,delay:Double){
        let d=decks[i],s=d.speed
        alignment=MatchRamp(i:i,begin:clock,duration:min(0.60,max(0,delay-0.08)),base:s.rate,originalShift:s.shift,originalLock:s.locked,target:Float(rate))
        d.keyLock=locked;s.shift=shift
        driveAlignment()
    }
    func driveAlignment(){
        guard let m=alignment else{return}
        let f=m.duration==0 ? 1:clamp((clock-m.begin)/m.duration)
        decks[m.i].speed.rate=m.base+(m.target-m.base)*Float(f*f*(3-2*f))
        if f>=1 {finishMatch()}
    }
    func finishMatch(){
        guard let m=alignment else{return}
        decks[m.i].speed.rate=m.target;alignment=nil
    }
    func abortMatch(){
        guard let m=alignment else{return}
        let d=decks[m.i]
        d.keyLock=m.originalLock;d.speed.shift=m.originalShift;d.speed.rate=m.base
        alignment=nil
    }
}
