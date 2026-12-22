import AVFoundation

func splitMove(_ kind:Int)->Bool {(32...35).contains(kind)}

// Each lane is a pair of gain curves. Resolve turn positions once per pair,
// before arming the timer. All positions are in beats relative to the pivot.
struct StemPhrasing {
    var voiceTurn:Double
    var answer=2.0
    var lateFill=false
    private var drumOwnership=[Double]()
    var routine:PairRoutine?
    init(_ kind:Int){
        voiceTurn=kind==33 ? -4:kind==32 ? 4:0
    }
    static func singer(_ a:ScoredSide,_ b:ScoredSide,left:Double,right:Double,
                       preferred:Double,fixed:Bool=false,lyrics:(VocalPhrases,VocalPhrases)?)->Double {
        guard let va=a.stem,let vb=b.stem else{return preferred}
        var turn=preferred
        var best=Double.infinity
        // Allow a singer to finish the final syllable or come in on a pickup.
        // Prefer an empty seam on both isolated voices to a precise but
        // destructive switch on a word. Do not cut into the next phrase.
        let guardSteps=fixed ? 4:16
        for step in -guardSteps...guardSteps {
            let at=preferred+Double(step)/8
            let x=left+at*a.beat,y=right+at*b.beat
            // Weight the lost half of each syllable separately. A singer
            // sustaining after the cut and B starting before it are costly.
            // A consonant immediately after the downbeat is welcome.
            let drop=va.voiced(x-0.11*a.beat,x+0.08)
            let miss=vb.voiced(y-0.09,y+0.05*b.beat)
            let held=va.voiced(x-0.19,x)*va.voiced(x,x+0.19)
            let clipped=vb.voiced(y-0.19,y)*vb.voiced(y,y+0.19)
            let grid=step%8==0 ? 0.0:step%4==0 ? 0.035:0.08
            var cost=drop+miss+0.4*(held+clipped)+abs(at-preferred)*0.24+grid
            if let (out,into)=lyrics {
                let old=out.lyricEdge(x-0.065*a.beat),new=into.lyricEdge(y+0.015*b.beat)
                if old.breaksLine {cost+=old.cut ? 6:3.5}
                if new.breaksLine {cost+=new.cut ? 6:3.5}
            }
            if cost<best {turn=at;best=cost}
        }
        return turn
    }
    init(_ edit:Edit,lyrics:(VocalPhrases,VocalPhrases)?=nil){
        self.init(edit.kind)
        routine=edit.routine
        if let routine {voiceTurn=routine.voice}
        let a=edit.a,b=edit.b
        let left=edit.start+edit.beats/2*a.beat,right=edit.hit-edit.beats/2*b.beat
        guard a.stem != nil,b.stem != nil else{return}
        voiceTurn=edit.singerTurn ?? Self.singer(a,b,left:left,right:right,preferred:voiceTurn,
            fixed:routine != nil,lyrics:lyrics)
        guard let graph=b.bassMap else{return}
        var early=0.0,late=0.0
        for j in 0..<8 {
            let beat=Double(j)/8
            early+=graph.sample(right+(beat-4)*b.beat).bass
            late+=graph.sample(right+(beat-2)*b.beat).bass
        }
        answer=early>late*1.15 ? 4:2
        lateFill=graph.sample(right-0.45*b.beat).hats>graph.sample(right-1.45*b.beat).hats
        guard edit.kind==32,routine==nil,let previous=a.bassMap else{return}
        // Decide who can supply the next kick before handing that lane to
        // the new record. The handoff can move on either side of the pivot
        // without moving a single vocal, snare fill or bass cue on the grid.
        func drums(_ map:BassMap,_ t:Double,_ beat:Double)->Double {
            var peak=0.0,air=0.0
            for i in 0..<8 {
                let p=map.sample(t+Double(i)*beat/8)
                peak=max(peak,p.kick)
                air=max(air,p.hats)
            }
            return min(1,0.80*peak+0.25*air)
        }
        let half=Int(edit.beats/2)
        var prior=[Double](),next=[Double]()
        for i in -half..<half {
            prior.append(drums(previous,left+Double(i)*a.beat,a.beat))
            next.append(drums(graph,right+Double(i)*b.beat,b.beat))
        }
        for i in 0..<(2*half) {
            let j=min(i+1,2*half-1)
            let old=0.68*prior[i]+0.32*prior[j],new=0.68*next[i]+0.32*next[j]
            // Ignore ornamental ghost notes. A definite rest next to a
            // playing kit needs support. Avoid switching on equal evidence.
            let contrast=clamp((abs(old-new)-0.21)/0.38)
            let reserve=clamp((0.59-min(old,new))/0.39)
            let weight=contrast*reserve
            drumOwnership.append(old>new ? -weight:weight)
        }
    }

