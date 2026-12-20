import AppKit
import AVFoundation
import Accelerate

func clamp(_ x:Double,_ lo:Double=0,_ hi:Double=1)->Double { min(hi,max(lo,x)) }
let pi = Double.pi
let rate = 44100.0
let stereo = AVAudioFormat(standardFormatWithSampleRate:rate,channels:2)!
struct Track {
    let title:String,genre:String,file:URL?,index:Int
    let song:SongIdentity
    var bpm:Double
    var classifications:[String]?
    var analysis:TrackAnalysis?
    var stem:VocalStem?
    var bassMap:BassMap?
    init(title:String,genre:String,bpm:Double,file:URL?,index:Int) {
        self.title=title;self.genre=genre;self.bpm=bpm;self.file=file;self.index=index;song=SongIdentity(title,genre)
    }
    func withBPM(_ value:Double)->Self {var t=self;t.bpm=value;return t}
    func decode() throws -> AVAudioPCMBuffer {
        let buffer=try decodeSource()
        if let file,let analysis,analysis.frames==Int(buffer.frameLength),analysis.stamp==TrackAnalysis.stamp(file) {
            buffer.applyLevel(analysis.loudness,analysis.gain)
        } else {try buffer.matchTrackLoudness()}
        return buffer
    }
    private func decodeSource() throws -> AVAudioPCMBuffer {
        if let file {
            let f = try AVAudioFile(forReading:file)
            let fmt=f.processingFormat
            let frames=Double(f.length)*rate/fmt.sampleRate
            // A deck holds decoded PCM. Bound both conversion buffers before allocating.
            let budget=Double(512*1024*1024)
            guard f.length>0, fmt.channelCount>0, frames.isFinite, frames>0,
                  frames*8<=budget,Double(f.length)*Double(fmt.channelCount)*4<=budget,
                  let source = AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(f.length)) else { throw CocoaError(.fileReadTooLarge) }
            try f.read(into:source)
            guard source.frameLength>0 else {throw CocoaError(.fileReadCorruptFile)}
            if f.processingFormat == stereo { return source }
            guard let converter=AVAudioConverter(from:f.processingFormat,to:stereo),
                  let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(frames.rounded(.up))+64) else {throw CocoaError(.fileReadCorruptFile)}
            var sent=false, err:NSError?
            converter.convert(to:out,error:&err){ _,status in
                if sent {status.pointee = .endOfStream; return nil}
                sent=true; status.pointee = .haveData; return source
            }
            guard err==nil, out.frameLength>0 else {throw CocoaError(.fileReadCorruptFile)}
            return out
        }
        let beat=60/bpm, count=Int(128*beat*rate)
        let buf=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count))!
        buf.frameLength=buf.frameCapacity
        let samples=buf.floatChannelData!
        var seed:UInt32=7
        for n in 0..<count {
            let q=Double(n)/rate/beat,k=Int(q),u=(q-Double(k))*beat,h=u.truncatingRemainder(dividingBy:beat/2)
            let root=[55.0,43.654,48.999,41.203][(k/4)%4]
            let note=[0.0,3,7,10,12,7,3,7][(Int(q*2)*(index+1)+k/16)%8]
            let f=root*4*pow(2,note/12)
            seed=1664525 &* seed &+ 1013904223
            let noise=Double(seed)/2147483648-1
            var v=0.59*sin(2*pi*(48*u+2.8*(1-exp(-42*u))))*exp(-12*u)
            if (index==2 && k%4==1) || (48..<56).contains(k) {v=0}
            v += 0.26*sin(2*pi*root*u)*sin(pi*u/beat)
            v += noise*(0.14*exp(-55*h)+(k%2==1 ? 0.24*exp(-22*u):0))
            v += (0.16*sin(2*pi*f*h)+0.04*sin(4*pi*f*h))*exp(-13*h)*min(1,h*300)
            let sample=Float(v*(k%16==15 ? 0.6:1))
            samples[0][n]=sample; samples[1][n]=sample
        }
        return buf
    }
}

// Retain the measurement on this exact decoded buffer. No file edits, cache keys,
// per-deck gain accumulation, or additional gain on rendered transition buffers.
private struct TrackLevel {
    let sourceLUFS:Double?
    let gainDB:Double
    static var key:UInt8=0
}

extension AVAudioPCMBuffer {
    private var trackLevel:TrackLevel? {
        objc_getAssociatedObject(self,&TrackLevel.key) as? TrackLevel
    }
    var sourceLUFS:Double? {trackLevel?.sourceLUFS}
    var trackGainDB:Double {trackLevel?.gainDB ?? 0}

