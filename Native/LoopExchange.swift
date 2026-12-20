import AVFoundation
import Accelerate

// Keep the transport position inside the captured two or four beats until release.
// The unwrapped player clock still advances and can be used for phase trim.
struct LoopPassage {
    let from:Double,point:Double,period:Double,total:Double
    let host:UInt64
    func read(_ raw:Double)->Double {
        let t=raw-from
        return t>=0 && t<total ? point+t.truncatingRemainder(dividingBy:period):raw
    }
}

// Keep the singer gates with the rendered channels. Old performances
// repeated the full recordings. A missing stem also leaves that side sung.
struct LoopVocalMask:Codable,Equatable {
    let out,into:Bool
    static let unmasked=Self(out:false,into:false)
}

// Every repeat starts on its own rounded ideal sample. Rounding the length
// once and multiplying would slowly move the last kick off the beat.
struct LoopSignal {
    let left:AVAudioPCMBuffer,right:AVAudioPCMBuffer
    let startB:Double
    let period:Int
    let vocalMask:LoopVocalMask
    init(left:AVAudioPCMBuffer,right:AVAudioPCMBuffer,startB:Double,period:Int,
         vocalMask:LoopVocalMask = .unmasked) {
        self.left=left;self.right=right;self.startB=startB;self.period=period
        self.vocalMask=vocalMask
    }
    init?(_ e:Edit) {
        let length=e.bassMatch?.period ?? 2
        let incoming=e.hit-Double(length)*e.b.beat
        guard e.isLoopExchange,
              let first=Self.banks(e.a,point:e.start,beats:e.beats,length:length,
                                   backing:e.loopBacking(incoming:false)),
              let second=Self.banks(e.b,point:incoming,beats:e.beats,length:length,
                                    backing:e.loopBacking(incoming:true),release:e.hit) else{return nil}
        if let match=e.bassMatch {
            guard BassBender.apply(match,to:first.pcm,side:e.a,at:e.start) else{return nil}
            Self.answer(e,into:second.pcm)
        }
        left=first.pcm;right=second.pcm;startB=incoming;period=length
        vocalMask=LoopVocalMask(out:first.masked,into:second.masked)
    }
    // Bring forward the hats and claps from B's next phrase while the
    // bent bass settles. Exchange only the tops of the two kits. The
    // matched low rhythm and the final bar leading into B stay intact.
    private static func answer(_ e:Edit,into bank:AVAudioPCMBuffer) {
        let side=e.b,beat=side.beat
        let count=e.beats>=32 ? 8:4
        let span=Double(count)*beat
        let head=Int(((e.beats-4-Double(count))*beat*rate).rounded())
        let size=Int((span*rate).rounded())
        guard e.beats>=16,head>=0,head+size<=bank.frameLength,
              let map=side.bassMap,map.kitPresence(e.hit,beat,count)>0.53,
              let kit=map.kit(side,origin:e.hit,span:span),
              let src=kit.buffer.floatChannelData,let dst=bank.floatChannelData else{return}
        let offset=Int((e.hit*rate).rounded())-kit.base
        guard offset>=0,offset+size<=kit.buffer.frameLength else{return}
        let fade=Float(1/(beat*rate*0.52))
        for c in 0...1 {
            var low:Float=0,body:Float=0
            for j in 0..<size {
                let i=head+j
                let change=src[c][offset+j]-dst[c][i]
                low+=0.18*(change-low)
                let high=change-low
                body+=0.18*(high-body)
                let t=min(1,Float(min(j,size-1-j))*fade)
                dst[c][i]+=0.73*t*t*(3-2*t)*(high-body)
            }
        }
    }
    private static func banks(_ side:SongSide,point:Double,beats:Double,length:Int,
                              backing:Bool,release:Double?=nil)->(pcm:AVAudioPCMBuffer,masked:Bool)? {
        let offset=Int((point*rate).rounded()),span=Double(length)*side.beat*rate
        let size=Int((beats*side.beat*rate).rounded())
        let landing=release.map{Int(($0*rate).rounded())-offset} ?? 0
        guard offset>=0,offset+Int(span.rounded(.up))<=side.pcm.frameLength,size>0,
              landing>=0,offset+landing<=side.pcm.frameLength,
              let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(size)) else{return nil}
        clip.frameLength=clip.frameCapacity
        let pre=min(309,offset),samples=Int(ceil(span))+pre
        // Build a single backing excerpt with its real pre-roll. Even a
        // 16-repeat performance reads just one short stem from disk.
        let bed=backing ? side.stem?.excerpt(side.pcm,at:offset-pre,count:samples):nil
        let repeats=Int(beats)/length
        for c in 0...1 {
            let from=side.pcm.floatChannelData![c]+offset,into=clip.floatChannelData![c]
            let reduced=bed?.floatChannelData?[c]
            if let reduced {vDSP_vsub(reduced,1,from-pre,1,reduced,1,vDSP_Length(samples))}
            func source(_ cycle:Int)->UnsafeMutablePointer<Float> {
                guard let reduced,cycle<repeats,cycle != (release==nil ? 0:repeats-1) else{return from}
                return reduced+pre
            }
            for i in 0..<repeats {
                let head=Int((Double(i)*span).rounded()),end=Int((Double(i+1)*span).rounded())
                (into+head).update(from:source(i),count:end-head)
                // A fractional repeat can differ by one frame from the
                // absolute release. Meet the actual next source sample.
                let target=end==size ? landing:0
                if target==end-head {continue}
                let overlap=min(309,max(88,offset+target),end-head)
                let next=source(i+1)
                for n in 0..<overlap {
                    let p=end-overlap+n
                    let t=Float(n+1)/Float(overlap)
                    // If the cue is at frame zero, there is no pre-roll.
                    // Approach its first real value instead of jumping
                    // from a fabricated zero into the next attack.
                    let sample=next[max(-offset,target+n-overlap)]
                    into[p]+=(sample-into[p])*t*t*(3-2*t)
                }
            }
        }
        return (clip,bed != nil)
    }
}

