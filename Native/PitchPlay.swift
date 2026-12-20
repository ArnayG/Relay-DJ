import AVFoundation
import Accelerate
import Synchronization
import os

#if !PITCH_CHECK
/// One monophonic instrument per deck. Attach after its tempo processor so
/// the pad tuning is independent of the sampled deck's current pitch fader.
final class PitchPlay {
    private let voice=PitchVoice()
    private var node:AVAudioSourceNode?
    private static let worker=DispatchQueue(label:"local.pitchplay.prepare",qos:.userInitiated)
    private var ticket=0
    private(set) var ready=false,preparing=false
    private(set) var labels=PitchScale.manual.labels,shifts=PitchScale.manual.shifts
    private(set) var targetKey="Chromatic",suggested=[Int]()
    private(set) var clipStart:Double?
    private(set) var isolated=false
    var lit:Int? {voice.lit}
    private(set) var preLit:Int?
    private(set) var landing:PitchLanding?
    private(set) var revision:Int?
    private var installed:PitchBank?
    private var captured:Sample?
    private var rehearsal:(anchor:Double,beat:Double)?
    var checkAfter=0.0
    var transportMarker:Double?
    var privateTicket:Int?
    private struct Sample {
        let pcm:AVAudioPCMBuffer
        let pitch:Double?
    }
    func beginGuide(at anchor:Double,beat:Double) {rehearsal=(anchor,beat)}
    func updateGuide(now:Double,phase:Double?) {
        guard ready,!preparing,!suggested.isEmpty else {preLit=nil;return}
        if let run=rehearsal {
            let progress=(now-run.anchor)/run.beat
            if progress<4 {
                preLit=PitchGuide.upcoming(suggested,phase:progress,repeatLoop:false)
                return
            }
            rehearsal=nil
        }
        preLit=phase.map{PitchGuide.upcoming(suggested,phase:$0,repeatLoop:true)} ?? suggested.first
    }
    func privatePreview(beat:Double,completion:@escaping (AVAudioPCMBuffer?)->Void) {
        guard let installed else{completion(nil);return}
        let line=suggested
        Self.worker.async {
            let clip=PitchDSP.demo(installed,pads:line,beat:beat)
            DispatchQueue.main.async {completion(clip)}
        }
    }

    func connect(_ engine:AVAudioEngine,to parent:AVAudioNode,level:ChannelLevel) {
        guard node==nil else{return}
        let render=voice,trim=LevelRamp(level)
        let source=AVAudioSourceNode(format:stereo) { silent,_,frames,output in
            let buffers=UnsafeMutableAudioBufferListPointer(output)
            guard buffers.count==2,let l=buffers[0].mData,let r=buffers[1].mData else{return kAudio_ParamError}
            let active=render.fill(l.assumingMemoryBound(to:Float.self),
                                   r.assumingMemoryBound(to:Float.self),Int(frames))
            trim.render(l.assumingMemoryBound(to:Float.self),r.assumingMemoryBound(to:Float.self),Int(frames),active:active)
            silent.pointee=ObjCBool(!active)
            return noErr
        }
        engine.attach(source)
        engine.connect(source,to:parent,format:stereo)
        node=source
    }

    func trigger(_ pad:Int) {
        guard ready,(0..<8).contains(pad) else{return}
        voice.play(pad)
    }
    func stop(){voice.play(nil);rehearsal=nil;preLit=nil}
    func clear(){
        ticket &+= 1
        voice.install(nil);installed=nil;captured=nil;revision=nil;landing=nil
        privateTicket=nil;rehearsal=nil;preLit=nil;checkAfter=0;transportMarker=nil
        ready=false;preparing=false;clipStart=nil;isolated=false
        targetKey="Chromatic";suggested=[]
        labels=PitchScale.manual.labels;shifts=PitchScale.manual.shifts
    }