    // Integrated stereo BS.1770 loudness. This runs on the decode path before
    // handing PCM to either a player or an offline edit. One gain per track
    // preserves the contrast between verses, breakdowns and drops.
    fileprivate func matchTrackLoudness() throws {
        guard trackLevel==nil else{return}
        guard format==stereo,let channels=floatChannelData,frameLength>0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let n=Int(frameLength),hop=4410
        let left=channels[0],right=channels[1]
        typealias Pair=SIMD2<Double>
        var s1=Pair.zero,s2=Pair.zero,h1=Pair.zero,h2=Pair.zero
        var peak=0.0,energy=[Double]()
        energy.reserveCapacity(n/hop)
        for start in Swift.stride(from:0,to:n,by:hop) {
            var sum=Pair.zero
            let end=min(n,start+hop)
            for i in start..<end {
                let l=Double(left[i]),r=Double(right[i])
                let x=Pair(l,r)
                peak=max(peak,abs(l),abs(r))
                // K-weighting high shelf and RLB high pass, coefficients
                // evaluated at the engine's fixed 44.1 kHz sample rate.
                let y=x*1.5308412300503478+s1
                s1=s2+y*1.6636551132560204-x*2.6509799951547297
                s2=x*1.169079079921587-y*0.7125954280732254
                let z=y+h1
                h1=h2+z*1.989169673629796-y*2
                h2=y-z*0.9891990357870393
                sum += z*z
            }
            let total=sum.x+sum.y
            guard total.isFinite else{throw CocoaError(.fileReadCorruptFile)}
            if end-start==hop {energy.append(total)}
        }
        // 400 ms windows, stepped every 100 ms. Discard blocks below -70 LUFS,
        // then gate again 10 LU below the energy mean of the surviving blocks.
        var blocks=[Double]()
        let floorPower=pow(10,(-70.0+0.691)/10)
        for j in energy.indices where j>=3 {
            let power=(energy[j]+energy[j-1]+energy[j-2]+energy[j-3])/Double(4*hop)
            if power>=floorPower {blocks.append(power)}
        }
        var loudness:Double?
        if !blocks.isEmpty {
            let gate=blocks.reduce(0,+)/Double(blocks.count)*0.1
            var power=0.0,count=0
            for p in blocks where p>=gate {power+=p;count+=1}
            loudness = -0.691+10*log10(power/Double(count))
        }
        // Quiet backgrounds, silence and short one-shots do not need a boost.
        // Preserve sample headroom even when a quiet track contains sharp hits.
        let match=loudness.map{$0 > -50 ? min(10,-16-$0):0} ?? 0
        let gain=min(match,-2-20*log10(max(peak,1e-15)))
        applyLevel(loudness,gain)
    }