    func relay(_ proposed:Double,_ z:Double)->Double {
        guard !drumOwnership.isEmpty else{return proposed}
        let count=Double(drumOwnership.count)
        let x=clamp(z+0.94,0,count-1),i=Int(x)
        let u=clamp((x-Double(i)-0.46)/0.54)
        let a=drumOwnership[i],b=drumOwnership[min(i+1,drumOwnership.count-1)]
        let mix=(a+(b-a)*u*u*(3-2*u))*clamp((z-1)/1.5)*clamp((count-z-2.5)/2.5)
        return proposed+(mix>0 ? 1-proposed:proposed)*mix
    }
}

struct StemBlend {
    typealias Lanes=SIMD4<Double>
    let out:Lanes,into:Lanes
    // Equal-power deck faders would attenuate the only audible drum or
    // vocal twice. The shared gain compensates exactly before deck trims.
    let gain:Double,x:Double
    init(_ kind:Int,_ beats:Double,_ fraction:Double,_ phrasing:StemPhrasing,from:Double=0){
        let z=clamp(fraction)*beats,half=beats/2,t=z-half
        @inline(__always) func ramp(_ l:Double,_ r:Double)->Double {
            let f=clamp((t-l)/(r-l));return f*f*(3-2*f)
        }
        let turn=clamp(phrasing.voiceTurn,-half+1,half*0.63)
        var kit:Double,sub:Double,music:Double
        switch kind {
        case 32: // Bring in B's kit under A, then bass, harmony and singer.
            kit=phrasing.relay(ramp(-half,-min(3,half*0.25)),z)
            sub=ramp(-1.05,0.18)
            music=ramp(-1,half*0.58)
        case 33: // A cappella pickup over the old chord bed.
            music=ramp(-1.6,2.35)
            kit=ramp(-0.8,half*0.64)
            sub=ramp(-0.65,0.22)
        case 34: // One low-end reply, back to A, then a sustained answer.
            let reply=phrasing.answer
            let width=reply==4 ? 2.0:1.0
            let accent=ramp(-reply-0.21,-reply+0.06)*(1-ramp(-reply+width-0.19,-reply+width+0.04))
            sub=accent+ramp(-0.24,0.08)
            kit=ramp(-half,0.35)
            music=ramp(-0.25*half,half*0.64)
        default: // Answer only with drums. Quarter notes tighten to eighths.
            let step=t < -2 ? 1.0:0.5
            let p=(z/step).truncatingRemainder(dividingBy:1)
            let onset=phrasing.lateFill ? 0.47:0.35
            let hit=clamp(min((p-onset)/0.17,(0.99-p)/0.19))
            let fill=hit*hit*(3-2*hit)*ramp(-half,-half+2)*(1-ramp(-0.6,-0.3))
            kit=0.92*fill+ramp(-0.25,-0.015)
            sub=ramp(-1.2,0.4)
            music=ramp(-0.43*half,half*0.64)
        }
        var opening=1.0
        var reply=0.0
        if let cue=phrasing.routine {
            let k=cue.kit,c=cue.music
            kit=ramp(k-2.0,k+1)
            sub=ramp(-0.82,0.12)
            music=ramp(c-2.15,c+2.55)
            switch cue.pattern {
            case .rebuild:
                // The early bed switches over in two stages. Hold back
                // the final third of the harmony for the arrival.
                music=0.68*ramp(c-2.2,c+1.9)+0.32*ramp(0,5.8)
                kit=0.35*ramp(-15,-6)+0.65*ramp(k-1.5,k+1.25)
            case .pickup:
                // The new singer is audible several bars before the backing.
                // Tease the hats on the fourth beat of the last two bars.
                let tag=ramp(-5.2,-5)*(1-ramp(-4.3,-4))
                kit=max(kit,0.36*tag)
                sub=ramp(-0.65,0.30)
            case .answer:
                // One lead at a time. Return the outgoing singer for the
                // chosen answer, then block that voice for the duration.
                if cue.voice<0 {
                    let start=turn+cue.bounce
                    reply=ramp(start-0.13,start+0.05)*(1-ramp(start+cue.bounce-0.13,start+cue.bounce+0.05))
                    kit=max(kit,0.47*reply)
                }
                let accent=cue.bounce
                let grab=ramp(-accent-0.20,-accent+0.05)*(1-ramp(-accent*0.5-0.2,-accent*0.5+0.05))
                sub=0.78*grab+ramp(-0.47,0.12)
            case .breaks:
                // Trade the kit in units of a whole beat, then an eighth.
                // Take only the rhythm out of the last beat. Hold the
                // chord/voice, never mute the master for the pickup.
                let n=t < -4 ? 1.0:0.5
                let phase=(z/n).truncatingRemainder(dividingBy:1)
                let hit=clamp(min((phase-0.30)/0.15,(0.99-phase)/0.16))
                let fill=ramp(-8-cue.bounce,-6)*(1-ramp(-1.7,-1.1))
                kit=0.94*hit*hit*(3-2*hit)*fill+ramp(-0.33,-0.025)
                opening=1-0.81*ramp(-1.25,-0.88)*(1-ramp(-0.23,-0.015))
                sub=ramp(-0.23,0)
                music=ramp(c-0.78,c+1.3)
            }
        }
        let angles=Lanes(0,kit,sub,music)*(Double.pi/2)
        // No two lead vocals. Finish the old singer before opening the new.
        var a=Lanes(1-ramp(turn-0.11,turn-0.02),cos(angles.y),cos(angles.z),cos(angles.w))
        var b=Lanes(ramp(turn-0.02,turn+0.05),sin(angles.y),sin(angles.z),sin(angles.w))
        if reply>0 {
            a.x=max(a.x,clamp((reply-0.5)*2));b.x*=clamp(1-2*reply)
        }
        if opening<1 {a.y*=opening;b.y*=opening;a.z*=opening;b.z*=opening}
        let ma=max(0,a.max()),mb=max(0,b.max())
        let norm=max(1e-8,hypot(ma,mb))
        let initial=from*(1-ramp(-half,-half*0.35))
        let natural=ma<1e-6 ? 1:mb<1e-6 ? 0:atan2(mb,ma)*2/Double.pi
        x=natural+(1-natural)*initial
        gain=norm
        if ma>1e-6 {a/=ma} else {a = .zero}
        if mb>1e-6 {b/=max(mb,norm*sin(x*Double.pi/2))} else {b = .zero}
        // Re-arm A only behind a fully closed crossfader. Keep an exact
        // unity mask at rest so a later load/takeover is transparent.
        let restore=ramp(half*0.72,half)
        let one=Lanes(repeating:1)
        out=z>=beats ? one:a+(one-a)*restore
        into=z>=beats ? one:b
    }
}

