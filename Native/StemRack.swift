import AVFoundation
import Accelerate
import Synchronization
import os

// Decode only the two decks, before either is sent to an audio callback.
// No files, scheduling, or format conversion take place inside the player.
final class SongParts {
    let vocals,drums,bass:AVAudioPCMBuffer
    private init(_ v:AVAudioPCMBuffer,_ d:AVAudioPCMBuffer,_ b:AVAudioPCMBuffer){
        vocals=v;drums=d;bass=b
    }
    static func prepare(_ track:Track,_ pcm:AVAudioPCMBuffer)->SongParts? {
        guard let url=track.file,let voice=track.stem,let bass=track.bassMap,
              voice.frames==pcm.frameLength,bass.frames==pcm.frameLength else{return nil}
        return read(original:url,pcm:pcm,first:0,count:Int(pcm.frameLength))
    }
    static func read(original url:URL,pcm:AVAudioPCMBuffer,first:Int,count:Int)->SongParts? {
        guard first>=0,count>0,first+count<=Int(pcm.frameLength) else{return nil}
        let prefix=dataRoot.appendingPathComponent("bass-audio").appendingPathComponent(url.lastPathComponent)
        let paths=[dataRoot.appendingPathComponent("stems-audio").appendingPathComponent(url.lastPathComponent+".wav"),
                   prefix.appendingPathExtension("drums.wav"),prefix.appendingPathExtension("bass.wav")]
        var gain=Float(pow(10,pcm.trackGainDB/20))
        var buffers=[AVAudioPCMBuffer]()
        for path in paths {
            guard let f=try? AVAudioFile(forReading:path),f.processingFormat==stereo,f.length==pcm.frameLength,
                  let data=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)) else{return nil}
            f.framePosition=AVAudioFramePosition(first)
            guard (try? f.read(into:data,frameCount:data.frameCapacity)) != nil,data.frameLength==count else{return nil}
            for c in 0...1 {
                let samples=data.floatChannelData![c]
                vDSP_vsmul(samples,1,&gain,samples,1,vDSP_Length(data.frameLength))
            }
            buffers.append(data)
        }
        return SongParts(buffers[0],buffers[1],buffers[2])
    }
}

// A deck has a single read head. All musical parts use the very same sample
// index through loop wraps, seeks, time stretching and a printed transition.
// Pointers are borrowed only while their owning rack holds the corresponding
// buffers. Under the lock the control thread only copies small plain values.
private struct Channels {
    var l:UnsafePointer<Float>?,r:UnsafePointer<Float>?
    var count=0
    init(_ b:AVAudioPCMBuffer?=nil){
        if let b,let data=b.floatChannelData {
            l=UnsafePointer(data[0]);r=UnsafePointer(data[1]);count=Int(b.frameLength)
        }
    }
    @inline(__always) func sample(_ i:Int)->SIMD2<Float>{SIMD2(l![i],r![i])}
}