    /// nil uses isolated vocals on a clearly voiced cue, false always uses
    /// the original mix, true explicitly requires an isolated vocal.
    func capture(_ deck:Deck,target:Deck,plan:PitchPlan,at seconds:Double,beats:Double,vocal:Bool?=nil,
                 completion:@escaping (String)->Void) {
        guard !preparing else{completion("Preparing pitch pads…");return}
        guard let source=deck.buffer,let guide=target.buffer,source.format==stereo,guide.format==stereo,
              let track=deck.track,target.track != nil,seconds.isFinite,beats.isFinite,beats>0,
              seconds>=0,seconds<deck.duration else{completion("Choose a sample on the deck");return}
        let first=Int((seconds*rate).rounded())
        let count=min(Int(source.frameLength)-first,Int((min(3,beats*deck.beat)*rate).rounded()))
        guard count>=882 else{completion("Choose a longer sample");return}
        let start=Double(first)/rate,end=Double(first+count)/rate
        let stem=track.stem
        let useVoice=vocal ?? ((stem?.voiced(start,end) ?? 0)>0.30)
        preparing=true;ticket &+= 1
        let id=ticket
        Self.worker.async {
            let cut=useVoice ? stem?.excerpt(source,at:first,count:count):nil
            let useCut=cut.map{PitchDSP.audible($0,first:0,count:count)} ?? false
            let clip=useCut ? cut:PitchDSP.excerpt(source,first:first,count:count)
            guard (vocal != true || useCut),let clip,PitchDSP.audible(clip,first:0,count:count) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.ticket==id else{return}
                    self.preparing=false
                    completion(vocal==true ? "No isolated vocal here • try the mix":"Quiet sample • try a different cue")
                }
                return
            }
            let sample=Sample(pcm:clip,pitch:PitchDSP.note(clip,first:0,count:count))
            let hit=plan.resolve()
            let scale=PitchScale(sample.pitch,key:hit.key,shift:hit.shift)
            let pattern=PitchDSP.pattern(plan.b,at:hit,scale:scale)
            let prepared=PitchDSP.make(clip,first:0,count:count,scale:scale)
            DispatchQueue.main.async { [weak self,weak deck,weak target] in
                guard let self,self.ticket==id else{return}
                self.preparing=false
                guard deck?.buffer===source,target?.buffer===guide else{
                    completion("Deck changed • capture again");return
                }
                guard let prepared else {completion("Could not tune this sample");return}
                self.captured=sample;self.clipStart=start;self.isolated=useCut
                self.install(prepared,scale:scale,pattern:pattern,at:hit,revision:plan.revision)
                completion((useCut ? "Vocal":"Sample")+" • "+scale.key+" • "+timeString(hit.at))
            }
        }
    }

    private func install(_ sound:PitchBank,scale:PitchScale,pattern:[Int],at hit:PitchLanding,revision:Int) {
        if sound !== installed {voice.install(sound);installed=sound}
        labels=scale.labels;shifts=scale.shifts
        targetKey=scale.key;suggested=pattern;preLit=pattern.first
        self.revision=revision;landing=hit;ready=true
    }

    /// Keep the original short PCM excerpt for a retune. A different cue
    /// in the same key changes the lights without interrupting a held pad.
    func update(_ plan:PitchPlan,completion:@escaping ()->Void) {
        guard !preparing,ready,revision != plan.revision,
              let captured,let installed,let old=landing else{return}
        preparing=true;ticket &+= 1
        let id=ticket
        Self.worker.async {
            let hit=plan.resolve()
            if hit.sameSound(as:old) {
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.ticket==id else{return}
                    self.revision=plan.revision;self.preparing=false;completion()
                }
                return
            }
            let scale=PitchScale(captured.pitch,key:hit.key,shift:hit.shift)
            let pattern=PitchDSP.pattern(plan.b,at:hit,scale:scale)
            let same=old.key==hit.key && abs(old.shift-hit.shift)<0.001
            let sound=same ? installed:PitchDSP.make(captured.pcm,first:0,count:Int(captured.pcm.frameLength),scale:scale)
            DispatchQueue.main.async { [weak self] in
                guard let self,self.ticket==id else{return}
                self.preparing=false
                guard let sound else {self.clear();completion();return}
                self.install(sound,scale:scale,pattern:pattern,at:hit,revision:plan.revision)
                completion()
            }
        }
    }
}
#endif

