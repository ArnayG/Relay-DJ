import AVFoundation

/// Album masters only. A one-bar dembow answer, a one-beat intake of
/// breath, then the full two-bar vocal pickup at the original 120 BPM.
enum HoliBreak {
    static let record="vishaldadlani|balampichkari"
    static let style=25
    static func plan(_ a:Deck,_ b:Deck)->Edit? {
        AlbumRoute.holi.plan(a,b)
    }

    // Integrate a smooth tempo rise. The last nine beats of the pickup
    // run unpitched. The extra beat is exactly the difference in bar lengths.
    static func render(_ e:Edit)throws->AVAudioPCMBuffer {
        let a=e.a,b=e.b
        let tail=Int((4*b.beat*rate).rounded()),count=Int((e.duration*rate).rounded())
        let hit=e.resumeFrame-tail,landing=count-tail,base=Int((e.start*rate).rounded())
        let w=a.beat*rate,v=b.beat*rate,cut=Int((4*w).rounded())
        let ramp=2*(Double(landing-cut)-13*v)/(1-v/w)
        guard ramp>0,ramp<3*w,base>0,base+landing<Int(a.pcm.frameLength),
              hit>Int(14*v),e.resumeFrame<Int(b.pcm.frameLength),
              let left=a.bassMap?.kit(a,origin:e.start,span:4*a.beat),
              let right=b.bassMap?.kit(b,origin:e.hit,span:4*b.beat),
              let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)) else{
            throw BuildFailure("Prepare both drum kits for Holi Break")
        }
        let ia=base-left.base,ib=hit-right.base
        guard min(ia,ib)>400,ia+cut+4<Int(left.buffer.frameLength),
              ib+Int(4*v)+4<Int(right.buffer.frameLength) else{throw BuildFailure("Check drum kit alignment")}
        out.frameLength=out.frameCapacity
        @inline(__always) func ease(_ t:Double)->Double {let x=clamp(t);return x*x*(3-2*x)}
        @inline(__always) func read(_ p:UnsafePointer<Float>,_ s:Double)->Double {
            let i=Int(s),a=Double(p[i]);return a+(Double(p[i+1])-a)*(s-Double(i))
        }
        let hp=1-exp(-2*pi*178/rate)
        for c in 0...1 {
            let dry=a.pcm.floatChannelData![c],full=b.pcm.floatChannelData![c]
            let old=left.buffer.floatChannelData![c],dhol=right.buffer.floatChannelData![c]
            let dest=out.floatChannelData![c]
            var bass=0.0,body=0.0,low=0.0,replyBass=0.0
            let delay=Int(w*(c==0 ? 0.75:1.5))
            for n in 0..<landing {
                let dt=Double(n-cut),x=dt/w
                if x < -0.38 {dest[n]=dry[base+n];continue}
                let f=clamp(dt/ramp)
                let z=dt/w+(1/v-1/w)*(ramp*f*f*f*(1-0.5*f)+max(0,dt-ramp))
                // Close the loop with the actual pre-roll on the downbeat.
                let u=z<0 ? 4+x:z.truncatingRemainder(dividingBy:4)
                var drum=read(old,Double(ia)+w*u)
                let gap=(4-u)*w
                if gap<360 {drum+=(read(old,Double(ia)-gap)-drum)*ease(1-gap/360)}
                let next=read(dhol,Double(ib)+v*u)
                bass+=hp*(drum-bass);body+=hp*(next-body)
                let echo=Double(dry[base+n-delay])
                low+=hp*(echo-low)
                let throwGain=ease((x+0.3)/0.25)*(1-ease((dt-Double(delay)+w*0.21)/(0.2*w)))
                let answer=(next-body)*ease(z/1.75)*(1-ease((z-3.45)/0.52))
                let loop=(drum-bass*ease((z-1.5)/2.25))*(1-ease((z-2.75)/1.23))
                var mix=loop+0.92*answer+0.25*throwGain*(echo-low)
                // A reversed cymbal inhales into the title. Allow the first
                // syllable to stand alone, then answer with filtered dembow.
                if z>3.75 && z<5 {
                    let swell=read(dhol,Double(ib)+(5-z)*v)
                    mix+=0.58*swell*ease((z-3.75)/1.05)*(1-ease((z-4.94)/0.06))
                }
                if z>=4 {
                    let pos=hit+n-landing
                    let vocal=Double(full[pos])*ease((z-4)/0.65)
                    let reply=read(old,Double(ia)+w*clamp(z-5,0,3.999))
                    replyBass+=hp*(reply-replyBass)
                    let gate=ease((z-5.55)/0.45)*(1-ease((z-8.25)/0.7))
                    mix+=vocal+0.65*gate*(reply-0.78*replyBass)
                }
                let join=ease((x+0.38)/0.36)
                dest[n]=Float((1-join)*Double(dry[base+n])+join*mix)
            }
            dest.advanced(by:landing).update(from:full.advanced(by:hit),count:tail)
        }
        EnvelopeSafety.apply(out)
        return out
    }
}