// One target shared by the track and the pitch instrument. A mixer node can
// defer its gain ramp while a source is flagged silent. Apply the level in
// each source so a previously silent, closed channel never emits a first hit.
final class ChannelLevel:Sendable {
    private let gain=Atomic<Float>(1)
    // A printed transition begins with a copy of the outgoing deck. Fade the
    // two copies linearly on the audio clock, even when AppKit is blocked.
    // The sign packs direction and host deadline in one atomic publication.
    private let transfer=Atomic<Int64>(0)
    static let handoffSeconds=0.100
    func arm(_ host:UInt64,incoming:Bool,level:Float) {
        let stamp=Int64(host)
        if incoming {
            // Keep the quiet channel closed until the deadline is visible.
            transfer.store(stamp,ordering:.releasing)
            gain.store(level,ordering:.releasing)
        } else {
            gain.store(level,ordering:.relaxed)
            transfer.store(-stamp,ordering:.releasing)
        }
    }
    func envelope(at host:UInt64)->(start:Double,slope:Double,level:Float)? {
        let stamp=transfer.load(ordering:.acquiring)
        guard stamp != 0 else{return nil}
        let anchor=stamp.magnitude
        let dt=host>=anchor ? AVAudioTime.seconds(forHostTime:host-anchor):-AVAudioTime.seconds(forHostTime:anchor-host)
        let u=dt/Self.handoffSeconds
        return (stamp>0 ? u:1-u,stamp>0 ? 1:-1,gain.load(ordering:.acquiring))
    }
    var value:Float {
        get {
            if let e=envelope(at:mach_absolute_time()){return e.level*Float(clamp(e.start))}
            return gain.load(ordering:.relaxed)
        }
        set {
            gain.store(newValue>1e-7 ? min(1,newValue):0,ordering:.relaxed)
            transfer.store(0,ordering:.releasing)
        }
    }
}
final class LevelRamp:@unchecked Sendable {
    let target:ChannelLevel
    private var current:Float=0,silent=true
    init(_ target:ChannelLevel){self.target=target}
    // A single source callback is the only writer of ramp state.
    func render(_ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>,_ n:Int,active:Bool,
                host:UInt64=mach_absolute_time(),ratio:Double=1) {
        if active,n>0,let e=target.envelope(at:host) {
            let step=e.slope/(44100*ratio*ChannelLevel.handoffSeconds)
            let end=e.start+Double(n)*step
            // Outside the short transfer, keep the normal vectorized path.
            if min(e.start,end)<1 && max(e.start,end)>0 {
                silent=false
                for i in 0..<n {
                    current=e.level*Float(clamp(e.start+Double(i)*step))
                    l[i]*=current;r[i]*=current
                }
                return
            }
            let goal=e.start<=0 ? Float(0):e.level
            silent=false;current=goal
            if goal != 1 {
                var scale=goal
                vDSP_vsmul(l,1,&scale,l,1,vDSP_Length(n))
                vDSP_vsmul(r,1,&scale,r,1,vDSP_Length(n))
            }
            return
        }
        let goal=target.value
        guard active,n>0 else{silent=true;current=goal;return}
        if silent {current=goal;silent=false}
        var start=0
        if current != goal {
            let m=min(192,n),step=(goal-current)/Float(m)
            for j in 0..<m {current+=step;l[j]*=current;r[j]*=current}
            current=goal;start=m
        }
        guard current != 1,n>start else{return}
        var gain=current
        vDSP_vsmul(l+start,1,&gain,l+start,1,vDSP_Length(n-start))
        vDSP_vsmul(r+start,1,&gain,r+start,1,vDSP_Length(n-start))
    }
}

// One source-frame timeline, independent of downstream tempo, hardware block
// size, and the AppKit timer. Round absolute beat indices, never intervals.
private struct HotCueGrid:Equatable {
    let origin,period:Double
    init?(_ origin:Double,_ beat:Double) {
        guard origin.isFinite,origin>=0,origin<100000,(0.25...1.5).contains(beat) else{return nil}
        self.origin=origin*44100;period=beat*44100
    }
    @inline(__always) func next(_ cursor:Int)->Int {
        let n=floor((Double(cursor)-origin)/period)
        let frame=Int((origin+n*period).rounded())
        return frame>=cursor ? frame:Int((origin+(n+1)*period).rounded())
    }
}

