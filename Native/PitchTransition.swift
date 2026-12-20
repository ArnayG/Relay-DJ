import AVFoundation
import Accelerate

/// A performance is attached to the exact printed PCM, like DrumSource.
/// The display follows the incoming deck's sample clock, not an AppKit timer.
/// There is no second sampler triggering on top of the mix.
struct PitchPerformance:Codable,Equatable {
    struct Tap:Codable,Equatable {
        let at:Double,pad:Int,gate:Double,velocity:Double
    }
    let labels:[String],taps:[Tap],sample:String,measured:Bool
    var valid:Bool {
        labels.count==8 && labels.allSatisfy{!$0.isEmpty && $0.count<=6} &&
        (3...24).contains(taps.count) && sample.count<=12 &&
        taps.allSatisfy{(0..<8).contains($0.pad) && (0..<16).contains($0.at)
            && (0.05...1).contains($0.gate) && (0...1).contains($0.velocity)}
    }
    private static var key:UInt8=0
    func mark(_ clip:AVAudioPCMBuffer) {
        guard valid else{return}
        objc_setAssociatedObject(clip,&Self.key,self,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    static func read(_ clip:AVAudioPCMBuffer)->Self? {
        objc_getAssociatedObject(clip,&Self.key) as? Self
    }
    func active(_ beat:Double)->Int? {
        taps.last{$0.at<=beat && beat<$0.at+$0.gate}?.pad
    }
    func next(_ beat:Double)->Int? {
        taps.first{$0.at>beat && $0.at<=beat+0.95}?.pad
    }

    /// Preserve B's actual interval direction and rests. Four bars give
    /// the audience a catch, a call, a syncopated reply, then B's melody.
    /// The short form has only the catch and the measured answer.
    static func events(_ melody:PitchBar,pads:[Int:Int],beats:Double,edit:Edit?=nil)->[Tap] {
        typealias Strike=(at:Double,note:Int,velocity:Double)
        var strikes=[Strike]()
        let notes=melody.notes
        guard let first=notes.first,let other=notes.first(where:{$0 != first}) else{return []}
        let last=notes.last ?? first
        if beats>=16 {
            let origin=beats-12
            let middle=notes[notes.count/2]
            if let e=edit,let a=e.a.bassMap,let b=e.b.bassMap {
                // Listen for accents in B's first bar, and play into the
                // spaces left by A's kick and snare. Repeatable on preview
                // and live, even where the two drum patterns differ.
                func accent(_ graph:BassMap,_ time:Double)->Double {
                    var peak=0.0
                    for shift in [-0.018,0.012,0.043,0.074] {
                        let p=graph.sample(time+shift)
                        peak=max(peak,p.onset*0.42+p.kick*0.40+p.hats*0.18)
                    }
                    return peak
                }
                func answer(_ times:[Double],_ fallback:Int,_ velocity:Double) {
                    var value = -Double.infinity
                    var winner:Strike=(0,fallback,velocity)
                    for z in times {
                        let at=origin+z,f=z.truncatingRemainder(dividingBy:4)
                        let hit=accent(b,e.hit+f*e.b.beat)
                        let mask=accent(a,e.start+at*e.a.beat)
                        let slot=Int(2*f)
                        let note=melody.slots[slot]
                        let tone=note ?? fallback
                        let contrast=tone != strikes.last?.note
                        let score=hit-0.55*mask+(contrast ? 0.17:0)+(note==nil ? 0:0.10)
                        if score>value {
                            winner=(at,tone,min(1,velocity+0.16*hit-0.08*mask))
                            value=score
                        }
                    }
                    strikes.append(winner)
                }
                strikes.append((origin,first,0.78))
                answer([0.75,1,1.5],other,0.68)
                answer([2,2.5,3],first,0.74)
                // In bar two, answer on the pickups before exposing B's
                // exact sequence of notes and rests in the final bar.
                answer([4,4.25,4.5],first,0.78)
                answer([5,5.25,5.5],other,0.69)
                answer([6,6.5],middle,0.81)
                answer([7,7.25,7.5],last,0.71)
                // One quiet grace strike into an accented response. Avoid
                // filling every rest or smearing the first note of the hook.
                if let i=(4..<strikes.count).max(by:{strikes[$0].velocity<strikes[$1].velocity}),
                   strikes[i].velocity>0.79,strikes[i].at-strikes[i-1].at>=1 {
                    strikes.insert((strikes[i].at-0.25,strikes[i-1].note,0.48),at:i)
                }
            } else {
                strikes += [(origin,first,0.74),(origin+1.5,other,0.66),(origin+2,first,0.79)]
                strikes += [(origin+4,first,0.83),(origin+4.75,first,0.57),(origin+5.5,other,0.79),
                            (origin+6,middle,0.85),(origin+7.5,last,0.65)]
            }
        }
        for (i,note) in melody.slots.enumerated() {
            guard let note else{continue}
            // A held pair occupies one pad. Do not add a gratuitous
            // offbeat retrigger or fill a rest in the recorded phrase.
            if !i.isMultiple(of:2),melody.slots[i-1]==note {continue}
            let accent=i==0 ? 1.0:i.isMultiple(of:2) ? 0.94:0.83
            strikes.append((beats-4+Double(i)*0.5,note,accent))
        }
        return strikes.enumerated().compactMap { i,t in
            guard let pad=pads[t.note] else{return nil}
            let next=i+1<strikes.count ? strikes[i+1].at:beats
            let gate=min(t.velocity<0.68 ? 0.32:0.58,next-t.at-0.045)
            return Tap(at:t.at,pad:pad,gate:gate,velocity:t.velocity)
        }
    }
}

/// All audio operations here run once on the serial print worker. The
/// source may be a sung vowel, a tonal hit or an isolated bass stab.
struct PitchTransition {
    let pcm:AVAudioPCMBuffer,first:Int
    let performance:PitchPerformance

    private struct Sample {
        let pcm:AVAudioPCMBuffer,first:Int,count:Int,midi:Double,name:String
    }

    // Choose a short stable section, not the highest or loudest single
    // pitch frame. Three overlapping checks reject consonants and slides.
    private static func voiced(_ pcm:AVAudioPCMBuffer,first:Int,count:Int,name:String,
                               range:ClosedRange<Double>)->Sample? {
        let window=3880,step=1852,length=window+2*step
        guard first>=0,count>=length,first+count<=pcm.frameLength else{return nil}
        var best=0.0,hit:Sample?
        var previous:PitchDSP.Tone?,middle:PitchDSP.Tone?
        for i in stride(from:first,through:first+count-window,by:step) {
            let current=PitchDSP.estimate(pcm,first:i,count:window)
            defer {previous=middle;middle=current}
            guard let a=previous,let b=middle,let c=current,range.contains(b.midi),
                  abs(a.midi-b.midi)<0.45,abs(c.midi-b.midi)<0.45 else{continue}
            let drift=abs(a.midi-b.midi)+abs(c.midi-b.midi)
            let score=(a.weight+b.weight+c.weight)/(3+drift)
            guard score>max(0.060,best) else{continue}
            best=score
            let midi=(a.midi+2*b.midi+c.midi)/4
            hit=Sample(pcm:pcm,first:i-2*step,count:length,midi:midi,name:name)
        }
        return hit
    }

    private static func sample(_ e:Edit,voice:VocalExcerpts?)->Sample? {
        let start=Int((e.start*rate).rounded())
        let n=min(Int(4*e.a.beat*rate),Int(e.a.pcm.frameLength)-start)
        if let voice,let hit=voiced(voice.a,first:start-Int(voice.offsetA),count:n,
                                    name:"Vocal",range:44...83) {return hit}
        // Remove the kick and sub before testing the original instrument.
        if let clip=PitchDSP.excerpt(e.a.pcm,first:start,count:n),let p=clip.floatChannelData {
            for c in 0...1 {
                var low:Float=0,sub:Float=0
                for j in 0..<n {
                    low+=0.024*(p[c][j]-low);let body=p[c][j]-low
                    sub+=0.017*(body-sub);p[c][j]=body-sub
                }
            }
            if let hit=voiced(clip,first:0,count:n,name:"Hit",range:47...82) {return hit}
        }
        // The separated bass is time-aligned at a quarter of deck rate.
        // Bring a stable note into the midrange instead of stacking subs.
        if let graph=e.a.bassMap,
           let at=PitchArrange.source(graph,from:max(0,e.start-4*e.a.beat),until:e.start+4*e.a.beat),
           let samples=graph.excerpt(e.a,at:at,count:2180),
           let bass=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:13230),let p=bass.floatChannelData {
            bass.frameLength=bass.frameCapacity
            for j in 0..<8720 {
                let i=j/4,f=Float(j%4)/4
                let x=samples[i]+(samples[min(i+1,2179)]-samples[i])*f
                p[0][j]=x;p[1][j]=x
            }
            let estimate=PitchDSP.estimate(bass,first:0,count:5280)
            let midi=graph.sample(at+0.08).pitch
            let refined=estimate.flatMap{abs($0.midi-midi)<0.48 ? $0.midi:nil}
            let root=refined ?? midi
            // Keep the sampled bass audible on small speakers. Repeating
            // an integral number of its measured periods preserves the
            // note length when moving it up one or two octaves.
            let octaves=root<40 ? 2:root<49 ? 1:0
            let step=exp2(Double(octaves))/4
            let period=11025/(440*exp2((root-69)/12))
            let span=period*floor(1780/period),join=min(250,period*0.70)
            func bassAt(_ t:Double)->Float {
                let i=Int(t)
                return samples[i]+(samples[i+1]-samples[i])*Float(t-Double(i))
            }
            for j in 0..<13230 {
                let pos=Double(j)*step,phase=pos.truncatingRemainder(dividingBy:span)
                let u=min(1,phase/join),x=bassAt(phase)
                let y=pos>=span && phase<join ? x+(bassAt(phase+span)-x)*Float(1-u*u*(3-2*u)):x
                p[0][j]=y;p[1][j]=y
            }
            return Sample(pcm:bass,first:0,count:13230,midi:root+12*Double(octaves),name:"Bass")
        }
        if let hit=voiced(e.a.pcm,first:start,count:n,name:"Hit",range:30...83) {return hit}
        // A break or breath on A may leave no stable sample in this bar.
        // Borrow only from a phrase the audience has already heard.
        let before=min(start,Int(8*e.a.beat*rate))
        if before>=7584,let clip=e.a.stem?.excerpt(e.a.pcm,at:start-before,count:before),
           let hit=voiced(clip,first:0,count:before,name:"Vocal",range:44...83) {return hit}
        return voiced(e.a.pcm,first:start-before,count:before,name:"Hit",range:34...83)
    }

    /// A manually selected cue need not have a bass cache. Listen to an
    /// isolated sung hook, then the recording itself before using its key.
    private static func melody(_ e:Edit)->PitchBar? {
        let b=e.b,beat=b.beat,time=e.hit
        if let bar=PitchBar.read(b.bassMap,at:time,beat:beat) {return bar}
        let offset=Int((time*rate).rounded()),n=Int(4*beat*rate)
        func hear(_ pcm:AVAudioPCMBuffer,_ base:Int)->PitchBar? {
            let span=min(4200,Int(beat*0.17*rate))
            return PitchBar.measured { fraction in
                let frame=base+Int(fraction*beat*rate)-span/2
                guard let tone=PitchDSP.estimate(pcm,first:frame,count:span),tone.weight>0.055 else{return nil}
                return (tone.midi,tone.weight)
            }
        }
        if let v=b.stem,v.voiced(time,time+4*beat)>0.35,
           let clip=v.excerpt(b.pcm,at:offset,count:n),let line=hear(clip,0) {return line}
        if let line=hear(b.pcm,offset) {return line}
        // Some hooks start with one sustained root and answer a bar
        // later. Quote that actual response before using a key cadence.
        if let riff=PitchBar.read(b.bassMap,at:time+4*beat,beat:beat) {return riff}
        if let v=b.stem,v.voiced(time+4*beat,time+8*beat)>0.35,
           let clip=v.excerpt(b.pcm,at:offset+n,count:n),let line=hear(clip,0) {return line}
        return PitchBar.cadence(b.musicalKey)
    }

    // Fit the entire melodic contour in a single register rather than
    // folding each note independently to its nearest pitch class.
    private static func layout(_ bar:PitchBar)->[Int] {
        let used=Set(bar.notes)
        let mid=(used.min()!+used.max()!)/2
        var notes=used
        for n in 0...8 where notes.count<8 {
            notes.insert(mid+n)
            if notes.count<8 {notes.insert(mid-n)}
        }
        return notes.sorted()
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

    init(_ e:Edit,landing:Int,voice:VocalExcerpts?)throws {
        guard e.kind==PitchArrange.style,[2,4].contains(e.bars),landing>0 else {
            throw BuildFailure("Pitch Play needs two or four bars")
        }
        guard let bar=Self.melody(e) else {
            throw BuildFailure("Pitch Play needs a clear hook or key • cue a different bar")
        }
        guard let sample=Self.sample(e,voice:voice) else {
            throw BuildFailure("No clean note to sample • try a later phrase")
        }
        let notes=Self.layout(bar)
        let mid=Double(notes.first!+notes.last!)/2
        // The printed edit will pass through B's speed and key units.
        // Print at the original pitches. Transpose the display only.
        let lift=sample.midi<43 ? 12.0:0
        let shift=12*Int(((sample.midi+lift-mid)/12).rounded())
        let visible=shift+Int((e.b.cents/100).rounded())
        let labels=notes.map{m -> String in
            let k=m+visible
            return NoteKey.names[(k%12+12)%12]+String(k/12-1)
        }
        let ratios=notes.map{exp2((Double($0+shift)-sample.midi)/12)}
        let pads=Dictionary(uniqueKeysWithValues:notes.enumerated().map{($0.element,$0.offset)})
        let taps=PitchPerformance.events(bar,pads:pads,beats:e.beats,edit:e)
        guard let bank=PitchDSP.make(sample.pcm,first:sample.first,count:sample.count,ratios:ratios,
                                     active:Set(taps.map(\.pad))) else {
            throw BuildFailure("Pitch Play needs a stronger note • try another cue")
        }
        let width=e.unit*rate
        let start=Int((4*width).rounded()),size=landing-start
        guard size>0,let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(size)),
              let p=clip.floatChannelData else{throw BuildFailure("Cannot prepare Pitch Play")}
        clip.frameLength=clip.frameCapacity
        for c in 0...1 {p[c].update(repeating:0,count:size)}
        let rms=Self.rms(e.a.pcm,first:Int(e.start*rate),n:Int(4*e.a.beat*rate))
        let target=clamp(0.65*rms,0.026,0.108)
        var played=[PitchPerformance.Tap]()
        defer {withExtendedLifetime(bank){}}
        for (index,tap) in taps.enumerated() {
            let at=Int((tap.at*width).rounded())-start
            let view=bank.table[tap.pad]
            let n=min(Int(tap.gate*width),view.length,size-at)
            guard at>=0,n>350 else{continue}
            var power=0.0,peak=0.0
            for i in 0..<n {
                let frame=view.data[i]
                power+=Double((frame*frame).sum())
                peak=max(peak,Double(abs(frame.x)),Double(abs(frame.y)))
            }
            guard peak>0.001,power.isFinite else{continue}
            let mean=sqrt(power/Double(2*n))
            // Bound both the RMS and the peak of each stereo tap. One
            // common gain preserves the sample's original stereo image.
            let gain=min(6.0,target/mean,0.35/peak)*tap.velocity
            let tail=min(n/3,840)
            let next=index+1<taps.count ? taps[index+1].at:e.beats
            let echo=at+Int((0.75*width).rounded())
            let room=e.a.bassMap != nil && tap.at<e.beats-4 && echo+n<size &&
                next-tap.at>0.87+Double(n)/width
            let reply=tap.at<8 ? SIMD2<Float>(0.19,0.07):SIMD2<Float>(0.06,0.16)
            var low=SIMD2<Float>.zero
            for i in 0..<n {
                let edge=Double(min(tail,n-1-i))/Double(tail)
                let x=view.data[i]*Float(gain*edge*edge*(3-2*edge))
                p[0][at+i]+=x[0];p[1][at+i]+=x[1]
                if room {
                    low+=(x-low)*0.29
                    let y=low*reply
                    p[0][echo+i]+=y.x;p[1][echo+i]+=y.y
                }
            }
            played.append(.init(at:tap.at,pad:tap.pad,gate:Double(n)/width,velocity:tap.velocity))
        }
        let show=PitchPerformance(labels:labels,taps:played,sample:sample.name,measured:bar.measured)
        guard show.valid,played.count==taps.count else{throw BuildFailure("Pitch Play sample too short")}
        performance=show;pcm=clip;first=start
    }
}
