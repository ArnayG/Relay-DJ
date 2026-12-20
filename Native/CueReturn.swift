import AVFoundation
import os
import Synchronization

/// One-way return from the booth's limiter into the private audio graph.
/// Each private output gets a new ring and reader. No sample ever travels
/// back to the speakers. The two devices may run on different sample clocks.
final class CueReturn: @unchecked Sendable {
    private static let capacity=32768
    private let left=UnsafeMutablePointer<Float>.allocate(capacity:capacity)
    private let right=UnsafeMutablePointer<Float>.allocate(capacity:capacity)
    private let writeEnd=Atomic<Int>(0),readEnd=Atomic<Int>(0)
    private let overflow=Atomic<Bool>(false),quantum=Atomic<Int>(0)
    private let ready=Atomic<Bool>(false)
    private let faults=Atomic<Int>(0)
    private let distance=Atomic<Int>(0)

    // Only the private render callback touches these fields.
    private var fraction=0.0,speed=1.0
    private var last=SIMD2<Float>.zero
    private var fade=0
    private var primed=false
    private var biggestRead=0

    init(){
        left.initialize(repeating:0,count:Self.capacity)
        right.initialize(repeating:0,count:Self.capacity)
    }
    deinit {left.deallocate();right.deallocate()}

    var active:Bool {ready.load(ordering:.acquiring)}
    var recoveries:Int {faults.load(ordering:.relaxed)}
    var delay:Double {Double(distance.load(ordering:.relaxed))/rate}

    /// Single producer. Never wait for a headphone device, allocate, or
    /// overwrite a sample it hasn't consumed. Discard stale audio on overrun.
    func send(_ a:UnsafePointer<Float>?,_ b:UnsafePointer<Float>?,_ count:Int) {
        guard count>0,count<=Self.capacity/4 else{return}
        let start=writeEnd.load(ordering:.relaxed)
        guard start-readEnd.load(ordering:.acquiring)<=Self.capacity-count else{
            overflow.store(true,ordering:.releasing)
            return
        }
        if count>quantum.load(ordering:.relaxed) {quantum.store(count,ordering:.relaxed)}
        let offset=start & (Self.capacity-1)
        let first=min(count,Self.capacity-offset)
        if let a,let b {
            (left+offset).update(from:a,count:first)
            (right+offset).update(from:b,count:first)
            if first<count {
                left.update(from:a+first,count:count-first)
                right.update(from:b+first,count:count-first)
            }
        } else {
            (left+offset).update(repeating:0,count:first)
            (right+offset).update(repeating:0,count:first)
            if first<count {
                left.update(repeating:0,count:count-first)
                right.update(repeating:0,count:count-first)
            }
        }
        writeEnd.store(start+count,ordering:.releasing)
    }

    /// A gentle occupancy servo absorbs independent USB crystal drift. The
    /// output clock never drives, delays or changes pitch on the main bus.
    @discardableResult
    func pull(_ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>,_ count:Int)->Bool {
        guard count>0 else{return false}
        let end=writeEnd.load(ordering:.acquiring)
        var start=readEnd.load(ordering:.relaxed),available=end-start
        biggestRead=max(biggestRead,min(8192,count))
        let block=max(quantum.load(ordering:.relaxed),biggestRead)
        let target=max(1024,min(Self.capacity/2,block*2+32))
        let lagged=overflow.exchange(false,ordering:.acquiring) || available>target+max(3072,3*block)
        if lagged || count>8192 || available<count+Int(ceil(Double(count)*0.002))+2 || (!primed && available<target) {
            if primed {
                _=faults.wrappingAdd(1,ordering:.relaxed)
                ready.store(false,ordering:.releasing)
                primed=false;speed=1;fraction=0;fade=0
                readEnd.store(end,ordering:.releasing)
            }else if lagged {readEnd.store(end,ordering:.releasing)}
            let drain=min(count,128)
            let audible=last != .zero
            if audible {
                for j in 0..<drain {
                    let v=last*(1-Float(j+1)/Float(drain))
                    l[j]=v.x;r[j]=v.y
                }
                last = .zero
            }
            let quiet=audible ? drain:0
            (l+quiet).update(repeating:0,count:count-quiet)
            (r+quiet).update(repeating:0,count:count-quiet)
            return audible
        }
        if !primed {
            if available>target {start=end-target;available=target}
            primed=true;ready.store(true,ordering:.releasing)
        }
        distance.store(available-count/2,ordering:.relaxed)
        let bias=clamp(Double(available-target)*0.000003,-0.002,0.002)
        speed+=(1+bias-speed)*min(1,Double(count)/4410)
        var cursor=fraction
        for i in 0..<count {
            let lo=Int(cursor),idx=(start+lo) & (Self.capacity-1),adj=(idx+1) & (Self.capacity-1)
            let t=Float(cursor-Double(lo))
            let a=SIMD2(left[idx],right[idx]),b=SIMD2(left[adj],right[adj])
            var v=a+(b-a)*t
            if !v.x.isFinite || !v.y.isFinite {v = .zero}
            if fade<128 {fade+=1;v*=Float(fade)/128}
            l[i]=v.x;r[i]=v.y
            cursor+=speed
        }
        last=SIMD2(l[count-1],r[count-1])
        fraction=cursor-Double(Int(cursor))
        readEnd.store(start+Int(cursor),ordering:.releasing)
        return true
    }