struct PitchScale {
    let labels:[String],shifts:[Int],notes:[Int],ratios:[Double],key:String
    static let manual=PitchScale(nil,key:"",shift:0)
    init(_ midi:Double?,key:String,shift:Double) {
        let base=Int((midi ?? 60).rounded())
        let target=NoteKey(key.replacingOccurrences(of:"~",with:""))
        if let midi,let target {
            let steps=target.minor ? [0,2,3,5,7,8,10,12]:[0,2,4,5,7,9,11,12]
            let low=target.root+12*Int((Double(base-6-target.root)/12).rounded())
            notes=steps.map{low+$0}
            shifts=notes.map{$0-base}
            self.key=key
            // Follow the target's fractional pitch when vinyl tempo is unlocked.
            let cents=shift-shift.rounded()
            ratios=notes.map{exp2((Double($0)+cents-midi)/12)}
        } else {
            shifts=Array(-3...4)
            notes=midi==nil ? []:shifts.map{base+$0}
            self.key="Chromatic"
            ratios=shifts.map{exp2(Double($0)/12)}
        }
        labels=notes.isEmpty ? shifts.map{$0>0 ? "+\($0)":"\($0)"}:
            notes.map{NoteKey.names[$0%12]+String($0/12-1)}
    }
}

enum PitchDSP {
    struct Tone {
        let midi:Double,weight:Double
    }
    static func audible(_ pcm:AVAudioPCMBuffer,first:Int,count:Int)->Bool {
        guard first>=0,count>0,first+count<=pcm.frameLength,let channels=pcm.floatChannelData else{return false}
        var peak:Float=0
        for c in 0...1 {
            var top:Float=0
            vDSP_maxmgv(channels[c]+first,1,&top,vDSP_Length(count))
            peak=max(peak,top)
        }
        return peak.isFinite && peak>0.001
    }

    // YIN's normalized difference, with parabolic lag interpolation. Work
    // on a low-passed, decimated frame so no FFT setup is needed per note.
    static func estimate(_ pcm:AVAudioPCMBuffer,first:Int,count:Int)->Tone? {
        guard first>=0,first+count<=pcm.frameLength,count>=882,let c=pcm.floatChannelData else{return nil}
        let n=min(count/8,660),hz=rate/8
        let last=min(n/2-1,Int(hz/35))
        var samples=[Float](repeating:0,count:n),smooth=[Float](repeating:0,count:8*n-7),power=0.0
        var sum:Float=0
        for i in 0..<(8*n) {
            let j=first+i
            sum+=c[0][j]+c[1][j]
            if i>=8 {sum-=c[0][j-8]+c[1][j-8]}
            if i>=7 {
                let value=sum/16
                smooth[i-7]=value
                if i%8==7 {samples[i/8]=value;power+=Double(value*value)}
            }
        }
        let rms=sqrt(power/Double(n))
        guard rms.isFinite,rms>0.0005 else{return nil}
        var curve=[Double](repeating:1,count:last+1)
        samples.withUnsafeBufferPointer { data in
            let a=data.baseAddress!
            var total=0.0
            for lag in 1...last {
                var delta:Float=0
                vDSP_distancesq(a,1,a+lag,1,&delta,vDSP_Length(n-last))
                total+=Double(delta)
                if total>1e-12 {curve[lag]=Double(delta)*Double(lag)/total}
            }
        }
        var best=5
        for k in 5..<last where curve[k]<=curve[k-1] && curve[k]<curve[k+1] {
            if curve[k]<curve[best] {best=k}
            if curve[k]<0.16 {best=k;break}
        }
        guard curve[best]<0.32,curve[best]<=curve[best-1],curve[best]<curve[best+1] else{return nil}
        // Refine the chosen period at the original sample rate. On high
        // vocals a single decimated lag can span more than a semitone.
        let lo=(best-1)*8,window=smooth.count-lo-16
        var local=[Float](repeating:0,count:17)
        smooth.withUnsafeBufferPointer { data in
            let a=data.baseAddress!
            for k in 0...16 {vDSP_distancesq(a,1,a+lo+k,1,&local[k],vDSP_Length(window))}
        }
        var index=1
        for k in 2...15 where local[k]<local[index] {index=k}
        let left=Double(local[index-1]),right=Double(local[index+1])
        let tweak=0.5*(left-right)/max(1e-12,left+right-2*Double(local[index]))
        let lag=Double(lo+index)+max(-0.5,min(0.5,tweak))
        return Tone(midi:69+12*log2(rate/lag/440),weight:pow(1-curve[best],2)*sqrt(rms))
    }