private final class DeckSource:@unchecked Sendable {
    let trim=LevelRamp(ChannelLevel())
    let fx=BeatFX()
    typealias Mask=SIMD4<Float>
    typealias Pair=SIMD2<Float>
    struct Schedule {
        var dry=Channels(),voice=Channels(),drums=Channels(),bass=Channels(),intro=Channels()
        var mask=Mask(repeating:1)
        var cursor=0,limit=0,wrap = -1,leadEnd=0
        var playing=false
        var host:UInt64=0,serial:UInt64=0
        var elapsed=0
        var pulse:HotCueGrid?
    }
    let plan=OSAllocatedUnfairLock(uncheckedState:Schedule())
    let lost=Atomic<Int>(0)
    // The UI reads time/LEDs and writes gains many times a second. None
    // of those operations should contend with a render quantum.
    let clockFrame=Atomic<Int>(0),clockHost=Atomic<UInt64>(0)
    // Upper bits identify the press and pad. The low 32 bits are an
    // immutable absolute frame in this recording, including frame zero.
    let hotCue=Atomic<UInt64>(0),cueOrigin=Atomic<Int>(.min)
    let finished=Atomic<Bool>(false)
    let packedMask=Atomic<UInt64>(.max)
    // Single writer, single delivery. A rack without parts can publish
    // them once during this load. Stop/drain protects buffer lifetimes.
    // No seeking, graph rebuild, ARC or lock acquisition to add new lanes.
    var arriving=(voice:Channels(),drums:Channels(),bass:Channels())
    let pending=Atomic<Bool>(false)
    static func pack(_ v:Mask)->UInt64 {
        var word:UInt64=0
        for i in 0...3 {word |= UInt64((v[i]*65535).rounded()) << (i*16)}
        return word
    }
    @inline(__always) static func unpack(_ word:UInt64)->Mask {
        if word==UInt64.max {return Mask(repeating:1)}
        return Mask(Float(word & 65535),Float((word >> 16) & 65535),Float((word >> 32) & 65535),Float(word >> 48))/65535
    }
    let tempo=Atomic<Float>(1)
    // The callback is the sole writer of all state below.
    private var last=Pair.zero,tail=Pair.zero
    private var tailFrames=0,serial:UInt64=0
    private var level=Mask(repeating:1),target=Mask(repeating:1),step=Mask.zero,remaining=0
    private let edge=128
    private func join(){
        tail=last;tailFrames=edge
    }
    @inline(__always) private func emit(_ value:Pair,_ index:Int,_ left:UnsafeMutablePointer<Float>,_ right:UnsafeMutablePointer<Float>){
        if tailFrames>0 {
            tailFrames-=1
            let u=Float(tailFrames)/Float(edge)
            last=value+(tail-value)*(u*u*(3-2*u))
        }else{last=value}
        left[index]=last.x;right[index]=last.y
    }
    private func silence(_ index:Int,_ n:Int,_ left:UnsafeMutablePointer<Float>,_ right:UnsafeMutablePointer<Float>){
        var j=index
        while j<n && tailFrames>0 {emit(.zero,j,left,right);j+=1}
        if j<n {
            (left+j).update(repeating:0,count:n-j);(right+j).update(repeating:0,count:n-j)
        }
        // Short hardware quanta can end inside this 128-frame fade. A
        // resume or seek must ramp from the last sample actually emitted.
        if tailFrames==0 {last = .zero}
    }
    func render(_ silent:UnsafeMutablePointer<ObjCBool>,_ timestamp:UnsafePointer<AudioTimeStamp>,
                _ frames:AVAudioFrameCount,_ data:UnsafeMutablePointer<AudioBufferList>)->OSStatus {
        let slots=UnsafeMutableAudioBufferListPointer(data),n=Int(frames)
        guard slots.count==2,let l=slots[0].mData,let r=slots[1].mData else{return kAudio_ParamError}
        let left=l.assumingMemoryBound(to:Float.self),right=r.assumingMemoryBound(to:Float.self)
        let stamp=timestamp.pointee
        let now=stamp.mFlags.contains(.hostTimeValid) && stamp.mHostTime>0 ? stamp.mHostTime:mach_absolute_time()
        silent.pointee=false
        let ratio=Double(tempo.load(ordering:.relaxed))
        let done:Bool?=plan.withLockIfAvailableUnchecked{ s in
            if pending.load(ordering:.acquiring) {
                s.voice=arriving.voice;s.drums=arriving.drums;s.bass=arriving.bass
                pending.store(false,ordering:.releasing)
            }
            s.mask=Self.unpack(packedMask.load(ordering:.relaxed))
            if s.serial != serial {
                serial=s.serial;join();target=s.mask;level=s.mask;remaining=0
            }
            if !s.playing {
                if tailFrames==0 {silent.pointee=true}
                silence(0,n,left,right);return true
            }
            let useFX=fx.begin(s.serial)
            var i=0
            if s.host>now {
                let offset=Int((AVAudioTime.seconds(forHostTime:s.host-now)*44100*ratio).rounded())
                i=min(n,max(0,offset))
                if i==n && tailFrames==0 {silent.pointee=true}
                silence(0,i,left,right)
                if i==n {return true}
            }
            if s.host != 0 {s.host=0;join()}
            clockFrame.store(s.elapsed,ordering:.relaxed)
            clockHost.store(i==0 ? now:now+AVAudioTime.hostTime(forSeconds:Double(i)/(44100*ratio)),ordering:.releasing)
            // A post-landing takeover can leave a printed echo tail on B.
            // A manual stem edit must leave that full-mix tail. The source
            // cursor already addresses the same sample, even after a pause.
            if s.cursor<s.leadEnd && s.mask != Mask(repeating:1) && s.cursor>=0 {
                s.leadEnd=0;join()
            }
            if s.mask != target {
                target=s.mask;step=(target-level)/256;remaining=256
            }
            // Inspect a single command per block. Only the block containing
            // the beat tries to consume it. Cancel or replacement wins until
            // then, including while another thread is rendering this block.
            let request=hotCue.load(ordering:.acquiring)
            var change = -1
            if request != 0,let pulse=s.pulse {
                change=i+pulse.next(s.cursor)-s.cursor
            }
            while i<n {
                if i==change && hotCue.compareExchange(expected:request,desired:0,ordering:.acquiringAndReleasing).exchanged {
                    let to=Int(request & 0xffff_ffff)
                    if to<s.limit {
                        s.cursor=to;join()
                        // Keep elapsed monotone. Replace the absolute offset
                        // rather than accumulating rounded jump differences.
                        cueOrigin.store(to-s.elapsed,ordering:.releasing)
                        clockFrame.store(s.elapsed,ordering:.relaxed)
                        clockHost.store(now+AVAudioTime.hostTime(forSeconds:Double(i)/(44100*ratio)),ordering:.releasing)
                    }
                }
                if s.cursor>=s.limit {
                    if s.wrap>=0 {s.cursor=s.wrap;join()}
                    else {s.playing=false;hotCue.store(0,ordering:.releasing);finished.store(true,ordering:.releasing);join();silence(i,n,left,right);break}
                }
                let j=s.cursor
                // Most callbacks are a plain stereo span, including a
                // printed transition. Copy only up to the next command,
                // loop, handback or EOF. Joins, FX and stem changes still
                // advance one frame at a time through the normal path.
                if !useFX && tailFrames==0 && remaining==0 &&
                   (j<s.leadEnd || s.voice.count==0 || level==Mask(repeating:1)) {
                    let lead=j<s.leadEnd
                    let pcm=lead ? s.intro:s.dry
                    let begin=lead ? j+pcm.count-s.leadEnd:j
                    let end=lead ? min(s.limit,s.leadEnd):s.limit
                    let stop=change>i ? min(n,change):n
                    let span=min(end-j,stop-i)
                    (left+i).update(from:pcm.l!+begin,count:span)
                    (right+i).update(from:pcm.r!+begin,count:span)
                    last=pcm.sample(begin+span-1)
                    i+=span;s.cursor+=span;s.elapsed+=span
                    continue
                }
                if remaining>0 {
                    remaining-=1;level=remaining==0 ? target:level+step
                }
                if j<s.leadEnd {
                    let v=s.intro.sample(j+s.intro.count-s.leadEnd)
                    emit(useFX ? fx.process(v,at:j):v,i,left,right)
                }else if level==Mask(repeating:1) || s.voice.count==0 {
                    // No stem file is even read during full-mix playback.
                    let v=s.dry.sample(j)
                    emit(useFX ? fx.process(v,at:j):v,i,left,right)
                }else{
                    // Residual instruments = dry - vocals - drums - bass.
                    // Avoid accessing any muted stem that cannot affect output.
                    var v=s.dry.sample(j)*level.w
                    if level.x != level.w {v+=s.voice.sample(j)*(level.x-level.w)}
                    if level.y != level.w {v+=s.drums.sample(j)*(level.y-level.w)}
                    if level.z != level.w {v+=s.bass.sample(j)*(level.z-level.w)}
                    emit(useFX ? fx.process(v,at:j):v,i,left,right)
                }
                i+=1;s.cursor+=1;s.elapsed+=1
            }
            return true
        }
        if done==nil {
            // Never wait in a hardware callback, even if a control thread
            // is temporarily descheduled during a command.
            lost.wrappingAdd(1,ordering:.relaxed);join();silence(0,n,left,right);join()
        }
        trim.render(left,right,n,active:!silent.pointee.boolValue,host:now,ratio:ratio)
        return noErr
    }
}

