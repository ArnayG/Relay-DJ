import AVFoundation

/// A tiny two-pad sampler built while printing a transition. The source is
/// always a kit prepared for one of the two decks. No external sample, disk
/// access from a callback or permanent third player is required.
struct EnvelopePercussion {
    let pcm:AVAudioPCMBuffer
    let first:Int

    struct Source {
        let buffer:AVAudioPCMBuffer
        let base:Int
        let origin,beat,step:Double
        let map:BassMap?
    }
    private struct Pad {
        let audio:AVAudioPCMBuffer
        let frame:Int
        let step,gain:Double
    }
    private struct Bank {
        let low,top:Pad
        init?(_ clip:Source) {
            guard clip.beat>0,clip.step>0,clip.buffer.format==stereo,
                  let p=clip.buffer.floatChannelData else{return nil}
            let frames=Int(clip.buffer.frameLength)
            let hop=Int(rate*0.003)
            var bass:Pad?,snare:Pad?,bestBass=0.0,bestSnare=0.0
            // Snap the analysis candidates to an onset in the isolated kit.
            // A weak kick or separator hiss must never replace a real beat.
            for i in 0..<8 {
                let time=clip.origin+Double(i)*clip.beat*0.5
                let at=Int((time*rate).rounded())-clip.base
                let before=max(0,at-min(Int(0.08*clip.beat*rate),Int(0.036*rate)))
                let after=min(frames-hop,at+Int(0.18*clip.beat*rate))
                guard before<after else{continue}
                var onset=at,attack=0.0,prev=0.0
                for k in stride(from:before,to:after,by:hop) {
                    var sum=0.0
                    for j in stride(from:k,to:k+hop,by:3) {
                        sum+=Double(abs(p[0][j])+abs(p[1][j]))
                    }
                    let power=sum*1.5/Double(hop)
                    let delta=(power-0.72*prev)/(1+Double(abs(k-at))/2200)
                    if delta>attack {attack=delta;onset=k}
                    prev=power
                }
                guard attack>0.006 else{continue}
                let a=max(0,onset-hop),end=min(frames,a+Int(rate*0.115))
                guard end-a>6*hop else{continue}
                var sum=0.0,edge=0.0
                for j in stride(from:a+1,to:end,by:3) {
                    let l=Double(p[0][j]),r=Double(p[1][j])
                    let dl=l-Double(p[0][j-1]),dr=r-Double(p[1][j-1])
                    sum+=l*l+r*r
                    edge+=dl*dl+dr*dr
                }
                let rms=sqrt(sum*1.5/Double(end-a))
                guard rms>0.013 else{continue}
                let brightness=clamp(2.4*sqrt(edge/max(sum,0.00001)))
                let info=clip.map?.sample(Double(onset+clip.base)/rate)
                let body=0.56*(info?.kick ?? 0.50)+0.44*(1-brightness)
                let snap=0.48*(info?.hats ?? 0.50)+0.52*brightness
                let strong=clamp(rms/0.09)*0.63+clamp(attack/0.11)*0.37
                let kick=strong*(0.20+body+(i%4==0 ? 0.20:0))
                let rim=strong*(0.20+snap+(i%4==2 ? 0.15:0))
                let pad=Pad(audio:clip.buffer,frame:a,step:clip.step,gain:clamp(0.127/rms,0.72,1.55))
                if kick>bestBass {bass=pad;bestBass=kick}
                if rim>bestSnare {snare=pad;bestSnare=rim}
            }
            guard let bass,let snare,max(bestBass,bestSnare)>0.23 else{return nil}
            low=bass;top=snare
        }
    }

    init?(_ e:Edit,landing:Int) {
        guard e.kind==5 || e.kind==27 else{return nil}
        func source(_ side:SongSide,_ start:Double,_ step:Double)->Source? {
            guard let map=side.bassMap,let clip=map.kit(side,origin:start,span:4*side.beat) else{return nil}
            return Source(buffer:clip.buffer,base:clip.base,origin:start,beat:side.beat,step:step,map:map)
        }
        self.init(kind:e.kind,landing:landing,width:e.unit*rate,
                  left:e.kind==27 ? source(e.a,e.start,e.a.speed/e.b.speed):nil,
                  right:source(e.b,e.hit,1))
    }

    init?(kind:Int,landing:Int,width:Double,left:Source?,right:Source?) {
        guard kind==5 || kind==27,width>0,width.isFinite else{return nil}
        let a=kind==27 ? left.flatMap(Bank.init):nil
        let b=right.flatMap(Bank.init)
        guard let old=a ?? b,let next=b ?? a else{return nil}
        // Pre-roll each pad by 3 ms, preserving its original leading edge.
        first=max(0,Int(width*3.4))
        let frames=landing-first
        guard frames>0,let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(frames)) else{return nil}
        clip.frameLength=clip.frameCapacity
        let p=clip.floatChannelData!
        for c in 0...1 {p[c].update(repeating:0,count:frames)}
        let base=first
        func hit(_ pad:Pad,_ beat:Double,_ length:Double,_ volume:Double,bright:Bool=false) {
            let start=Int((beat*width).rounded())-base
            let available=Int(Double(Int(pad.audio.frameLength)-pad.frame-1)/pad.step)
            let span=min(frames-start,available,Int(length*width))
            let head=min(128,start,Int(Double(pad.frame)/pad.step))
            guard start>=0,span>256,head>=0 else{return}
            let tail=Double(min(span/2,Int(0.085*rate)))
            let gain=pad.gain*volume
            for c in 0...1 {
                let x=pad.audio.floatChannelData![c]
                var low=0.0
                for j in -head..<span {
                    let position=Double(pad.frame)+Double(j)*pad.step
                    let index=Int(position)
                    let value=Double(x[index])+Double(x[index+1]-x[index])*(position-Double(index))
                    low+=0.041*(value-low)
                    let u=j<0 ? Double(j+head)/Double(head):min(1,Double(span-j)/tail)
                    let signal=bright ? value-0.94*low:value
                    p[c][start+j]+=Float(signal*gain*(u*u*(3-2*u)))
                }
            }
        }
        if kind==5 {
            // Preview B's snare as a reply to A's re-loop. No second kick
            // until the loop slows down, then leave room for B's real one.
            hit(next.top,3.5,0.46,0.34,bright:true)
            hit(next.top,4.5,0.43,0.43,bright:true)
            hit(next.top,5.5,0.42,0.48,bright:true)
            hit(next.top,6.5,0.36,0.55,bright:true)
            hit(next.low,7,0.78,0.72)
        }else{
            // Trade two pairs of eighths. Turn the next two quarter notes
            // into triplets, changing kit on the accents and last pickup.
            hit(old.low,4,0.58,1)
            hit(next.top,4.5,0.53,0.82)
            hit(old.top,5,0.57,0.94)
            hit(next.top,5.5,0.53,0.78)
            hit(next.low,6,0.43,0.98)
            hit(old.top,6+1.0/3,0.39,0.69)
            hit(next.top,6+2.0/3,0.39,0.85)
            hit(old.low,7,0.45,1.0)
            hit(next.top,7+1.0/3,0.38,0.78)
            hit(next.top,7+2.0/3,1.0/3,0.98)
        }
        pcm=clip
    }
}