    private static func dominant(_ tones:[Tone])->Double? {
        guard !tones.isEmpty else{return nil}
        var best=0.0,result=0.0
        for a in tones {
            var total=0.0,center=0.0
            for b in tones where abs(a.midi-b.midi)<0.62 {
                total+=b.weight;center+=b.midi*b.weight
            }
            if total>best {best=total;result=center/total}
        }
        return best>0 ? result:nil
    }
    static func note(_ pcm:AVAudioPCMBuffer,first:Int,count:Int)->Double? {
        let span=min(count,4800)
        var tones=[Tone]()
        for at in stride(from:0,through:min(count-span,35280),by:1323) {
            if let tone=estimate(pcm,first:first+at,count:span) {
                tones.append(Tone(midi:tone.midi,weight:tone.weight/(1+Double(at)/10584)))
            }
        }
        return dominant(tones)
    }

    static func excerpt(_ pcm:AVAudioPCMBuffer,first:Int,count:Int)->AVAudioPCMBuffer? {
        guard first>=0,count>0,first+count<=pcm.frameLength,let source=pcm.floatChannelData,
              let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)),
              let output=clip.floatChannelData else{return nil}
        clip.frameLength=clip.frameCapacity
        for c in 0...1 {output[c].update(from:source[c]+first,count:count)}
        return clip
    }

    #if !PITCH_CHECK
    static func pattern(_ target:SongSide,at hit:PitchLanding,scale:PitchScale)->[Int] {
        guard target.known,!scale.notes.isEmpty,hit.at>=0,hit.at<target.length else{return []}
        // On sung hooks prioritize the isolated lead. Its pitch is otherwise
        // easily masked by a much louder bass note on the same beat.
        let first=Int((hit.at*rate).rounded())
        let count=min(Int(target.pcm.frameLength)-first,Int((8*hit.beat*rate).rounded()))
        if count>0,let stem=target.stem,stem.voiced(hit.at,hit.at+4*hit.beat)>0.38,
           let voice=stem.excerpt(target.pcm,at:first,count:count) {
            let tune=motif(voice,bass:nil,at:0,beat:hit.beat,shift:hit.shift,scale:scale)
            if !tune.isEmpty {return tune}
        }
        if let bass=target.bassMap,bass.frames==Int(target.pcm.frameLength) {
            let low=motif(target.pcm,bass:bass,at:hit.at,beat:hit.beat,shift:hit.shift,scale:scale)
            if !low.isEmpty {return low}
        }
        return motif(target.pcm,bass:nil,at:hit.at,beat:hit.beat,shift:hit.shift,scale:scale)
    }
    #endif

    /// Read the actual landing bar. A second bar can confirm ambiguous
    /// pitches but may never substitute its own melody for a quiet opening.
    static func motif(_ pcm:AVAudioPCMBuffer,bass:BassMap?,at cue:Double,beat:Double,shift:Double,
                      scale:PitchScale)->[Int] {
        guard !scale.notes.isEmpty,scale.key != "Chromatic",cue.isFinite,cue>=0,
              beat.isFinite,(0.12...3).contains(beat),shift.isFinite else{return []}
        let duration=Double(pcm.frameLength)/rate
        let coarse=shift.rounded()
        var melody=[Int?](),solid=[Bool](),lastPitch:Double?,lastPad:Int?
        for i in 0..<16 {
            let start=cue+Double(i)*beat/2
            guard start+0.40*beat<=duration else{break}
            var tones=[Tone]()
            if let bass {
                for offset in [0.10,0.18,0.26,0.34,0.42] {
                    let b=bass.sample(start+offset*beat)
                    if b.confidence>0.43,b.bass>0.08,b.pitch>0,b.pitch.isFinite {
                        tones.append(Tone(midi:b.pitch,weight:b.confidence*b.bass))
                    }
                }
            }
            if tones.count<2 {
                tones.removeAll(keepingCapacity:true)
                let count=min(4800,Int(beat*0.27*rate))
                for u in [0.055,0.129,0.202] {
                    if let t=estimate(pcm,first:Int((start+beat*u)*rate),count:count) {tones.append(t)}
                }
            }
            let midi=dominant(tones)
            let pad=midi.flatMap { pitch -> Int? in
                // The scale has already absorbed the residual vinyl cents.
                // Match pitch classes after just the integral transposition.
                var best=0.58,choice:Int?
                for (index,note) in scale.notes.enumerated() {
                    let delta=pitch+coarse-Double(note)
                    var distance=abs(delta-12*(delta/12).rounded())
                    if let lastPitch,let lastPad {
                        let contour=Double(note-scale.notes[lastPad])-(pitch-lastPitch)
                        distance+=0.04*min(1,abs(contour)/12)
                    }
                    if distance<best {best=distance;choice=index}
                }
                return choice
            }
            melody.append(pad)
            let votes=midi.map{p in tones.filter{abs($0.midi-p)<0.52}.count} ?? 0
            solid.append(votes>=2)
            if let pad {lastPitch=midi;lastPad=pad}
        }
        guard melody.count>=8 else{return []}
        var winner=[Int](),best=0.0
        for step in [2,1] {
            var line=[Int](),matches=0,strong=0,changes=0
            for j in stride(from:0,to:8,by:step) {
                guard let note=melody[j] else{break}
                if j+8<melody.count,note==melody[j+8] {matches+=1}
                if solid[j] {strong+=1}
                if j%2==1,note != melody[j-1] {changes+=1}
                line.append(note)
            }
            let count=line.count
            guard count==8/step,Set(line).count>=2,
                  strong==count || (strong*2>=count && matches*4>=count*3) else{continue}
            // Prefer four hand-playable taps unless the offbeats genuinely
            // move. Do not promote repeated held notes to a drum roll.
            if step==1 && changes<2 {continue}
            let score=Double(strong+matches)/Double(count)+Double(Set(line).count)*0.04+Double(changes)*0.05
            if score>best {best=score;winner=line}
        }
        return winner
    }

    /// Render the same immutable samples and choke envelopes for private
    /// audition. This never publishes a pad command to the main output.
    static func demo(_ bank:PitchBank,pads:[Int],beat:Double)->AVAudioPCMBuffer? {
        guard (pads.count==4 || pads.count==8),pads.allSatisfy({(0..<8).contains($0)}),
              beat.isFinite,(0.10...4).contains(beat) else{return nil}
        let step=beat*PitchGuide.step(pads.count)*rate
        let total=Int((4*beat*rate).rounded())
        guard let result=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(total+PitchBank.attack)),
              let p=result.floatChannelData else{return nil}
        result.frameLength=result.frameCapacity
        let voice=PitchVoice()
        voice.install(bank)
        for (index,pad) in pads.enumerated() {
            let start=Int((Double(index)*step).rounded()),end=Int((Double(index+1)*step).rounded())
            voice.play(pad)
            _=voice.fill(p[0]+start,p[1]+start,end-start)
        }
        voice.play(nil)
        _=voice.fill(p[0]+total,p[1]+total,PitchBank.attack)
        return result
    }

    // A Blackman-windowed sinc bank limits aliasing when a sample plays
    // faster. Varispeed keeps transients and stereo phase intact. Higher
    // pads intentionally play shorter notes, as on a hardware sampler.
    static func make(_ pcm:AVAudioPCMBuffer,first:Int,count:Int,scale:PitchScale)->PitchBank? {
        make(pcm,first:first,count:count,ratios:scale.ratios)
    }

    // A measured bassline may use chromatic passing tones. Printed Tone
    // Play can voice those directly without snapping them to a scale.
    static func make(_ pcm:AVAudioPCMBuffer,first:Int,count:Int,ratios:[Double])->PitchBank? {
        make(pcm,first:first,count:count,ratios:ratios,active:nil)
    }

    // Manual banks still build all eight pads. An arranged phrase only
    // needs the ratios it actually strikes, often just two or three.
    static func make(_ pcm:AVAudioPCMBuffer,first:Int,count:Int,ratios:[Double],active:Set<Int>?)->PitchBank? {
        guard ratios.count==8,ratios.allSatisfy({(0.25...4).contains($0)}) else{return nil}
        guard audible(pcm,first:first,count:count),let channels=pcm.floatChannelData else{return nil}
        let taps=32,phases=256
        var input=Array(repeating:[Float](repeating:0,count:count+taps),count:2)
        for c in 0...1 {
            input[c].withUnsafeMutableBufferPointer{($0.baseAddress!+taps/2-1).update(from:channels[c]+first,count:count)}
            guard input[c].allSatisfy(\.isFinite) else{return nil}
        }
        var sounds=[[SIMD2<Float>]](),peak:Float=0
        for (pad,ratio) in ratios.enumerated() {
            if let active,!active.contains(pad) {sounds.append([.zero]);continue}
            let cutoff=0.96/max(1,ratio)
            var kernel=[Float](repeating:0,count:phases*taps)
            for phase in 0..<phases {
                var total:Float=0
                for t in 0..<taps {
                    let x=Double(t-taps/2+1)-Double(phase)/Double(phases)
                    let angle=2*Double.pi*x/Double(taps)
                    let window=0.42+0.50*cos(angle)+0.08*cos(2*angle)
                    let sinc=x==0 ? cutoff:sin(.pi*x*cutoff)/(.pi*x)
                    let gain=Float(window*sinc)
                    kernel[phase*taps+t]=gain;total+=gain
                }
                for t in 0..<taps {kernel[phase*taps+t]/=total}
            }
            let length=Int(ceil(Double(count)/ratio))
            var sound=[SIMD2<Float>](repeating:.zero,count:length)
            for channel in 0...1 {
                input[channel].withUnsafeBufferPointer { data in
                    kernel.withUnsafeBufferPointer { table in
                        let src=data.baseAddress!,coeff=table.baseAddress!
                        for j in 0..<length {
                            let q=Int((Double(j)*ratio*Double(phases)).rounded())
                            var v:Float=0
                            vDSP_dotpr(src+q/phases,1,coeff+(q%phases)*taps,1,&v,vDSP_Length(taps))
                            sound[j][channel]=v;peak=max(peak,abs(v))
                        }
                    }
                }
            }
            sounds.append(sound)
        }
        guard peak.isFinite,peak>0.0005 else{return nil}
        let gain=min(1.8,0.58/peak)
        return PitchBank(sounds,gain:gain)
    }
}

