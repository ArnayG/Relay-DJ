import AppKit

/// Units are seconds in the recording, independent of the current deck rate.
/// Freeze the slope at mouse-down so an assist ramp cannot move a still hand.
struct LyricSlide {
    let side:Int,key:String,startX:Double,original:Double,pixelsPerSecond:Double
    var value:Double
    let reset:Bool

    static func scale(_ rate:Double)->Double {155/max(0.1,rate)}
    static func side(_ p:NSPoint)->Int? {
        guard p.x>=0,p.x<1400 else{return nil}
        if (124..<141).contains(p.y) {return 0}
        if (207..<224).contains(p.y) {return 1}
        return nil
    }
    init(_ side:Int,_ key:String,_ x:Double,_ offset:Double,_ rate:Double,reset:Bool){
        self.side=side;self.key=key;self.reset=reset
        startX=x;original=offset;pixelsPerSecond=Self.scale(rate)
        value=reset ? 0:offset
    }
    mutating func move(_ x:Double) {
        guard !reset,x.isFinite else{return}
        let delta=(((x-startX)/pixelsPerSecond)*100).rounded()/100
        value=clamp(original+delta,-30,30)
    }
}

extension Booth {
    func pendingLyricOffset(_ t:Track)->Double {
        let desired:Double
        if let slide=lyricSlide,slide.key==t.key {desired=slide.value}
        else {desired=lyricOffsets[t.key] ?? 0}
        return desired-(appliedLyricOffsets[t.index] ?? 0)
    }

    func beginLyricSlide(_ p:NSPoint,reset:Bool)->Bool {
        guard let i=LyricSlide.side(p),!loading.contains(i),let t=decks[i].track,
              transcripts[t.index]?.isEmpty==false || (lyricOffsets[t.key] ?? 0) != 0 else{return false}
        lyricSlide=LyricSlide(i,t.key,p.x,lyricOffsets[t.key] ?? 0,Double(decks[i].speed.effectiveRate),reset:reset)
        needsDisplay=true
        return true
    }
    func moveLyricSlide(_ x:Double) {
        lyricSlide?.move(x)
        needsDisplay=true
    }
    func finishLyricSlide(cancel:Bool=false) {
        defer{lyricSlide=nil;needsDisplay=true}
        guard !cancel,let slide=lyricSlide,!loading.contains(slide.side),
              let t=decks[slide.side].track,t.key==slide.key,slide.original != slide.value else{return}
        commitLyricShift(slide.value,t)
    }
    func commitLyricShift(_ shift:Double,_ t:Track) {
        guard shift.isFinite else{return}
        let value=clamp(shift,-30,30)
        lyricOffsets[t.key]=value==0 ? nil:value
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(lyricOffsets,forKey:"booth.lyricOffsets")
        }
        stamps[t.index]=nil
        refreshWordsAsync(interactive:true)
        message=String(format:"Lyrics  %+.0f ms  •  %@",value*1000,t.title)
        needsDisplay=true
    }
}

extension Booth {
    func checkLyricSlide(_ shot:(NSView,String)->Void) {
        precondition(CommandLine.arguments.contains("--check"))
        for rate in [0.5,0.86,1,1.25,2] {
            var gesture=LyricSlide(1,"edition",234,0.1,rate,reset:false)
            gesture.move(234+0.19*155/rate)
            precondition(abs(gesture.value-0.29)<0.00001)
            gesture.move(-20000);precondition(gesture.value == -30)
            gesture.move(20000);precondition(gesture.value==30)
        }
        precondition(LyricSlide.side(NSPoint(x:40,y:124))==0)
        precondition(LyricSlide.side(NSPoint(x:1400,y:124))==nil)
        precondition(LyricSlide.side(NSPoint(x:400,y:207))==1)
        precondition(LyricSlide.side(NSPoint(x:400,y:206))==nil)
        precondition(LyricSlide.side(NSPoint(x:696,y:141))==nil)
        print("Gesture checks passed • scaled drag, clamps, both strips and waveform boundaries")
        guard let side=decks.indices.first(where:{transcripts[decks[$0].track.index]?.isEmpty==false}) else{
            print("Clock round trip needs a loaded lyric track");return
        }
        let t=decks[side].track!,d=decks[side],i=t.index,other=decks[1-side].track!
        let before=d.position,grid=d.grid,initial=lyricOffsets[t.key] ?? 0
        let start=transcripts[i]!.first!.start
        let p=NSPoint(x:670,y:side==0 ? 129:212)
        precondition(beginLyricSlide(p,reset:false))
        let delta=initial>29 ? -0.12:0.12
        moveLyricSlide(p.x+delta*lyricSlide!.pixelsPerSecond)
        precondition(abs(pendingLyricOffset(t)-delta)<0.000001)
        if other.key != t.key {precondition(pendingLyricOffset(other)==0)}
        shot(self,"Lyric-Timing")
        finishLyricSlide(cancel:true)
        precondition(pendingLyricOffset(t)==0)
        let base=UserDefaults.standard.dictionary(forKey:"booth.lyricOffsets") as? [String:Double]
        commitLyricShift(initial+delta/2,t)
        commitLyricShift(initial+delta,t)
        precondition(abs(pendingLyricOffset(t)-delta)<0.000001)
        func awaitClock(){
            let end=Date().addingTimeInterval(9)
            while stamps[i]==nil && Date()<end {RunLoop.current.run(until:Date().addingTimeInterval(0.016))}
            precondition(stamps[i] != nil && pendingLyricOffset(t)==0)
        }
        awaitClock()
        if initial==0,start>0.01 {
            precondition(abs(transcripts[i]!.first!.start-start-delta)<0.001)
        }
        precondition(beginLyricSlide(p,reset:true))
        moveLyricSlide(920)
        finishLyricSlide()
        awaitClock()
        precondition(lyricOffsets[t.key]==nil)
        commitLyricShift(initial,t)
        awaitClock()
        precondition(d.position==before && d.grid==grid && abs(transcripts[i]!.first!.start-start)<0.001)
        precondition(base==(UserDefaults.standard.dictionary(forKey:"booth.lyricOffsets") as? [String:Double]))
        print("Clock round trip passed • cancellation, source identity, coalesced offsets, reset, no seek or preference writes")
    }
}