final class StemRack {
    static let all:[Double]=[1,1,1,1]
    static let labels=["Vocal","Drums","Bass","Instr."]
    // Instantiate the graph only when connected. Offline source verification
    // needs neither an audio output nor an installed mixer Audio Unit.
    private(set) lazy var bus=AVAudioMixerNode()
    private let source=DeckSource()
    private(set) lazy var node:AVAudioSourceNode = {
        let signal=source
        return AVAudioSourceNode(format:stereo){silent,t,n,out in signal.render(silent,t,n,out)}
    }()
    private var pulse:HotCueGrid?,press:UInt64=0
    private(set) var parts:SongParts?
    private var dry:AVAudioPCMBuffer?,intro:AVAudioPCMBuffer?
    private(set) var scheduled=false,values=StemRack.all
    private(set) var solo:Int?
    private var prior=StemRack.all
    var ready:Bool {parts != nil}
    var changed:Bool {values != Self.all}
    var trim:ChannelLevel {source.trim.target}
    func applyFX(_ code:UInt64){source.fx.publish(code)}
    var missed:Int {source.lost.load(ordering:.relaxed)}
    var ended:Bool {source.finished.load(ordering:.acquiring)}
    var cueStart:Double? {
        let frame=source.cueOrigin.load(ordering:.acquiring)
        return frame==Int.min ? nil:Double(frame)/44100
    }
    var pendingPad:Int? {
        let word=source.hotCue.load(ordering:.acquiring)
        return word==0 ? nil:Int((word>>32)&7)
    }
    func cancelHotCue(){source.hotCue.store(0,ordering:.releasing)}
    @discardableResult func queueHotCue(_ j:Int,at frame:Int,grid:Double,beat:Double)->Bool {
        guard (0...7).contains(j),let dry,frame>=0,frame<dry.frameLength,
              let pulse,pulse==HotCueGrid(grid,beat),!ended else{return false}
        press=press%0x1fff_ffff+1
        let word=(press<<35) | (UInt64(j)<<32) | UInt64(frame)
        source.hotCue.store(word,ordering:.releasing)
        if ended {cancelHotCue();return false}
        return true
    }
    var clock:(elapsed:Double,host:UInt64) {
        let host=source.clockHost.load(ordering:.acquiring)
        return (Double(source.clockFrame.load(ordering:.relaxed))/44100,host)
    }
    deinit {stop()}
    func setRate(_ value:Float){source.tempo.store(value,ordering:.relaxed)}
    func connect(_ engine:AVAudioEngine,to parent:AVAudioNode) {
        engine.attach(bus);engine.attach(node)
        engine.connect(node,to:bus,format:stereo)
        engine.connect(bus,to:parent,format:stereo)
    }
    @discardableResult func attach(_ decoded:SongParts,to pcm:AVAudioPCMBuffer)->Bool {
        guard parts==nil,dry==nil || dry===pcm,decoded.vocals.frameLength==pcm.frameLength,
              decoded.drums.frameLength==pcm.frameLength,decoded.bass.frameLength==pcm.frameLength else{return false}
        parts=decoded
        if dry===pcm {
            source.arriving=(Channels(decoded.vocals),Channels(decoded.drums),Channels(decoded.bass))
            source.pending.store(true,ordering:.releasing)
            scheduled=true
        }
        return true
    }
    func load(_ parts:SongParts?) {
        stop();self.parts=parts;laneGain=1;values=Self.all;prior=Self.all;solo=nil
    }
    // Only the atomic mask is touched by the host-clock timer. AppKit reads
    // a separate snapshot so it never overwrites a later audio frame.
    private(set) var laneGain=1.0
    func automate(_ v:SIMD4<Double>){
        let lanes=SIMD4<Float>(Float(v.x),Float(v.y),Float(v.z),Float(v.w))
        source.packedMask.store(DeckSource.pack(lanes),ordering:.relaxed)
    }
    func reflect(_ v:SIMD4<Double>,_ gain:Double) {
        laneGain=gain;solo=nil
        for i in 0...3 {values[i]=v[i]}
    }
    func set(_ parts:[Double],solo selected:Int?=nil) {
        laneGain=1
        guard parts.count==4 else{return}
        values=parts.map{clamp($0)};solo=selected
        let v=SIMD4(Float(values[0]),Float(values[1]),Float(values[2]),Float(values[3]))
        source.packedMask.store(DeckSource.pack(v),ordering:.relaxed)
    }
    func toggle(_ index:Int) {
        guard (0..<4).contains(index) else{return}
        var v=values;v[index]=v[index]>0.5 ? 0:1
        set(v)
    }
    func isolate(_ index:Int){
        guard (0..<4).contains(index) else{return}
        if solo==index {set(prior);return}
        if solo==nil {prior=values}
        set((0..<4).map{$0==index ? 1:0},solo:index)
    }
    func instrumental(){
        let noVoice:[Double]=[0,1,1,1]
        set(values==noVoice ? Self.all:noVoice)
    }
    func stop(){
        cancelHotCue();pulse=nil
        source.plan.withLockUnchecked {s in
            source.pending.store(false,ordering:.releasing)
            let generation=s.serial &+ 1
            s=DeckSource.Schedule();s.serial=generation
        }
        source.clockHost.store(0,ordering:.releasing);source.clockFrame.store(0,ordering:.relaxed)
        source.cueOrigin.store(.min,ordering:.releasing)
        source.finished.store(false,ordering:.releasing)
        scheduled=false;intro=nil;dry=nil
    }
    func pause(){cancelHotCue();source.plan.withLockUnchecked{$0.playing=false;$0.serial &+= 1}}
    func resume(){source.plan.withLockUnchecked{$0.playing=true;$0.serial &+= 1}}
    func play(_ pcm:AVAudioPCMBuffer,first:Int,end:Int,repeatFrom:Int?=nil,
              lead:AVAudioPCMBuffer?=nil,at:AVAudioTime?=nil,grid:Double=0,beat:Double=0) {
        guard first>=0,first<end,end<=pcm.frameLength,
              repeatFrom.map({(0..<end).contains($0)}) ?? true else{return}
        cancelHotCue()
        var next=DeckSource.Schedule()
        pulse=repeatFrom==nil && lead==nil && end==pcm.frameLength ? HotCueGrid(grid,beat):nil
        next.pulse=pulse
        next.dry=Channels(pcm)
        next.voice=Channels(parts?.vocals);next.drums=Channels(parts?.drums);next.bass=Channels(parts?.bass)
        next.mask=SIMD4(Float(values[0]),Float(values[1]),Float(values[2]),Float(values[3]))
        next.cursor=first;next.limit=end;next.wrap=repeatFrom ?? -1
        if let lead {
            // Keep the original source and its stems in one coordinate
            // system. Only the printed lead may begin before frame zero.
            next.intro=Channels(lead);next.leadEnd=first
            next.cursor=first-next.intro.count
        }
        next.host=at?.hostTime ?? 0;next.playing=true
        source.packedMask.store(DeckSource.pack(next.mask),ordering:.relaxed)
        source.plan.withLockUnchecked{
            source.pending.store(false,ordering:.releasing);next.serial=$0.serial &+ 1;$0=next
            source.cueOrigin.store(.min,ordering:.releasing)
        }
        dry=pcm;intro=lead;scheduled=parts != nil
    }
}
extension Deck {
    var programGain:Float {
        get {stems.trim.value}
        set {stems.trim.value=newValue}
    }
}

