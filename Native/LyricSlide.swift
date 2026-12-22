import AppKit

/// The independent clock of a lyric sheet. The offset moves the entire
/// sheet. A small change of slope corrects drift without changing the deck,
/// music video, grid, stem or any stored source timestamps.
struct LyricClock:Equatable {
    let offset,drift:Double
    static let flat=Self()
    init(_ offset:Double=0,_ drift:Double=0){
        self.offset=offset.isFinite ? clamp(offset,-30,30):0
        self.drift=drift.isFinite ? clamp(drift,-0.05,0.05):0
    }
    private init(delta:Double,ratio:Double){offset=delta;drift=ratio-1}
    func time(_ raw:Double)->Double {raw*(1+drift)+offset}
    func raw(_ time:Double)->Double {(time-offset)/(1+drift)}
    // Relate a new gesture to the last accepted worker snapshot. Retiming
    // an already corrected word as a raw time would apply the shift twice.
    func relative(to prior:Self)->Self {
        if prior==self {return .flat}
        let ratio=(1+drift)/(1+prior.drift)
        return Self(delta:offset-prior.offset*ratio,ratio:ratio)
    }
    func stretching(at raw:Double,by delta:Double,around anchor:Double)->Self? {
        guard raw.isFinite,anchor.isFinite,anchor>=0,raw>=0,abs(raw-anchor)>=12,delta.isFinite else{return nil}
        var change=clamp(delta/(raw-anchor),-0.05-drift,0.05-drift)
        if anchor>0 {change=clamp(change,(offset-30)/anchor,(offset+30)/anchor)}
        return Self(offset-anchor*change,drift+change)
    }
    func apply(_ words:[Word],duration:Double)->[Word] {
        if self == .flat {return words}
        return words.compactMap{word in
            let a=max(0,time(word.start)),z=min(duration,time(word.end))
            return z>a ? Word(word:word.word,start:a,end:z,confidence:word.confidence,line:word.line):nil
        }
    }
    func rows(_ lines:[Caption],duration:Double)->[Caption] {
        if self == .flat {return lines}
        return lines.compactMap{row in
            let words=apply(row.words,duration:duration)
            return words.isEmpty ? nil:Caption(words:words)
        }
    }
}

/// Units are seconds in the recording, independent of the current deck rate.
/// Freeze the slope at mouse-down so an assist ramp cannot move a still hand.
struct LyricSlide {
    let side:Int,key:String,startX:Double,original:Double,pixelsPerSecond:Double
    private(set) var timing:LyricClock
    var value:Double {timing.offset}
    let base:LyricClock
    let pivot,point:Double?
    let reset:Bool

    static func scale(_ rate:Double)->Double {155/max(0.1,rate)}
    static func side(_ p:NSPoint)->Int? {
        guard p.x>=0,p.x<1400 else{return nil}
        if (124..<141).contains(p.y) {return 0}
        if (207..<224).contains(p.y) {return 1}
        return nil
    }
    init(_ side:Int,_ key:String,_ x:Double,_ offset:Double,_ rate:Double,reset:Bool,
         drift:Double=0,pivot:Double?=nil,point:Double?=nil){
        self.side=side;self.key=key;self.reset=reset
        startX=x;original=offset;pixelsPerSecond=Self.scale(rate)
        self.pivot=pivot;self.point=point
        base=LyricClock(offset,drift)
        timing=reset ? .flat:base
    }
    var badge:String {
        if let point {return String(format:"DRIFT    %+.0f ms",1000*(timing.time(point)-base.time(point)))}
        return String(format:"LYRICS    %+.0f ms",value*1000)
    }
    mutating func move(_ x:Double) {
        guard !reset,x.isFinite else{return}
        let delta=(((x-startX)/pixelsPerSecond)*100).rounded()/100
        if let point,let pivot {timing=base.stretching(at:point,by:delta,around:pivot) ?? base}
        else {timing=LyricClock(original+delta,base.drift)}
    }
}

extension Booth {
    func lyricClock(_ t:Track)->LyricClock {
        if let slide=lyricSlide,slide.key==t.key {return slide.timing}
        return LyricClock(lyricOffsets[t.key] ?? 0,lyricDrifts[t.key] ?? 0)
    }
    func pendingLyricClock(_ t:Track)->LyricClock {
        lyricClock(t).relative(to:appliedLyricClocks[t.index] ?? .flat)
    }
    func pendingLyricOffset(_ t:Track)->Double {
        pendingLyricClock(t).offset
    }

    func beginLyricSlide(_ p:NSPoint,reset:Bool,stretch:Bool=false)->Bool {
        guard let i=LyricSlide.side(p),!loading.contains(i),let t=decks[i].track,
              transcripts[t.index]?.isEmpty==false || lyricClock(t) != .flat || lyricPins[t.key] != nil else{return false}
        let base=lyricClock(t),adjust=stretch && !reset
        let pivot=lyricPins[t.key] ?? 0,point=base.raw(decks[i].heardPosition)
        if adjust && base.stretching(at:point,by:0,around:pivot)==nil {
            message="Fix drift • move at least 12 seconds away from the timing pin"
            needsDisplay=true
            return true
        }
        lyricSlide=LyricSlide(i,t.key,p.x,base.offset,Double(decks[i].speed.effectiveRate),reset:reset,
            drift:base.drift,pivot:adjust ? pivot:nil,point:adjust ? point:nil)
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
              let t=decks[slide.side].track,t.key==slide.key,slide.reset || slide.base != slide.timing else{return}
        saveLyricTiming(slide.timing,t,reset:slide.reset)
    }
    func commitLyricShift(_ shift:Double,_ t:Track) {
        guard shift.isFinite else{return}
        saveLyricTiming(LyricClock(shift,lyricDrifts[t.key] ?? 0),t)
    }
    func saveLyricTiming(_ timing:LyricClock,_ t:Track,reset:Bool=false) {
        let value=timing.offset
        lyricOffsets[t.key]=value==0 ? nil:value
        lyricDrifts[t.key]=timing.drift==0 ? nil:timing.drift
        if reset {lyricPins[t.key]=nil}
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(lyricOffsets,forKey:"booth.lyricOffsets")
            UserDefaults.standard.set(lyricDrifts,forKey:"booth.lyricDrifts")
            if reset {UserDefaults.standard.set(lyricPins,forKey:"booth.lyricPins")}
        }
        stamps[t.index]=nil
        refreshWordsAsync(interactive:true)
        message=timing.drift==0 ? String(format:"Lyrics  %+.0f ms  •  %@",value*1000,t.title):
            String(format:"Lyrics  %+.0f ms per minute  •  %@",timing.drift*60000,t.title)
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
