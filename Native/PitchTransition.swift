import AVFoundation
import Accelerate

/// A performance is attached to the exact printed PCM, like DrumSource.
/// The display follows the incoming deck's sample clock, not an AppKit timer.
/// There is no second sampler triggering on top of the mix.
extension PitchPerformance {
    private static var key:UInt8=0
    func mark(_ clip:AVAudioPCMBuffer) {
        guard valid else{return}
        objc_setAssociatedObject(clip,&Self.key,self,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    static func read(_ clip:AVAudioPCMBuffer)->Self? {
        objc_getAssociatedObject(clip,&Self.key) as? Self
    }
    // x = pad height, y = light level, z = time inside this actual note,
    // w = fraction of the answer already performed. Rests contain no light.
    func exposure(at beat:Double)->SIMD4<Float> {
        guard !taps.isEmpty,let i=taps.lastIndex(where:{$0.at<=beat}) else{return .zero}
        let tap=taps[i],u=clamp((beat-tap.at)/tap.gate)
        let attack=clamp((beat-tap.at)/min(0.045,tap.gate*0.2))
        let decay=clamp((1-u)*4)
        let light=tap.velocity*attack*decay*(1-0.32*u)
        return SIMD4(Float(tap.pad)/7,Float(light),Float(u),Float(Double(i)+u)/Float(taps.count))
    }
}

/// Prepared on the serial worker. Read exactly the approved strike from A.
/// B contributes drum hits only until its own downbeat.
struct PitchTransition {
    let pcm:AVAudioPCMBuffer,first:Int
    let performance:PitchPerformance
    let retain:[Float]

    static func instrument(_ a:SongSide,part:LeadPhrase.Part,time:Double,span:Double)->AVAudioPCMBuffer? {
        guard time.isFinite,time>=0,span.isFinite,(0.02...3).contains(span),time<=a.length else{return nil}
        let first=Int((time*rate).rounded())
        let count=min(Int(a.pcm.frameLength)-first,Int((span*rate).rounded()))
        guard first>=0,count>0 else{return nil}
        if a.instrumentalOnly && part == .keys {return PitchDSP.excerpt(a.pcm,first:first,count:count)}
        guard let stem=a.stem,let parts=SongParts.read(original:URL(fileURLWithPath:stem.path),
                pcm:a.pcm,first:first,count:count) else{return nil}
        if part == .bass {return parts.bass}
        guard let keys=PitchDSP.excerpt(a.pcm,first:first,count:count) else{return nil}
        for c in 0...1 {
            let dst=keys.floatChannelData![c]
            for piece in [parts.vocals,parts.drums,parts.bass] {
                vDSP_vsub(piece.floatChannelData![c],1,dst,1,dst,1,vDSP_Length(count))
            }
        }
        return keys
    }

    private static func rms(_ source:AVAudioPCMBuffer,first:Int,n:Int)->Double {
        guard first>=0,n>0,first+n<=source.frameLength,let p=source.floatChannelData else{return 0}
        var left:Float=0,right:Float=0
        vDSP_rmsqv(p[0]+first,1,&left,vDSP_Length(n))
        vDSP_rmsqv(p[1]+first,1,&right,vDSP_Length(n))
        return sqrt(Double(left*left+right*right)*0.5)
    }

    /// Restore some of the body lost when a prominent lead is lifted.
    /// Measure both channels together, smooth over whole beats and never
    /// rescue a quiet breakdown. B's first kick and release are untouched.
    func balance(_ clip:AVAudioPCMBuffer,edit e:Edit,landing:Int) {
        guard let p=clip.floatChannelData else{return}
        var prior=1.0,previous=first
        let width=e.unit*rate,step=e.a.speed/e.b.speed
        for i in 4...Int(e.beats) {
            let start=Int(Double(i)*width),count=min(Int(width),landing-start)
            let original=Self.rms(e.a.pcm,first:Int(e.start*rate+Double(start)*step),n:Int(Double(count)*step))
            let level=Self.rms(clip,first:start,n:count)
            let gain=level>0.021 && original>0.027 ? clamp(0.91*original/level,0.93,1.24):1
            let end=i==Int(e.beats) ? landing:start+count/2
            if previous<end {
                let scale=1/Double(end-previous)
                for j in previous..<end {
                    let t=Double(j-previous)*scale
                    let g=Float(prior+(gain-prior)*t*t*(3-2*t))
                    p[0][j]*=g;p[1][j]*=g
                }
            }
            previous=end;prior=gain
        }
        DrumBridge.supportPads(clip,edit:e,landing:landing)
    }

    init(_ e:Edit,landing:Int)throws {
        guard e.kind==PitchArrange.style,[2,4].contains(e.bars),landing>0,
              abs(e.unit/e.b.beat-1)<0.002 else {
            throw BuildFailure("Pitch Play needs two synced decks")
        }
        guard let score=e.pitchPlan ?? PitchArrange.confirmed(e,automatic:true),
              let clipA=Self.instrument(e.a,part:score.phrase.part,time:score.cue.start,span:score.cue.length),
              let bank=score.bank(clipA,usedOnly:true) else{throw BuildFailure(PitchArrange.unavailable)}
        let bar=score.phrase,width=e.unit*rate
        let start=Int((4*width).rounded()),size=landing-start
        let onset=Int(((e.beats-Double(bar.span))*width).rounded())-start
        guard onset>=0,size>onset,
              let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(size)),
              let p=clip.floatChannelData else{throw BuildFailure("Cannot prepare Pitch Play")}
        clip.frameLength=clip.frameCapacity
        for c in 0...1 {p[c].update(repeating:0,count:size)}
        let dry=Self.rms(e.a.pcm,first:Int(e.start*rate),n:Int(4*e.a.beat*rate))
        guard score.place(bank,in:clip,beat:e.unit,offset:start,target:clamp(0.72*dry,0.052,0.117))
            else{throw BuildFailure("Sample ends before the last pad release")}

        // Leave A alone for its opening bar. Introduce high percussion
        // quietly, then make room for the incoming kit beneath the pads.
        // Never subtract a guessed lead from the full B mix. That would
        // let other pitches or the singer give the answer away.
        var keep=[Float](repeating:1,count:size)
        if let kit=e.b.bassMap?.kit(e.b,origin:e.hit,span:Double(bar.span)*e.b.beat),
           let drums=kit.buffer.floatChannelData {
            let base=Int((e.hit*rate).rounded())-kit.base
            let n=min(size-onset,Int(kit.buffer.frameLength)-base)
            func smooth(_ t:Double)->Double {let x=clamp(t);return x*x*(3-2*x)}
            if base>=0,n>0 {
                let length=min(n,onset,Int(4*width))
                for c in 0...1 {
                    var low:Float=0
                    for i in 0..<length {
                        let x=drums[c][base+i]
                        low+=(x-low)*0.084
                        let fade=smooth(Double(i)/width)*smooth(Double(length-1-i)/(width*0.22))
                        p[c][onset-length+i]+=(x-low)*Float(0.23*fade)
                    }
                }
                let level=Self.rms(kit.buffer,first:base,n:n)
                let presence=smooth((level/max(0.06,dry)-0.12)/0.58)
                for j in 0..<n {
                    let t=Double(j)/Double(n)
                    let fade=smooth(Double(j)/(0.04*width))*smooth(Double(n-1-j)/(0.10*width))
                    let weight=(0.15+0.60*smooth((t-0.15)/0.80))*presence
                    keep[onset+j]=Float(sqrt(max(0,1-weight*weight)))
                    for c in 0...1 {p[c][onset+j]+=drums[c][base+j]*Float(weight*fade)}
                }
            }
        }
        let show=PitchPerformance(labels:score.labels,taps:score.taps,
            sample:bar.part == .bass ? "Bass":"Keys",measured:true,
            lead:bar.part.rawValue,span:bar.span,page:score.page.rawValue,cue:score.cue.start)
        guard show.valid else{throw BuildFailure("Invalid phrase boundaries")}
        performance=show;pcm=clip;first=start;retain=keep
    }
}