// Only the control thread acquires or releases the owner of these immutable
// sample pointers. The render callback reads a borrowed, fixed-size table.
final class PitchBank {
    typealias Frame=SIMD2<Float>
    struct View {
        let data:UnsafeMutablePointer<Frame>,length:Int
    }
    static let attack=176
    let table=UnsafeMutablePointer<View>.allocate(capacity:8)
    init(_ sounds:[[Frame]],gain:Float) {
        precondition(sounds.count==8)
        for (i,sound) in sounds.enumerated() {
            let n=sound.count
            let destination=UnsafeMutablePointer<Frame>.allocate(capacity:n)
            for j in 0..<n {
                let attack=Double(min(j,Self.attack-1))/Double(Self.attack-1)
                let release=Double(min(n-1-j,528))/528
                let fade=0.5-0.5*cos(.pi*min(attack,release))
                (destination+j).initialize(to:sound[j]*(gain*Float(fade)))
            }
            (table+i).initialize(to:View(data:destination,length:n))
        }
    }
    deinit {
        for i in 0..<8 {
            table[i].data.deinitialize(count:table[i].length)
            table[i].data.deallocate()
        }
        table.deinitialize(count:8);table.deallocate()
    }
}

final class PitchVoice:@unchecked Sendable {
    private typealias Frame=PitchBank.Frame
    private struct Source {
        var owner:PitchBank?
        var table:UnsafePointer<PitchBank.View>?
        var version=0
    }
    private let source=OSAllocatedUnfairLock(uncheckedState:Source())
    private let requested=Atomic<UInt64>(0),finished=Atomic<UInt64>(0)
    private var serial:UInt64=0
    var lit:Int? {
        let command=requested.load(ordering:.acquiring)
        let note=Int(command & 15)-1
        return note>=0 && finished.load(ordering:.acquiring) != command ? note:nil
    }
    func play(_ pad:Int?) {
        serial &+= 16
        let code=pad.map{$0>=0 && $0<8 ? $0+1:0} ?? 0
        requested.store(serial | UInt64(code),ordering:.releasing)
    }
    func install(_ bank:PitchBank?) {
        play(nil)
        let retired=source.withLockUnchecked { state in
            let old=state.owner
            state.owner=bank
            state.table=bank.map{UnsafePointer($0.table)}
            state.version &+= 1
            return old
        }
        withExtendedLifetime(retired) {}
    }

