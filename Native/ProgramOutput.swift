import AVFoundation
import Accelerate
import Synchronization

// All live sources, including sampler pads, meet at the same stereo bus.
// The Apple peak limiter is the last line of defence against summed peaks.
// Normal loudness matching and EQ still happen independently on each deck.
final class ProgramOutput {
    let mix=AVAudioMixerNode(),safetyTrim=AVAudioMixerNode()
    private let limiter=AVAudioUnitEffect(audioComponentDescription:AudioComponentDescription(
        componentType:kAudioUnitType_Effect,componentSubType:kAudioUnitSubType_PeakLimiter,
        componentManufacturer:kAudioUnitManufacturer_Apple,componentFlags:0,componentFlagsMask:0))
    private let overloaded=Atomic<Bool>(false)
    private let left=Atomic<UInt32>(0),right=Atomic<UInt32>(0)
    private var lastRead=0.0
    private(set) var levelDB=SIMD2<Double>(repeating:-96)
    // The render tap publishes only two scalar sample peaks. Retain the
    // highest block until AppKit consumes it, even if a drawing tick is late.
    func readPeaks(_ buffer:AVAudioPCMBuffer) {
        guard buffer.frameLength>0,let p=buffer.floatChannelData else{return}
        var a:Float=0,b:Float=0
        vDSP_maxmgv(p[0],1,&a,vDSP_Length(buffer.frameLength))
        if buffer.format.channelCount>1 {
            vDSP_maxmgv(p[1],1,&b,vDSP_Length(buffer.frameLength))
        }else{b=a}
        if !a.isFinite {a=1}
        if !b.isFinite {b=1}
        if max(a,b)>0.99 {overloaded.store(true,ordering:.relaxed)}
        // Bit ordering agrees with magnitude ordering for finite positive floats.
        _=left.max(a.bitPattern,ordering:.relaxed)
        _=right.max(b.bitPattern,ordering:.relaxed)
    }
    private(set) var warningUntil=0.0
    private(set) var roomFeed:RoomFeed?
    func connect(_ engine:AVAudioEngine,allowCueReturn:Bool=false) {
        engine.attach(mix);engine.attach(limiter);engine.attach(safetyTrim)
        engine.connect(mix,to:limiter,format:stereo)
        engine.connect(limiter,to:safetyTrim,format:stereo)
        engine.connect(safetyTrim,to:engine.mainMixerNode,format:stereo)
        AudioUnitSetParameter(limiter.audioUnit,kLimiterParam_PreGain,kAudioUnitScope_Global,0,0,0)
        safetyTrim.outputVolume=0.89
        if allowCueReturn {roomFeed=RoomFeed.install(limiter)}
        mix.installTap(onBus:0,bufferSize:1024,format:stereo){[weak self] buffer,_ in
            self?.readPeaks(buffer)
        }
    }
    func checkLevel(_ now:Double) {
        if overloaded.exchange(false,ordering:.relaxed){warningUntil=now+1.25}
        let decay=max(0,now-lastRead)*24
        lastRead=now
        let peaks=SIMD2(Float(bitPattern:left.exchange(0,ordering:.relaxed)),Float(bitPattern:right.exchange(0,ordering:.relaxed)))
        for i in 0...1 {
            let sample=Double(peaks[i])
            let db=sample>0.000016 ? 20*log10(sample) : -96
            levelDB[i]=max(db,levelDB[i]-decay)
        }
    }
}