extension Edit {
    /// Long matched loops play A's vocal once on capture, then B's once on
    /// the pickup. Only the backing repeats. Stage and audio share the gate
    /// and source clock, including short loops without separated vocals.
    fileprivate func loopBacking(incoming:Bool)->Bool {
        if let loopVocalMask {return incoming ? loopVocalMask.into:loopVocalMask.out}
        let side=incoming ? b:a
        guard beats>=16,let match=bassMatch,let stem=side.stem,
              stem.frames==Int(side.pcm.frameLength) else{return false}
        let span=Double(match.period)*side.beat
        let origin=incoming ? hit-span:start
        return stem.voiced(origin,origin+span)>0.04
    }
    func loopVocalSeconds(atBeat z:Double,incoming:Bool)->Double? {
        let length=Double(bassMatch?.period ?? 2)
        if z>=beats {return incoming ? hit+(z-beats)*b.beat:nil}
        if z<0 {return incoming ? nil:start+z*a.beat}
        if loopBacking(incoming:incoming) && (incoming ? z<beats-length:z>=length) {return nil}
        let phase=z.truncatingRemainder(dividingBy:length)
        return incoming ? hit+(phase-length)*b.beat:start+phase*a.beat
    }
    var isLoopExchange:Bool {
        kind==16 && (bars==2 && bassMatch==nil || BassPlan.supports(bars) && bassMatch?.valid==true) &&
            a.known && b.known && hit+0.00001>=Double(bassMatch?.period ?? 2)*b.beat &&
            abs(a.beat/a.speed-b.beat/b.speed)<0.002
    }
    var onDeck:Bool {liveExchange(kind) || isLoopExchange}
}

extension SetRow {
    // SetBuilder offers Loop Swap only for a tempo-locked pair with two
    // clean incoming beats. Manual tempo jumps keep their printed echo exit.
    var onDeck:Bool {liveExchange(style) || style==16}
}
