import AVFoundation
import Accelerate

/// A continuous change of metre for wide tempo changes. Integrate a smooth
/// velocity curve so both the pulse and the number of beats are controlled.
/// Timing is in outgoing beats. A completed arc ends on a beat of B.
struct TempoArc {
    static let bars=4
    static let pickup=4.0,span=12.0
    let ratio:Double,cycles:Double
    private let begin:Double,width:Double

    init?(_ ratio:Double){
        let travel=Self.span*(ratio-1)
        guard ratio.isFinite,(0.62...1.58).contains(ratio),abs(travel)>=1.25 else{return nil}
        self.ratio=ratio
        let turns=(travel/2).rounded()
        cycles=Self.span+turns
        // Moving the centre of the acceleration changes its integral while
        // keeping both endpoint BPMs exact and never reversing direction.
        let share=turns/travel
        begin=Self.span*max(0,1-2*share)
        width=Self.span*2*min(share,1-share)
    }
    @inline(__always) func phase(_ beat:Double)->Double {
        let t=beat-Self.pickup
        if t<=begin {return t}
        if t>=Self.span {return cycles+(t-Self.span)*ratio}
        let x=min(1,(t-begin)/width)
        return t+(ratio-1)*(width*x*x*x*(1-0.5*x)+max(0,t-begin-width))
    }
    func velocity(_ beat:Double)->Double {
        let x=clamp((beat-Self.pickup-begin)/width)
        return 1+(ratio-1)*x*x*(3-2*x)
    }
}

extension BassMap {
    // Read only the kit during off-thread clip preparation. The rest of the
    // four-stem rack can stay on disk; a set may contain dozens of clips.
    func kit(_ deck:SongSide,origin:Double,span:Double)->(buffer:AVAudioPCMBuffer,base:Int)? {
        guard stereoReady,let stem=deck.stem,stem.frames==frames,Int(deck.pcm.frameLength)==frames,
              origin >= -0.00001,span>0 else{return nil}
        let location=URL(fileURLWithPath:stem.path)
        let path=dataRoot.appendingPathComponent("bass-audio/"+location.lastPathComponent+".drums.wav")
        let first=max(0,Int(origin*rate)-640),last=min(frames,Int(ceil((origin+span)*rate))+640)
        guard last>first,let stream=try? AVAudioFile(forReading:path),stream.processingFormat==stereo,
              stream.length==frames,
              let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(last-first)) else{return nil}
        stream.framePosition=Int64(first)
        guard (try? stream.read(into:pcm,frameCount:pcm.frameCapacity)) != nil,pcm.frameLength==pcm.frameCapacity,
              let channels=pcm.floatChannelData else{return nil}
        var level=Float(pow(10,deck.pcm.trackGainDB/20))
        for c in 0...1 {
            vDSP_vsmul(channels[c],1,&level,channels[c],1,vDSP_Length(pcm.frameLength))
        }
        return (pcm,first)
    }

    /// Activity of isolated kicks and tops, requiring coverage over time.
    func kitPresence(_ at:Double,_ beat:Double,_ beats:Int)->Double {
        guard at >= -0.00001,at+Double(beats)*beat<=duration,beats>0 else{return 0}
        var hits=0.0,total=0.0
        for i in 0..<beats {
            var peak=0.0
            for j in 0..<12 {
                let info=sample(at+beat*(Double(i)+Double(j)/12))
                peak=max(peak,max(info.kick,0.80*info.hats))
            }
            if peak>0.37 {hits+=1}
            total+=peak
        }
        return (total*0.58+hits*0.42)/Double(beats)
    }
}

