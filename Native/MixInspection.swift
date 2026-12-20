import Accelerate
import AVFoundation

/// A second opinion from the actual stereo preview. It can find dead air
/// caused by muting a part even when both unseparated tracks look energetic.
/// Timing, harmony and phrase selection are handled by the planner.
struct MixInspection {
    let opening,arrival,weakest,strongest,quietFor,peak:Double
    let penalty:Double
    let label:String?
    let profile:[Float]

    init?(_ clip:AVAudioPCMBuffer,style:Int,beats:Int,tail:Double) {
        guard let pcm=clip.floatChannelData,clip.format==stereo,clip.frameLength>0,
              (4...256).contains(beats),tail.isFinite,tail>0,tail<32 else{return nil}
        let frames=Int(clip.frameLength),end=frames-Int((tail*rate).rounded())
        guard end>beats*8,end<frames-1 else{return nil}
        let unit=Double(end)/Double(beats)
        @inline(__always) func energy(_ a:Int,_ b:Int)->Double {
            var first:Float=0,second:Float=0
            let count=vDSP_Length(b-a)
            vDSP_svesq(pcm[0]+a,1,&first,count)
            vDSP_svesq(pcm[1]+a,1,&second,count)
            return Double(first+second)*0.5/Double(count)
        }
        func db(_ avg:Double)->Double {10*log10(max(1e-10,avg))}
        // A quarter-beat envelope retains rhythmic detail but bounds the
        // work to one sequential pass and a tiny array per handoff.
        var squares=[Double](),sums=[0.0],quiet=0,run=0
        squares.reserveCapacity(beats*4)
        for cell in 0..<(beats*4) {
            let l=Int((Double(cell)*unit/4).rounded()),r=Int((Double(cell+1)*unit/4).rounded())
            let level=energy(l,r)
            guard level.isFinite else{return nil}
            squares.append(level);sums.append((sums.last ?? 0)+level)
            if level<0.0000025 {run+=r-l;quiet=max(quiet,run)}else{run=0}
        }
        let tailEnergy=energy(end,frames)
        guard tailEnergy.isFinite else{return nil}
        let timedBreak=[5,6,7,8,9,18,24,26,27,30].contains(style)
        // Rolls and throws deliberately make space for the new song. Leave
        // the last beat alone, unless the clip contains sustained silence.
        let limit=squares.count-(timedBreak ? 4:0)
        let width=min(8,limit)
        var low=Double.infinity,high=0.0
        for i in 0...(limit-width) {
            let value=(sums[i+width]-sums[i])/Double(width)
            low=min(low,value);high=max(high,value)
        }
        let start=db(sums[8]/8),finish=db(tailEnergy),trough=db(low),crest=db(high)
        let gap=Double(quiet)/rate
        let maxSample=Double(stereoPeak(clip))
        guard maxSample.isFinite,maxSample>0,finish > -70 else{return nil}
        // Retreat only from substantial evidence. A natural difference in
        // dynamics between songs needn't produce a flat, over-compressed mix.
        let floor=max(-31,min(start,finish)-(timedBreak ? 12:7.5))
        let drop=max(0,floor-trough)
        let jump=max(0,crest-max(-20,start,finish)-4.5)
        let weakArrival=max(0,-28-finish)
        let hole=max(0,gap-(timedBreak ? 0.47:0.26))
        let overload=max(0,maxSample-1)
        let cost=drop*0.64+jump*0.95+weakArrival*0.72+hole*11+overload*10
        opening=start;arrival=finish;weakest=trough;strongest=crest;quietFor=gap;peak=maxSample
        penalty=cost
        if cost<0.8 {label=nil}
        else if hole>0 {label="Brief silence"}
        else if weakArrival>0 {label="Soft entry"}
        else if jump>0 || overload>0 {label="Level rise"}
        else {label="Quiet break"}
        var envelope=[Float]()
        for i in 0..<20 {
            let left=i*squares.count/20,right=max(left+1,(i+1)*squares.count/20)
            let rms=db((sums[right]-sums[left])/Double(right-left))
            envelope.append(Float(clamp((rms+45)/34)))
        }
        profile=envelope
    }
}

extension SetRow {
    func inspect(_ next:SetRow)->MixInspection? {
        guard let clip,style>=0,moveNames.indices.contains(style) else{return nil}
        let beat=next.track.bpm>0 ? 60/next.track.bpm:0.5
        return MixInspection(clip,style:style,beats:4*(blendBars ?? editBars(style)),
                             tail:4*beat/(onDeck ? next.tempo:1))
    }
}