    fileprivate func applyLevel(_ loudness:Double?,_ gain:Double) {
        guard trackLevel==nil,let channels=floatChannelData else{return}
        let left=channels[0],right=channels[1],n=Int(frameLength)
        var scalar=Float(pow(10,gain/20))
        if scalar != 1 {
            vDSP_vsmul(left,1,&scalar,left,1,vDSP_Length(n))
            vDSP_vsmul(right,1,&scalar,right,1,vDSP_Length(n))
        }
        let level=TrackLevel(sourceLUFS:loudness,gainDB:gain)
        objc_setAssociatedObject(self,&TrackLevel.key,level,.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

// Keep the transport's rate in one place, including sync and temporary bends.
// Player time already counts consumed input frames, so the transport must not
// multiply that time by the rate again. The inactive processor stays bypassed.
final class DeckTempo {
    private let vinyl=AVAudioUnitVarispeed()
    private let stretch=AVAudioUnitTimePitch()
    private(set) var locked=false
    var shift=0 {didSet {if shift != oldValue {stretch.pitch=Float(shift*100)}}}
    weak var source:StemRack?
    var rate:Float=1 {didSet {if oldValue != rate {applyRate()}}}
    // Keep the temporary phase trim separate from the DJ's tempo fader.
    var phaseTrim:Float=1 {didSet {if phaseTrim != oldValue {applyRate()}}}
    var effectiveRate:Float {rate*phaseTrim}
    var latency:Double {locked ? stretch.auAudioUnit.latency:vinyl.auAudioUnit.latency}
    private func applyRate(){
        source?.setRate(effectiveRate)
        if locked {stretch.rate=effectiveRate}
        else {vinyl.rate=effectiveRate}
    }
    func setLock(_ enabled:Bool) {
        guard enabled != locked else{return}
        if enabled {
            stretch.rate=effectiveRate
            vinyl.bypass=true
            vinyl.rate=1
            stretch.bypass=false
        } else {
            shift=0;vinyl.rate=effectiveRate
            stretch.bypass=true
            stretch.rate=1
            vinyl.bypass=false
        }
        locked=enabled
    }
    func connect(_ engine:AVAudioEngine,from:AVAudioNode,to:AVAudioNode,format:AVAudioFormat) {
        engine.attach(vinyl);engine.attach(stretch)
        engine.connect(from,to:vinyl,format:format)
        engine.connect(vinyl,to:stretch,format:format)
        engine.connect(stretch,to:to,format:format)
        stretch.pitch=0
        stretch.bypass=true
        vinyl.bypass=false
    }
}

final class Deck {
    let scratch=ScratchVoice(),deckBus=AVAudioMixerNode()
    let sources=AVAudioMixerNode(),insert=AVAudioPlayerNode()
    let stems=StemRack()
    var mixLoop:LoopPassage?
    var loopLit:Bool {loopStart != nil || (mixLoop.map{mach_absolute_time()>=$0.host} ?? false)}
    let speed=DeckTempo(),eq=AVAudioUnitEQ(numberOfBands:4),echo=AVAudioUnitDelay()
    var keyLock:Bool {
        get {speed.locked}
        set {speed.setLock(newValue)}
    }
    var track:Track!, buffer:AVAudioPCMBuffer!, peaks=[Double]()
    var fx=FXSelection()
    var grid=0.0
    var phrases:PhraseMap?
    var alternate:AlternateDrop?
    var manualCue=false
    var edit:Edit?
    var player:AVAudioSourceNode {stems.node}
    var renderPosition:Double {stems.clock.elapsed}
    var printedOrigin:(position:Double,rate:Float,shift:Int,locked:Bool)?
    func schedule(_ e:Edit,_ clip:AVAudioPCMBuffer,host:UInt64) -> Bool {
        guard !running,e.resumeFrame>=0,e.resumeFrame<buffer.frameLength,
              clip.format==stereo,clip.frameLength>0 else{return false}
        let original=(position,speed.rate,speed.shift,keyLock)
        clearSchedule()
        printedOrigin=original
        edit=e
        if e.kind==25 || e.kind==19 {edit?.drumSource=DrumSource.read(clip)}
        if e.kind==PitchArrange.style {edit?.pitchPerformance=PitchPerformance.read(clip)}
        start=Double(e.resumeFrame-Int(clip.frameLength))/rate
        // The source is still silent. Finish alignment now, before the first
        // rendered block, so a stalled UI cannot leave a partial tempo ramp.
        keyLock=e.b.locked;speed.shift=e.b.shift;speed.rate=Float(e.b.speed)
        stems.trim.arm(host,incoming:true,level:Float(volume))
        stems.play(buffer,first:e.resumeFrame,end:Int(buffer.frameLength),lead:clip,at:AVAudioTime(hostTime:host))
        running=true
        return true
    }
    private var paused=false
    private var scheduledStart=0.0
    // The callback may have crossed a hot cue since the last UI tick.
    // clock.elapsed continues counting consumed samples across that jump.
    var start:Double {
        get {stems.cueStart ?? scheduledStart}
        set {scheduledStart=newValue}
    }
    var held=0.0, running=false, cue=0.0,volume=0.85
    var customLoop:Double?
    var loopStart:Double? {didSet {if loopStart==nil {customLoop=nil}}}
    var pads=[Double](), knobs=[0.0,0,0,0],level=0.0
    var duration:Double {Double(buffer.frameLength)/rate}
    var beat:Double {track.bpm>0 ? 60/track.bpm:0.5}
    var loopLength:Double {
        let frames=min(((customLoop ?? (beat*4))*rate).rounded(),Double(buffer.frameLength)-((loopStart ?? 0)*rate).rounded())
        return max(1,frames)/rate
    }
    var position:Double {
        if running {
            let time=renderPosition
            if time<=0 {return held}
            if let e=edit {return time<=0 ? held:e.incoming(at:time)}
            if let s=loopStart {return s+max(0,start-s+time).truncatingRemainder(dividingBy:loopLength)}
            let raw=start+max(0,time)
            if let mixLoop {return min(duration,max(0,mixLoop.read(raw)))}
            return clamp(raw,0,duration)
        }
        return held
    }
    init(_ engine:AVAudioEngine,destination:AVAudioNode?=nil) {
        for node in [eq,echo] as [AVAudioNode] {engine.attach(node)}
        engine.attach(deckBus);engine.attach(scratch.node)
        engine.attach(sources);engine.attach(insert)
        speed.source=stems;stems.connect(engine,to:sources)
        engine.connect(insert,to:sources,format:stereo)
        speed.connect(engine,from:sources,to:deckBus,format:stereo)
        insert.volume=0
        engine.connect(scratch.node,to:deckBus,format:stereo)
        engine.connect(deckBus,to:eq,format:stereo)
        engine.connect(eq,to:echo,format:stereo)
        engine.connect(echo,to:destination ?? engine.mainMixerNode,format:stereo)
        echo.wetDryMix=0; echo.feedback=35
        MixerEQ.setup(eq)
        echo.installTap(onBus:0,bufferSize:1024,format:stereo){[weak self] buf,_ in
            let value=Double(stereoPeak(buf))
            DispatchQueue.main.async {self?.level=value}
        }
    }
    func load(_ t:Track,_ b:AVAudioPCMBuffer,parts:SongParts?=nil,overview:[Double]?=nil,measured:PhraseMap?=nil){
        clearSchedule();stems.load(parts);alternate=nil;manualCue=false;phrases=measured ?? t.analysis?.phrases ?? PhraseMap(b,bpm:t.bpm,grid:grid);speed.rate=1;speed.shift=0;track=t;buffer=b;loopStart=nil
        grid=clamp(grid,0,max(0,duration-1/rate))
        held=t.file==nil ? beat*16:grid;cue=held
        fx=FXSelection();echo.wetDryMix=0;publishFX()
        pads=(0..<4).map { i in
            let target=duration*Double(i)/4
            guard t.bpm>0 else{return target}
            let bar=beat*4
            let aligned=grid+max(0,((target-grid)/bar).rounded())*bar
            return aligned<duration ? aligned:target
        }
        peaks=overview ?? Self.overview(b)
    }
    static func overview(_ b:AVAudioPCMBuffer)->[Double] {
        let x=b.floatChannelData![0],y=b.floatChannelData![1]
        let n=Int(b.frameLength),step=max(1,n/60000)
        var peaks=[Double]()
        peaks.reserveCapacity(n/step+1)
        for j in stride(from:0,to:n,by:step){
            var m:Float=0
            for i in j..<min(j+step,n) {m=max(m,abs(x[i]),abs(y[i]))}
            peaks.append(Double(m))
        }
        return peaks
    }
    func knob(_ i:Int,_ v:Double){
        knobs[i]=clamp(v,-1,1)
        MixerEQ.apply(eq.bands[i],i,knobs[i])
    }
    private func clearSchedule(){
        edit=nil;printedOrigin=nil
        speed.phaseTrim=1
        running=false;paused=false
        stems.stop();insert.stop();insert.volume=0;mixLoop=nil
    }
    func launchLoopReturn(_ e:Edit,signal:LoopSignal,host:UInt64) {
        insert.stop();insert.volume=0
        mixLoop=LoopPassage(from:e.start,point:e.start,period:Double(signal.period)*beat,total:e.beats*beat,host:host)
        insert.scheduleBuffer(signal.left);insert.play(at:AVAudioTime(hostTime:host))
    }
    func launchLoopLead(_ e:Edit,signal:LoopSignal,host:UInt64)->Bool {
        let landing=Int((e.hit*rate).rounded())
        guard landing>=0,landing<buffer.frameLength else{return false}
        clearSchedule()
        start=Double(landing-Int(signal.right.frameLength))/rate;held=signal.startB
        mixLoop=LoopPassage(from:start,point:held,period:Double(signal.period)*beat,total:e.beats*beat,host:host)
        stems.play(buffer,first:landing,end:Int(buffer.frameLength),lead:signal.right,at:AVAudioTime(hostTime:host))
        running=true;return true
    }
    func seek(_ seconds:Double, play:Bool, at when:AVAudioTime?=nil){
        clearSchedule()
        let end=Int(buffer.frameLength)
        let first=min(end-1,Int((clamp(seconds,0,duration)*rate).rounded()))
        held=Double(first)/rate;start=held
        guard play else{return}
        if let s=loopStart {
            let left=max(0,Int((s*rate).rounded()))
            let right=min(end,left+Int((loopLength*rate).rounded()))
            guard left<right else{loopStart=nil;return}
            let begin=(left..<right).contains(first) ? first:left
            held=Double(begin)/rate;start=held
            stems.play(buffer,first:begin,end:right,repeatFrom:left,at:when)
        }else{
            stems.play(buffer,first:first,end:end,at:when,grid:grid,beat:track.bpm>0 ? beat:0)
        }
        running=true
    }
    func toggle(){
        if running {held=position;stems.pause();running=false;paused=true}
        else if paused {stems.resume();running=true;paused=false}
        else {seek(held,play:true)}
    }
    func loop(){
        let p=position
        if loopStart != nil {loopStart=nil;seek(p,play:running);return}
        let bar=4*beat
        // Keep the current beat in progress. At the end, prefer a full final bar.
        let last=floor(max(0,duration-grid-1/rate)/bar)
        let index=min(last,floor(max(0,p-grid)/bar))
        var left=grid+index*bar
        if duration-left<bar-1/rate {left=max(0,duration-bar)}
        loopStart=(left*rate).rounded()/rate
        seek(max(loopStart!,p),play:true)
    }
}

// Estimate a constant beat grid from onset energy in 5 ms windows.
// Leave the track in free timing when the periodic signal is weak.
func beatGrid(_ buffer:AVAudioPCMBuffer)->(Double,Double) {
    let x=buffer.floatChannelData![0],hop=220
    let total=Int(buffer.frameLength)/hop
    let count=min(18000,total)
    let offset=(total-count)/2
    guard count>1600 else{return (0,0)}
    var onset=[Double](repeating:0,count:count)
    var mean=0.0
    for j in 0..<count {
        var energy=0.0
        for k in stride(from:(offset+j)*hop,to:(offset+j+1)*hop,by:4){energy+=abs(Double(x[k]))}
        onset[j]=max(0,energy-mean)
        mean=mean*0.72+energy*0.28
    }
    let power=onset.reduce(0){$0+$1*$1}
    guard power>0.01 else{return (0,0)}
    var scores=[Double](repeating:0,count:620)
    for lag in 65..<620 {
        var sum=0.0
        for j in lag..<count {sum+=onset[j]*onset[j-lag]}
        scores[lag]=sum/power
    }
    let hz=rate/Double(hop)
    var best=0.0,bpm=0.0
    for n in 800...1750 {
        let period=600*hz/Double(n)
        var score=0.0
        for k in 1...4 {
            let lag=period*Double(k),i=Int(lag)
            score+=(scores[i]+(scores[i+1]-scores[i])*(lag-Double(i)))/sqrt(Double(k))
        }
        if score>best {best=score;bpm=Double(n)/10}
    }
    if CommandLine.arguments.contains("--check"){print("period score",best,bpm)}
    guard best>0.78 else{return (0,0)}
    let period=60*hz/bpm
    var phase=[Double](repeating:0,count:100)
    for j in 0..<count {
        let k=Int((Double(j+offset)/period).truncatingRemainder(dividingBy:1)*100)%100
        phase[k]+=onset[j]
    }
    var peak=0.0,slot=0
    for j in 0..<100 {
        var sum=0.0
        for k in -3...3 {sum+=phase[(100+j+k)%100]}
        if sum>peak {peak=sum;slot=j}
    }
    return refinedGrid(buffer,bpm,Double(slot>95 ? 0:slot)*0.6/bpm)
}

// Detect the first sustained loud passage as an optional starting cue.
// Preserve the full file for the overview, platter and first pad.
func entrance(_ b:AVAudioPCMBuffer,_ bpm:Double,_ phase:Double)->Double{
    let n=Int(b.frameLength),hop=Int(rate/2)
    guard n>hop*32 else{return 0}
    let x=b.floatChannelData![0]
    let energy=(0..<(n/hop)).map { j -> Double in
        var sum=0.0
        for k in stride(from:j*hop,to:(j+1)*hop,by:64){sum+=Double(abs(x[k]))}
        return sum
    }
    let cutoff=energy.sorted()[energy.count*4/5]*0.54
    for j in 0..<min(energy.count-10,160) where energy[j]>cutoff {
        if energy[j..<(j+10)].filter({$0>cutoff}).count>=8{
            let t=Double(j)/2
            if t<4{return phase}
            return bpm>0 ? phase+floor((t-phase)*bpm/60)*60/bpm:t
        }
    }
    return phase
}

func stereoPeak(_ buffer:AVAudioPCMBuffer)->Float {
    guard let channels=buffer.floatChannelData,buffer.frameLength>0 else{return 0}
    var peak:Float=0
    for i in 0..<Int(buffer.format.channelCount) {
        var channelPeak:Float=0
        vDSP_maxmgv(channels[i],1,&channelPeak,vDSP_Length(buffer.frameLength))
        peak=max(peak,channelPeak)
    }
    return peak
}