/// Route the displays from the material that was actually rendered. The
/// planning estimate cannot know which of the isolated fills is strong enough.
enum DrumSource:Int,Codable {
    case pickup = -1,chorus,second,third
    private static var key:UInt8=0
    func mark(_ clip:AVAudioPCMBuffer) {
        objc_setAssociatedObject(clip,&Self.key,NSNumber(value:rawValue),.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    static func read(_ clip:AVAudioPCMBuffer)->Self? {
        guard let n=objc_getAssociatedObject(clip,&Self.key) as? NSNumber else{return nil}
        return Self(rawValue:n.intValue)
    }
    func offset(remaining:Double)->Double {
        if self == .pickup {return -remaining}
        return Double(rawValue*4)+4*ceil(remaining/4)-remaining
    }
}

/// Let the outgoing singer finish, expose A's actual kit, then transfer to B's
/// rhythm as it reaches native tempo. No simultaneous vocal or bass lines.
/// The outer edit still owns the entry and the exact four-beat PCM handback.
struct DrumBridge {
    let arc:TempoArc
    let outgoing:AVAudioPCMBuffer,incoming:AVAudioPCMBuffer
    let aStart:Double,bStart:Double
    let source:DrumSource
    var continuous:Bool {source == .pickup}
    let gainA:Double,gainB:Double
    let pivot:MetricPivot?

    static func available(_ a:SongSide,_ b:SongSide)->Bool {
        a.known && b.known && a.bassMap?.stereoReady==true && b.bassMap?.stereoReady==true &&
        a.stem != nil && b.stem != nil && TempoArc(a.beat*b.speed/(b.beat*a.speed)) != nil
    }

    static func score(_ x:BassMap,_ y:BassMap,start:Double,hit:Double,a:Double,b:Double)->Double {
        let old=x.kitPresence(start+3*a,a,9)
        let landing=y.kitPresence(hit,b,4)
        let pickup=y.kitPresence(hit-12*b,b,12)
        guard old>0.43,landing>0.42 else{return 0}
        return 0.48*old+0.34*landing+0.18*max(pickup,landing*0.8)
    }

    init?(_ edit:Edit){
        let a=edit.a,b=edit.b
        let metric=edit.kind==19 ? MetricPivot(b.beat/edit.unit):nil
        guard edit.kind==25 || metric != nil,edit.bars==TempoArc.bars,
              let curve=TempoArc(edit.unit/b.beat),let x=a.bassMap,let y=b.bassMap,
              Self.score(x,y,start:edit.start,hit:edit.hit,a:a.beat,b:b.beat)>0.45,
              let first=x.kit(a,origin:edit.start,span:edit.beats*a.beat) else{return nil}
        // Prefer a unique fill over repeated drums. A breakdown can be
        // empty immediately before the drop. In that case borrow the kit
        // (never the lead) from the first bar of the chorus.
        let cycles=metric.map{Double($0.incoming)} ?? curve.cycles
        let before=edit.hit-cycles*b.beat
        let usePickup=before>=0 && y.kitPresence(before,b.beat,Int(cycles))>0.53 &&
            y.kitPresence(edit.hit-4*b.beat,b.beat,4)>0.48
        func level(_ buffer:AVAudioPCMBuffer,_ start:Int=0,_ size:Int?=nil)->Double {
            let p=buffer.floatChannelData!
            let count=min(Int(buffer.frameLength)-start,size ?? Int(buffer.frameLength))
            guard start>=0,count>0 else{return 0}
            var l:Float=0,r:Float=0
            vDSP_rmsqv(p[0]+start,1,&l,vDSP_Length(count))
            vDSP_rmsqv(p[1]+start,1,&r,vDSP_Length(count))
            return Double(max(l,r))
        }
        // A build can contain a whole bar of silence before the hit. Measure
        // the actual audio where B plays alone. Prefer an uninterrupted fill,
        // but borrow a stronger four-beat pattern if that bar would vanish.
        let fromA=metric?.start ?? 2,spanA=Double(metric?.old ?? 8)
        let aOffset=edit.start*rate-Double(first.base)
        let l=level(first.buffer,Int(aOffset+fromA*a.beat*rate),Int(spanA*a.beat*rate))
        guard l>0.007,l<0.46 else{return nil}
        let beat=b.beat*rate
        var best:(source:DrumSource,pcm:AVAudioPCMBuffer,base:Double,rms:Double,score:Double)?
        for section in [DrumSource.pickup,.chorus,.second,.third] {
            if section == .pickup && !usePickup {continue}
            let startBeat=section == .pickup ? -cycles:Double(section.rawValue*4)
            let count=section == .pickup ? Int(cycles):4
            let origin=edit.hit+startBeat*b.beat
            guard origin+Double(count)*b.beat<=b.length,
                  let kit=y.kit(b,origin:origin,span:Double(count)*b.beat) else{continue}
            let base=origin*rate-Double(kit.base)
            let from=section == .pickup ? Int(0.43*cycles):0
            let rms=level(kit.buffer,Int(base+Double(from)*beat),Int(Double(count-from)*beat))
            guard rms>0.007,rms<0.46 else{continue}
            // A hot snare on either side can hide a missing beat in a
            // two-beat RMS. When we loop that bar the silence repeats.
            // Score overlapping 5/8-beat windows as well. Look at the
            // isolated kit we actually play, leaving the full mix untouched.
            let span=(count-from)*8
            var levels=[0.0]
            levels.reserveCapacity(span+1)
            for i in 0..<span {
                let at=Int(base+(Double(from)+Double(i)/8)*beat)
                let end=Int(base+(Double(from)+Double(i+1)/8)*beat)
                let value=level(kit.buffer,at,end-at)
                levels.append(levels[i]+value*value)
            }
            var floorLevel=rms,minimum=rms
            for end in 5...span {
                minimum=min(minimum,sqrt(max(0,(levels[end]-levels[end-5])/5)))
                if end>=16 {
                    floorLevel=min(floorLevel,sqrt(max(0,(levels[end]-levels[end-16])/16)))
                }
            }
            // Only penalise a sustained fall to near silence. Offbeats,
            // ghost notes and intentional dynamic changes still qualify.
            let hole=1-clamp(minimum/min(0.004,rms*0.045))
            let energy=clamp(rms/0.059),support=clamp(floorLevel/0.039)
            let preference=section == .pickup ? 0.12:0.04-0.02*Double(section.rawValue)
            let score=energy*0.35+support*0.65+preference-hole*0.45
            if best == nil || score>best!.score {best=(section,kit.buffer,base,rms,score)}
            if score>=1 {break}
        }
        guard let best,best.score>0.34 else{return nil}
        let r=best.rms
        arc=curve;source=best.source;pivot=metric
        outgoing=first.buffer;incoming=best.pcm
        aStart=aOffset
        bStart=best.base
        // One modest static level per kit. Do not ride the gain between hits.
        let norm=clamp(sqrt(l*r)*1.23,0.065,0.139)
        gainA=clamp(norm/l,0.80,1.55);gainB=clamp(norm/r,0.80,1.76)
    }

    func print(into clip:AVAudioPCMBuffer,edit:Edit,landing:Int) {
        source.mark(clip)
        defer {support(clip,edit:edit,landing:landing)}
        if let pivot {printPivot(pivot,into:clip,edit:edit,landing:landing);return}
        let width=edit.unit*rate,ax=edit.a.beat*rate,bx=edit.b.beat*rate
        let a=outgoing.floatChannelData!,b=incoming.floatChannelData!
        let na=Int(outgoing.frameLength)-1,nb=Int(incoming.frameLength)-1
        let dest=clip.floatChannelData!,full=edit.b.pcm.floatChannelData!
        let hit=edit.resumeFrame-(Int(clip.frameLength)-landing)
        @inline(__always) func smooth(_ t:Double)->Double {
            let x=clamp(t);return x*x*(3-2*x)
        }
        @inline(__always) func read(_ p:UnsafeMutablePointer<Float>,_ t:Double,_ size:Int)->Double {
            if t<0 || t>=Double(size) {return 0}
            let k=Int(t),l=Double(p[k])
            return l+(Double(p[k+1])-l)*(t-Double(k))
        }
        for n in Int(width*2)..<landing {
            let z=Double(n)/width
            let phase=arc.phase(z)
            let fraction=clamp(phase/arc.cycles)
            let step=phase-floor(phase)
            // One deck at a time owns the downbeat. Let the other kit answer
            // on the offbeat. Finish well before the incoming downbeat.
            let offbeat=smooth((step-0.19)/0.23)*(1-smooth((step-0.63)/0.29))
            let fill=smooth((fraction-0.07)/0.18)*(1-smooth((fraction-0.46)/0.22))
            let trade=smooth((fraction-0.32)/0.31)
            let take=clamp(trade+offbeat*fill*0.59*(1-trade))
            let opening=smooth((z-2)/1.97)
            let under=opening*sqrt(1-take)*gainA,over=opening*sqrt(take)*gainB
            let posA=aStart+(TempoArc.pickup+phase)*ax
            let distance=arc.cycles-phase
            let part=distance-4*floor(distance/4)
            let posB=bStart+(continuous ? phase:4-part)*bx
            // Overlap with the pre-roll before each repeated loop boundary
            // so the attack of the new beat stays on the grid.
            let join=continuous ? 0:smooth(1-part*bx/320)
            let release=smooth(1-Double(landing-n)/400)
            for c in 0...1 {
                let old=under==0 ? 0:read(a[c],posA,na)
                var next=over==0 ? 0:read(b[c],posB,nb)
                if join>0 {next+=(read(b[c],posB-4*bx,nb)-next)*join}
                let dry=Double(dest[c][n])
                var value=dry*(1-opening)+old*under+next*over
                if release>0 {
                    let k=hit+n-landing
                    value+=((k>=0 ? Double(full[c][k]):0)-value)*release
                }
                if abs(value)>0.88 {
                    value=(value<0 ? -1:1)*(0.88+0.11*tanh((abs(value)-0.88)/0.11))
                }
                dest[c][n]=Float(value)
            }
        }
    }
}

extension DrumBridge {
    // The isolated kit can have a hole even when the full song sounded
    // loud here, e.g. two beats sung a cappella. Work on the actual stereo
    // render so the dry intro, filter and both kits count toward the test.
    // All analysis and sample extraction happen on the edit worker.
    func support(_ clip:AVAudioPCMBuffer,edit:Edit,landing:Int) {
        Self.support(clip,edit:edit,landing:landing,
            starts:{beatFrames(width:edit.unit*rate,landing:landing)},
            kits:{[(outgoing,aStart,edit.a.beat*rate,Int(edit.beats)),
                   (incoming,bStart,edit.b.beat*rate,continuous ? (pivot?.incoming ?? Int(arc.cycles)):4)]})
    }

    // A pitch-play response can uncover a thin backing when the singer is
    // lifted. Borrow a kick only if an actual two-beat hole was measured.
    // Check B's real drop and A's original opening bar, in that order.
    static func supportPads(_ clip:AVAudioPCMBuffer,edit:Edit,landing:Int) {
        guard edit.a.bassMap?.stereoReady==true || edit.b.bassMap?.stereoReady==true else{return}
        support(clip,edit:edit,landing:landing,starts:{
            (4...Int(edit.beats)).map{Int((Double($0)*edit.unit*rate).rounded())}
        },kits:{
            [(edit.b,edit.hit),(edit.a,edit.start)].compactMap {side,at in
                guard let k=side.bassMap?.kit(side,origin:at,span:4*side.beat) else{return nil}
                return (k.buffer,at*rate-Double(k.base),side.beat*rate,4)
            }
        })
    }

    private static func support(_ clip:AVAudioPCMBuffer,edit:Edit,landing:Int,
                                starts:()->[Int],kits:()->[(AVAudioPCMBuffer,Double,Double,Int)]) {
        let dst=clip.floatChannelData!,width=edit.unit*rate
        func energy(_ start:Int,_ end:Int)->Double {
            let count=vDSP_Length(end-start)
            var l:Float=0,r:Float=0
            vDSP_svesq(dst[0]+start,1,&l,count)
            vDSP_svesq(dst[1]+start,1,&r,count)
            return Double(l+r)*0.5
        }
        let first=Int(2*width),tail=Int(clip.frameLength)-landing
        let opening=energy(0,first)/Double(first)
        let arrival=energy(landing,landing+tail)/Double(tail)
        let reference=min(0.020,opening,arrival)
        guard reference>0.002 else{return}
        // A musical reduction is expected. Leave sparse individual beats
        // alone unless the surrounding two beats fall by over four dB.
        let threshold=reference*0.40,target=reference*0.52
        // Look at all two-beat windows on the same quarter-beat lattice
        // as MixInspection. A break can begin off the beat or straddle a
        // tempo change. Trigger only inside that break, on the real pulse.
        let cells=Int(edit.beats)*4
        let frames=(0...cells).map{Int((Double(landing*$0)/Double(cells)).rounded())}
        var sums=[0.0]
        for i in 0..<cells {sums.append(sums[i]+energy(frames[i],frames[i+1]))}
        var holes=[Int]()
        for i in 0...(cells-8) {
            let power=sums[i+8]-sums[i]
            let limit=threshold*Double(frames[i+8]-frames[i])
            if power<limit {holes.append(i)}
        }
        guard !holes.isEmpty else{return}
        let pre=Int(0.024*rate)
        let length=pre+Int(0.205*rate),edge=Int(0.047*rate)
        let spans=starts().map{$0-pre}
        var gaps=[(at:Int,amount:Double)]()
        for (start,end) in zip(spans,spans.dropFirst()) {
            guard holes.contains(where:{frames[$0]<=start+pre && frames[$0+8]>=start+length-edge}) else{continue}
            let need=target*Double(end-start)-energy(start,end)
            if need>0 {gaps.append((start,need))}
        }
        guard !gaps.isEmpty else{return}

        // Find a real, short kick from these kits. An isolated snare, a
        // sustained bass note or an empty file must not become a pulse.
        let pole=1-exp(-2*pi*190/rate)
        var best=0.0,accent=[Float](repeating:0,count:length)
        var work=accent
        func scan(_ pcm:AVAudioPCMBuffer,_ start:Double,_ step:Double,_ beats:Int) {
            let p=pcm.floatChannelData!
            for beat in 0..<beats {
                let base=Int((start+Double(beat)*step).rounded())-pre
                guard base+length<Int(pcm.frameLength) else{continue}
                var body=0.0,hit=0.0,tail=0.0,total=0.0
                for k in 0..<length {
                    let j=base+k
                    let v=j<0 ? 0:Double(p[0][j]+p[1][j])*0.5
                    body+=(v-body)*pole
                    total+=v*v
                    if k<pre+Int(0.097*rate) {hit+=body*body}
                    else {tail+=body*body}
                    work[k]=Float(body)
                }
                let score=hit-0.5*tail
                let held=edit.kind==PitchArrange.style && hit>35 && hit>tail*0.99 && hit>total*0.36
                guard hit>6,hit>tail*1.24 || held,hit>total*0.25,score>best else{continue}
                best=score
                swap(&accent,&work)
            }
        }
        for (pcm,start,step,n) in kits() {scan(pcm,start,step,n)}
        guard best>0 else{return}
        var power=0.0,peak=0.0
        for j in 0..<length {
            let f=min(1,Double(j)/256,Double(length-j-1)/Double(edge))
            accent[j]*=Float(f*f*(3-2*f))
            let v=Double(accent[j])
            power+=v*v;peak=max(peak,abs(v))
        }
        guard power>1,peak>0 else{return}
        // Do not increase the level of the whole phrase or dry vocal.
        let cap=min(1.18,0.37/peak)
        for gap in gaps where gap.at>=0 && gap.at+length<=landing {
            // Include the cross term with the existing stereo signal.
            // Never cancel an existing kick or double its amplitude.
            var l:Float=0,r:Float=0
            vDSP_dotpr(accent,1,dst[0]+gap.at,1,&l,vDSP_Length(length))
            vDSP_dotpr(accent,1,dst[1]+gap.at,1,&r,vDSP_Length(length))
            let overlap=Double(l+r)*0.5
            let amount=(sqrt(overlap*overlap+gap.amount*power)-abs(overlap))/power
            var gain=Float(min(cap,amount)*(overlap<0 ? -1:1))
            for c in 0...1 {
                let p=dst[c]+gap.at
                vDSP_vsma(accent,1,&gain,p,1,p,1,vDSP_Length(length))
            }
        }
    }

    // Invert the actual phase curves, including the pivot's final cubic.
    // Rounding once at each absolute position avoids drift through a ramp.
    private func beatFrames(width:Double,landing:Int)->[Int] {
        func solve(_ target:Int,_ phase:(Double)->Double)->Double {
            var a=0.0,b=16.0
            for _ in 0..<24 {
                let m=(a+b)*0.5
                if phase(m)<Double(target) {a=m}else{b=m}
            }
            return (a+b)*0.5
        }
        var result=[Int]()
        if let pivot {
            for i in 2..<Int(pivot.swap) {result.append(Int((Double(i)*width).rounded()))}
            let remaining=pivot.new*(pivot.groupsToPlay-pivot.groupsToPlay/2)
            for i in stride(from:remaining,through:1,by:-1) {
                result.append(landing-Int((solve(i,pivot.distance)*width).rounded()))
            }
        } else {
            for i in 2...4 {result.append(Int((Double(i)*width).rounded()))}
            for i in 1..<Int(arc.cycles) {result.append(Int((solve(i,arc.phase)*width).rounded()))}
        }
        result.append(landing)
        return result
    }
}