extension Edit {
    // Prepare just the requested excerpt for the offline audition and
    // saved-set render. Live mixing reads the already decoded deck sources.
    func printParts(_ buffer:AVAudioPCMBuffer,side:Int,first:Int,head:Int,count:Int,startAt:Double,curve:ExchangeCurve)throws {
        let source=side==0 ? a:b
        guard let stem=source.stem,source.bassMap?.frames==source.frames,
              let parts=SongParts.read(original:URL(fileURLWithPath:stem.path),pcm:source.pcm,first:first,count:count) else{
            throw BuildFailure("Prepare stereo stems for both tracks before "+label)
        }
        let origin=Double(first)-startAt*rate
        let total=beats*source.beat*rate
        func lanes(_ j:Int)->SIMD4<Float> {
            let frame=StemBlend(kind,beats,(origin+Double(j))/total,curve.phrasing)
            let v=side==0 ? frame.out:frame.into
            return SIMD4<Float>(Float(v.x),Float(v.y),Float(v.z),Float(v.w))
        }
        let dry=buffer.floatChannelData!,v=parts.vocals.floatChannelData!
        let d=parts.drums.floatChannelData!,s=parts.bass.floatChannelData!
        var cur=lanes(0)
        for j in stride(from:0,to:count,by:96) {
            let end=min(count,j+96),next=lanes(end)
            let delta=(next-cur)/Float(end-j)
            if cur != SIMD4<Float>(repeating:1) || cur != next {
                for c in 0...1 {
                    let y=dry[c]+head
                    var m=cur
                    for k in j..<end {
                        y[k]=y[k]*m.w+v[c][k]*(m.x-m.w)+d[c][k]*(m.y-m.w)+s[c][k]*(m.z-m.w)
                        m+=delta
                    }
                }
            }
            cur=next
        }
        withExtendedLifetime(parts){}
    }
}