// Offline probe of the *same* render callback used by the decks. Only runs
// on a private rack disconnected from the engine, in the muted CLI check.
extension StemRack {
    static func verifySplit(_ audio:AVAudioPCMBuffer,_ parts:SongParts)throws->Double {
        let n=1024,end=Int(audio.frameLength)
        guard end>=n*7,let output=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(n)) else{
            throw BuildFailure("Audio too short to test stem switches")
        }
        output.frameLength=AVAudioFrameCount(n)
        let rack=StemRack()
        rack.load(parts)
        var stamp=AudioTimeStamp(),silent:ObjCBool=false
        let outputChannels=Channels(output)
        let dry=Channels(audio),vocals=Channels(parts.vocals),drums=Channels(parts.drums),bass=Channels(parts.bass)
        var error:Float=0
        for first in [0,(end-n*7)/2,end-n*7] {
            rack.set(Self.all)
            rack.play(audio,first:first,end:end)
            var last=SIMD4<Float>(repeating:1)
            for step in 0..<7 {
                var mask=SIMD4<Float>(repeating:0)
                switch step {
                case 0,6: mask=SIMD4(repeating:1);rack.set(Self.all)
                case 5: rack.set([0,0,0,0])
                default: mask[step-1]=1;rack.isolate(step-1)
                }
                let ok=rack.source.render(&silent,&stamp,output.frameLength,output.mutableAudioBufferList)
                guard ok==noErr,!silent.boolValue,rack.missed==0 else{throw BuildFailure("Stem render interrupted")}
                for i in (step==0 ? 128:0)..<n {
                    // Check all 256 interpolation frames, plus the steady state.
                    let ratio=min(1,Float(i+1)/256)
                    let gains=last+(mask-last)*ratio
                    let j=first+n*step+i
                    let v=vocals.sample(j),d=drums.sample(j),b=bass.sample(j)
                    let instrumental=dry.sample(j)-v-d-b
                    let expected=(v*gains.x+d*gains.y)+(b*gains.z+instrumental*gains.w)
                    let delta=outputChannels.sample(i)-expected
                    guard delta.x.isFinite && delta.y.isFinite else{throw BuildFailure("Invalid stem sample")}
                    error=max(error,abs(delta.x),abs(delta.y))
                }
                last=mask
            }
        }
        guard error<0.00001 else{throw BuildFailure("Stem mask mismatch \(error)")}
        return Double(error)
    }
}