    // Everything below (except initialization) belongs to the audio callback.
    private let release=UnsafeMutablePointer<Float>.allocate(capacity:PitchBank.attack)
    private let tail=UnsafeMutablePointer<Frame>.allocate(capacity:PitchBank.attack)
    private var seen:UInt64=0,version=0,voice = -1,cursor=0,tailAt=PitchBank.attack
    private var last=Frame.zero
    init() {
        tail.initialize(repeating:.zero,count:PitchBank.attack)
        for i in 0..<PitchBank.attack {
            let q=Double(i)/Double(PitchBank.attack-1)
            (release+i).initialize(to:Float(0.5+0.5*cos(.pi*q)))
        }
    }
    deinit {
        tail.deinitialize(count:PitchBank.attack);tail.deallocate()
        release.deinitialize(count:PitchBank.attack);release.deallocate()
    }

    // Preserve the next few milliseconds of the actual waveform. A rapid
    // roll folds an earlier release into the new one without growing voices.
    private func choke(_ table:UnsafePointer<PitchBank.View>?) {
        guard voice>=0 else{return}
        let prior=table?[voice]
        for j in 0..<PitchBank.attack {
            var sample=Frame.zero
            if let prior {
                if cursor+j<prior.length {sample=prior.data[cursor+j]}
                if tailAt+j<PitchBank.attack {sample+=tail[tailAt+j]}
            } else {
                sample=last
            }
            tail[j]=sample*release[j]
        }
        tailAt=0;voice = -1
    }

