import AVFoundation

/// A pivot modulation keeps the old pulse in one drum line and makes
/// another subdivision the new quarter note. One complete group of A must
/// last exactly as long as one group of B, e.g. 3 beats at 96 BPM and 4 at
/// 128 BPM each take 1.875 s. All arguments refer to the two audible tempi.
struct MetricPivot {
    static let groups=[(3,4),(4,3),(2,3),(3,2),(4,5),(5,4),(5,6),(6,5)]
    let old:Int,new:Int,ratio:Double
    var name:String {"\(old):\(new)"}
    var pulses:Double {Double(new)/Double(old)}
    var groupsToPlay:Int {12/old}
    var start:Double {16-Double(old*groupsToPlay)}
    var swap:Double {start+Double(old*(groupsToPlay/2))}
    var incoming:Int {new*groupsToPlay}
    var departure:Double {abs(1/ratio/pulses-1)}

    /// A/B is the ratio of the audible BPM numbers, not of seconds per beat.
    init?(_ ratio:Double){
        guard ratio.isFinite,(0.64...1.54).contains(ratio) else{return nil}
        var winner:(Int,Int)?,best=Double.infinity
        for value in Self.groups {
            let ideal=Double(value.0)/Double(value.1)
            let error=abs(ratio/ideal-1)
            let tolerance=value.0==3 && value.1==4 ? 0.034:0.020
            if error<=tolerance && error<best {best=error;winner=value}
        }
        guard let choice=winner else{return nil}
        old=choice.0;new=choice.1;self.ratio=ratio
    }

    /// Count B beats backwards from its release. A cubic corrects only the
    /// final group. It has native B velocity at release, exact integers at
    /// every shared accent and the ideal subdivision everywhere else.
    @inline(__always) func distance(_ remaining:Double)->Double {
        let d=max(0,remaining)
        let k=max(0,1-d/Double(old))
        return d*(pulses+(1/ratio-pulses)*k*k)
    }
    func oldPosition(_ z:Double)->Double {
        if z<start {return z}
        let d=z-start
        return start+d-Double(old)*floor(d/Double(old))
    }
}

extension DrumBridge {
    /// Loop A at its native rate. Introduce B's upper percussion early,
    /// then transfer the kick at a shared group boundary, leaving B alone
    /// before the landing. No dry vocal from B leaks ahead of the cue.
    func printPivot(_ pivot:MetricPivot,into clip:AVAudioPCMBuffer,edit:Edit,landing:Int) {
        let width=edit.unit*rate,ax=edit.a.beat*rate,bx=edit.b.beat*rate
        let a=outgoing.floatChannelData!,b=incoming.floatChannelData!
        let na=Int(outgoing.frameLength)-1,nb=Int(incoming.frameLength)-1
        let dest=clip.floatChannelData!,full=edit.b.pcm.floatChannelData!
        let hit=edit.resumeFrame-(Int(clip.frameLength)-landing)
        let start=pivot.start,swap=pivot.swap,group=Double(pivot.old)
        let leading=Int(max(0,start-2)*width)
        let count=Double(pivot.incoming)
        let pole=1-exp(-2*pi*192/rate)
        var loA=SIMD2<Double>.zero,loB=SIMD2<Double>.zero
        @inline(__always) func ease(_ t:Double)->Double {
            let x=clamp(t);return x*x*(3-2*x)
        }
        @inline(__always) func read(_ p:UnsafeMutablePointer<Float>,_ t:Double,_ size:Int)->Double {
            guard t>=0,t<Double(size) else{return 0}
            let k=Int(t),l=Double(p[k])
            return l+(Double(p[k+1])-l)*(t-Double(k))
        }
        for n in leading..<landing {
            let z=Double(n)/width
            let intro=ease((z-start+2)/2)
            let hats=ease((z-start)/max(0.35,0.45*group))
            // Crossover starts ahead of the kick rather than ducking its attack.
            let kick=ease((z-swap+0.18)/0.165)
            let tail=ease((z-swap)/(0.94*group))
            let gainOld=(1-0.12*hats)*(1-tail)*gainA
            let gainNew=(0.73+0.27*kick)*hats*gainB
            let pa=pivot.oldPosition(z)
            let posA=aStart+pa*ax
            let aJoin=z<start ? 0:ease(1-(start+group-pa)*ax/360)
            let distance=pivot.distance(max(0,Double(landing-n)/width))
            let part=distance-4*floor(distance/4)
            let posB=bStart+(continuous ? count-distance:4-part)*bx
            let bJoin=continuous ? 0:ease(1-part*bx/360)
            let release=ease(1-Double(landing-n)/420)
            for side in 0...1 {
                var u=read(a[side],posA,na)
                if aJoin>0 {u+=(read(a[side],posA-group*ax,na)-u)*aJoin}
                var v=read(b[side],posB,nb)
                if bJoin>0 {v+=(read(b[side],posB-4*bx,nb)-v)*bJoin}
                loA[side]+=pole*(u-loA[side]);loB[side]+=pole*(v-loB[side])
                let old=(u-kick*loA[side])*gainOld
                let next=(v-(1-kick)*loB[side])*gainNew
                var value=(1-intro)*Double(dest[side][n])+intro*(old+next)
                if release>0 {
                    let k=hit+n-landing
                    value+=((k>=0 ? Double(full[side][k]):0)-value)*release
                }
                if abs(value)>0.88 {
                    value=(value<0 ? -1:1)*(0.88+0.11*tanh((abs(value)-0.88)/0.11))
                }
                dest[side][n]=Float(value)
            }
        }
    }
}