    func sourceNode()->AVAudioSourceNode {
        AVAudioSourceNode(format:stereo){ [self] silent,_,frames,data in
            let buffers=UnsafeMutableAudioBufferListPointer(data)
            guard buffers.count==2,let l=buffers[0].mData,let r=buffers[1].mData,
                  buffers[0].mDataByteSize>=frames*4,buffers[1].mDataByteSize>=frames*4 else{return kAudio_ParamError}
            let valid=pull(l.assumingMemoryBound(to:Float.self),r.assumingMemoryBound(to:Float.self),Int(frames))
            silent.pointee=ObjCBool(!valid)
            return noErr
        }
    }
}

/// Installed once on the main limiter. The slot is empty unless a physical
/// headphone device is selected and a pre-fader cue is active.
final class RoomFeed:@unchecked Sendable {
    private let slot=OSAllocatedUnfairLock<CueReturn?>(initialState:nil)
    private let enabled=Atomic<Bool>(false)
    fileprivate func publish(_ data:UnsafeMutablePointer<AudioBufferList>?,_ frames:Int,_ silent:Bool) {
        guard enabled.load(ordering:.acquiring) else{return}
        _=slot.withLockIfAvailableUnchecked { receiver in
            guard let receiver else{return}
            if silent {receiver.send(nil,nil,frames);return}
            guard let data else{return}
            let pcm=UnsafeMutableAudioBufferListPointer(data)
            guard pcm.count==2,pcm[0].mNumberChannels==1,pcm[1].mNumberChannels==1,
                  Int(pcm[0].mDataByteSize)>=frames*4,Int(pcm[1].mDataByteSize)>=frames*4 else{return}
            receiver.send(pcm[0].mData?.assumingMemoryBound(to:Float.self),
                          pcm[1].mData?.assumingMemoryBound(to:Float.self),frames)
        }
    }
    func listen(_ pipe:CueReturn?) {
        enabled.store(false,ordering:.releasing)
        slot.withLock{$0=pipe}
        enabled.store(pipe != nil,ordering:.releasing)
    }

    /// Bind lifetime to the effect object held by the audio engine. An
    /// output change can tear down Audition while main audio keeps playing.
    static func install(_ effect:AVAudioUnitEffect)->RoomFeed? {
        let feed=RoomFeed(),context=Unmanaged.passUnretained(feed).toOpaque()
        guard AudioUnitAddRenderNotify(effect.audioUnit,relayRoomPost,context)==noErr else{return nil}
        objc_setAssociatedObject(effect,context,feed,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return feed
    }
}
private func relayRoomPost(_ context:UnsafeMutableRawPointer,_ flags:UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                           _ time:UnsafePointer<AudioTimeStamp>,_ bus:UInt32,_ frames:UInt32,
                           _ data:UnsafeMutablePointer<AudioBufferList>?)->OSStatus {
    guard bus==0,flags.pointee.contains(.unitRenderAction_PostRender),
          !flags.pointee.contains(.unitRenderAction_PostRenderError) else{return noErr}
    let feed=Unmanaged<RoomFeed>.fromOpaque(context).takeUnretainedValue()
    feed.publish(data,Int(frames),flags.pointee.contains(.unitRenderAction_OutputIsSilence))
    return noErr
}

/// This object is created only inside the selected private PFL engine.
/// The mixer after the two legs has its own peak limiter. Headphone level
/// acts after that limiter and cannot alter the source being captured.
final class HeadphoneBlend {
    let pipe=CueReturn()
    let cueBus=AVAudioMixerNode(),roomBus=AVAudioMixerNode()
    init(_ engine:AVAudioEngine,_ destination:AVAudioNode,_ amount:Float) {
        let room=pipe.sourceNode()
        engine.attach(cueBus);engine.attach(roomBus);engine.attach(room)
        engine.connect(room,to:roomBus,format:stereo)
        engine.connect(roomBus,to:destination,format:stereo)
        engine.connect(cueBus,to:destination,format:stereo)
        set(amount)
    }
    static func gains(_ value:Float)->(cue:Float,room:Float) {
        guard value.isFinite,value>0 else{return (1,0)}
        guard value<1 else{return (0,1)}
        let angle=value * .pi/2
        return (cos(angle),sin(angle))
    }
    func set(_ value:Float) {
        let gains=Self.gains(value)
        cueBus.outputVolume=gains.cue
        roomBus.outputVolume=gains.room
    }
}