    @inline(__always) private func render(_ table:UnsafePointer<PitchBank.View>?,
                                          _ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>,_ n:Int)->Bool {
        let current=voice>=0 ? table?[voice]:nil
        if current==nil && tailAt>=PitchBank.attack {
            memset(l,0,n*MemoryLayout<Float>.stride);memset(r,0,n*MemoryLayout<Float>.stride)
            last = .zero
            return false
        }
        for i in 0..<n {
            var value=Frame.zero
            if let current,cursor<current.length {
                value=current.data[cursor];cursor+=1
                if cursor==current.length {
                    voice = -1
                    finished.store(seen,ordering:.releasing)
                }
            }
            if tailAt<PitchBank.attack {value+=tail[tailAt];tailAt+=1}
            l[i]=value.x;r[i]=value.y;last=value
        }
        return true
    }

    func fill(_ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>,_ n:Int)->Bool {
        // Never wait if the control thread is publishing a new bank.
        if let active=source.withLockIfAvailableUnchecked({ state -> Bool in
            if version != state.version {choke(nil);version=state.version}
            let command=requested.load(ordering:.acquiring)
            if command != seen {
                choke(state.table)
                seen=command;cursor=0
                voice=state.table==nil ? -1:Int(command & 15)-1
            }
            return render(state.table,l,r,n)
        }) {return active}
        choke(nil)
        return render(nil,l,r,n)
    }
}