extension StemRack {
    // Synthetic stereo ramp, disconnected from any device. Exercise the
    // real render callback at fractional beat periods and odd block sizes.
    static func verifyHotCue() throws {
        func require(_ pass:Bool,_ label:String)throws {
            if !pass {throw BuildFailure("Hot cue • "+label)}
        }
        let length=44100*8,grid=0.087,beat=60/127.65
        let audio=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(length))!
        audio.frameLength=audio.frameCapacity
        let samples=audio.floatChannelData!
        for i in 0..<length {
            samples[0][i]=Float(i)/Float(length);samples[1][i] = -samples[0][i]
        }
        let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:2048)!
        var stamp=AudioTimeStamp(),silent:ObjCBool=false
        let rack=StemRack()
        rack.setRate(1.073)
        var cursor=9123,elapsed=0
        rack.play(audio,first:cursor,end:length,grid:grid,beat:beat)
        func render(_ n:Int)throws {
            out.frameLength=AVAudioFrameCount(n)
            let code=rack.source.render(&silent,&stamp,out.frameLength,out.mutableAudioBufferList)
            try require(code==noErr && !silent.boolValue && rack.missed==0,"render")
        }
        try render(379);cursor+=379;elapsed+=379
        for (pad,to) in [154932,2200,171813,602,192480,0,12458,103024].enumerated() {
            let index=ceil((Double(cursor)/44100-grid)/beat)
            let trigger=Int(((grid+index*beat)*44100).rounded())
            let at=elapsed+(trigger-cursor)
            try require(rack.queueHotCue(3,at:900,grid:grid,beat:beat),"arm")
            try require(rack.queueHotCue(pad,at:to,grid:grid,beat:beat) && rack.pendingPad==pad,"replace")
            var step=0
            while elapsed<at+256 {
                let n=[257,1024,191,509,1731][step%5]
                try render(n)
                for j in 0..<n {
                    let t=elapsed+j-at
                    let expected:Float
                    if t<0 {expected=samples[0][cursor+j]}
                    else {
                        let value=samples[0][to+t],u=Float(max(0,127-t))/128
                        expected=value+(samples[0][trigger-1]-value)*(u*u*(3-2*u))
                    }
                    try require(abs(out.floatChannelData![0][j]-expected)<1e-6 &&
                                abs(out.floatChannelData![1][j]+expected)<1e-6,"sample at beat offset \(t)")
                }
                if elapsed<=at && at<elapsed+n {
                    let here=(rack.cueStart ?? 0)+rack.clock.elapsed
                    try require(abs(here-Double(to)/44100)<1e-8 && rack.pendingPad==nil,"absolute clock")
                }
                cursor+=n;elapsed+=n;step+=1
            }
            cursor=to+(elapsed-at)
            try require(abs((rack.cueStart ?? 0)+Double(elapsed-cursor)/44100)<1e-8,"repeated jump")
        }
        for action in 0...2 {
            try require(rack.queueHotCue(5,at:99,grid:grid,beat:beat),"rearm")
            if action==0 {rack.cancelHotCue()}
            if action==1 {rack.pause();rack.resume()}
            if action==2 {
                rack.stop();cursor=902
                rack.play(audio,first:cursor,end:length,grid:grid,beat:beat)
                try require(rack.cueStart==nil,"stale clock")
            }
            try require(rack.pendingPad==nil,"stale request")
            for _ in 0..<24 {try render(1024);cursor+=1024}
            try require(out.floatChannelData![0][1023]==samples[0][cursor-1],"late launch")
        }
        rack.play(audio,first:0,end:length,repeatFrom:0,grid:grid,beat:beat)
        try require(!rack.queueHotCue(0,at:300,grid:grid,beat:beat),"loop")
        rack.play(audio,first:0,end:length)
        try require(!rack.queueHotCue(0,at:300,grid:grid,beat:beat),"no clock")
        // The printed lead can start before source frame zero and finish
        // midway through a callback. Neither buffer may lose a sample.
        let lead=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:743)!
        lead.frameLength=743
        for c in 0...1 {lead.floatChannelData![c].update(from:samples[c]+27000,count:743)}
        rack.play(audio,first:103,end:length,lead:lead)
        try render(467);try render(733)
        for c in 0...1 {
            for i in 0..<733 {
                let j=i<276 ? 27000+467+i:103+i-276
                try require(out.floatChannelData![c][i]==samples[c][j],"printed lead handback")
            }
        }
        rack.play(audio,first:length-700,end:length,repeatFrom:length-1000)
        try render(1075)
        try require(out.floatChannelData![0][1074]==samples[0][length-626],"loop span")
        rack.pause();try render(47)
        let tail=out.floatChannelData![0][46]
        rack.resume();try render(63)
        try require(tail>0.1 && abs(out.floatChannelData![0][0]-tail)<0.001,"interrupted fade")
        print("Hot cues • 8 exact frame switches, stereo joins, replacement, cancellation, pause, reload, loops and printed handback passed")
    }
}
