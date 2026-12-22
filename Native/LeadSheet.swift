import Foundation
#if !PITCH_PLAN_CHECK
import AVFoundation
import Accelerate
import os
#endif

/// The measured part of the incoming record. Times are **source seconds**.
/// No key, scale, musical grid or player rate is applied to the transcription.
struct LeadNote:Equatable {
    let start:Double,end:Double,midi:Double,level:Double,confidence:Double
    let curve:[Int8] // changes relative to the note centre in 5-cent steps
    var chord:[Double]=[] // other simultaneous pitches actually present in the stem
    var length:Double {end-start}
    var key:Int {Int(midi.rounded())}
}

/// For a given onset the pad and the incoming musician share a clock. In
/// particular a 140 ms pickup is never stretched to a whole eighth note.
struct LeadPhrase:Equatable {
    enum Part:String,CaseIterable {
        case keys="riff",bass="bass"
        var title:String {self == .keys ? "Synth / Piano Riff":"Bassline"}
        var detail:String {self == .keys ? "instrumental riff":"bassline"}
        var toggle:String {self == .keys ? "RIFF":"BASS"}
        var missing:String {"No clear "+detail+" here • move the cue or switch Pitch Play"}
        #if !PITCH_PLAN_CHECK
        private static let preference="PitchPlayBacking"
        private static let isolated=CommandLine.arguments.contains { ["--check","--pitch-fixture","--bench"].contains($0) }
        private static let choice=OSAllocatedUnfairLock<Part>(initialState: {
            if isolated {return CommandLine.arguments.contains("--bass-pads") ? .bass:.keys}
            return UserDefaults.standard.string(forKey:preference).flatMap(Part.init(rawValue:)) ?? .keys
        }())
        static var selected:Part {
            get {choice.withLock{$0}}
            set {
                choice.withLock{$0=newValue}
                if !isolated {UserDefaults.standard.set(newValue.rawValue,forKey:preference)}
            }
        }
        #endif
    }
    let part:Part,notes:[LeadNote],span:Int,quality:Double
    // Support from another performance of the same pitches, attacks and rests.
    var recurrence:Double=0
    var description:String {"\(notes.count) hits from the \(part.detail)"}
}

struct LeadSheet {
    // Voice data stays separate from both instrumental parts.
    let voice:[LeadNote],keys:[LeadNote]
    var bass:[LeadNote]=[]
    static func range(_ line:[LeadNote],_ lo:Double,_ hi:Double)->ArraySlice<LeadNote> {
        var a=0,b=line.count
        while a<b {
            let i=(a+b)/2
            if line[i].end<=lo {a=i+1} else {b=i}
        }
        var e=a
        while e<line.count && line[e].start<hi {e+=1}
        return line[a..<e]
    }
    // Some dyads produce two flux peaks as their partials beat against
    // each other. Join only touching fragments of the very same chord.
    // A real gap, a changed interval or a fresh accent stays a new hit.
    static func attacks(_ body:ArraySlice<LeadNote>)->[LeadNote] {
        var out=[LeadNote]()
        for n in body {
            if let p=out.last,!p.chord.isEmpty,p.length<0.125,n.length<0.15,
               abs(p.end-n.start)<0.001,p.key==n.key,p.chord.count==n.chord.count,
               zip(p.chord,n.chord).allSatisfy({abs($0-$1)<0.45}),
               n.level<p.level*1.35,n.level>p.level*0.55 {
                let t=n.length/(n.end-p.start)
                out[out.count-1]=LeadNote(start:p.start,end:n.end,midi:p.midi+(n.midi-p.midi)*t,
                    level:p.level+(n.level-p.level)*t,confidence:min(p.confidence,n.confidence),
                    curve:p.curve,chord:p.chord)
            } else {out.append(n)}
        }
        return out
    }

    // Follow one consistent voice of the chord. Never fill a missing peak
    // from a scale or switch between the bottom and top mid-phrase.
    private static func line(_ notes:[LeadNote],lane:Int)->[LeadNote]? {
        if lane>0 && notes.contains(where:{$0.chord.count<lane}) {return nil}
        return notes.map { n in
            let pitch=lane==0 ? n.midi:n.chord[lane-1]
            return LeadNote(start:n.start,end:n.end,midi:pitch,level:n.level,
                            confidence:n.confidence,curve:n.curve)
        }
    }
    private static func repeated(_ notes:[LeadNote],in line:[LeadNote],at time:Double,
                                 beat:Double,span:Int,lane:Int)->Double {
        let duration=beat*Double(span)
        var score=0.0
        func compare(_ a:[LeadNote],_ b:[LeadNote],_ shift:Double) {
            guard a.count>=3,b.count>=3 else{return}
            var count=0,j=0,firstKey:Int?,changed=false
            var head=false,tail=false,motion=0,matchedMotion=0
            for (index,n) in a.enumerated() {
                let moving=index>0 && a[index-1].key != n.key
                if moving {motion+=1}
                let t=n.start+shift
                while j<b.count && b[j].start<t-0.12*beat {j+=1}
                if j<b.count,abs(b[j].start-t)<0.12*beat,
                   abs(b[j].midi-n.midi)<0.55,abs(b[j].length-n.length)<0.29*beat {
                    if let firstKey {changed = changed || firstKey != n.key} else{firstKey=n.key}
                    if index==0 && j==0 {head=true}
                    if index==a.count-1 && j==b.count-1 {tail=true}
                    if moving,j>0,b[j-1].key==a[index-1].key {matchedMotion+=1}
                    count+=1;j+=1
                }
            }
            // A static pedal shared by two different lines is weak
            // evidence. The moving pitches must recur too.
            guard changed,head,tail,motion>0,matchedMotion*3>=2*motion else{return}
            score=max(score,Double(count)/Double(max(a.count,b.count)))
        }
        if span==8 {
            let split=time+4*beat-0.035
            compare(notes.filter{$0.start<split},notes.filter{$0.start>=split},4*beat)
        }
        if score==1 {return score}
        // A chorus riff can return after a verse instead of looping in
        // the next bar. Probe a bounded set of phrase distances in cached
        // notes. A louder singer or a different ending is not a match.
        for distance in [4,8,16,32,64,128] where distance>=span {
            for sign in [-1.0,1.0] {
                let shift=sign*Double(distance)*beat,first=time+shift-0.035
                guard first >= -0.036,first<(line.last?.end ?? 0) else{continue}
                let region=range(line,first,first+duration)
                guard region.count>=3 else{continue}
                let nearby=attacks(region).filter{$0.start>=first && $0.confidence>0.59}
                if let other=Self.line(nearby,lane:lane) {compare(notes,other,shift)}
                if score==1 {return score}
            }
        }
        return score
    }

    /// A leaking vocal stem sometimes appears in the keyboard notes as
    /// well. Require the pitch *and* attack of most notes to follow a loud
    /// vocal before vetoing an otherwise recurring instrumental hook.
    func followsSinger(_ phrase:LeadPhrase,beat:Double)->Bool {
        guard phrase.part == .keys,!voice.isEmpty,let first=phrase.notes.first,let last=phrase.notes.last else{return false}
        let tolerance=min(0.062,0.12*beat)
        let singer=Self.range(voice,first.start-tolerance,last.end+tolerance)
        guard singer.count>=3 else{return false}
        var count=0,j=singer.startIndex
        for note in phrase.notes {
            while j<singer.endIndex,singer[j].start<note.start-tolerance {j+=1}
            guard j<singer.endIndex else{break}
            let v=singer[j]
            if abs(v.start-note.start)<=tolerance && abs(v.midi-note.midi)<0.42 &&
                v.confidence>=0.80 && v.level>=note.level*0.82 {
                count+=1;j+=1
            }
        }
        return count>=3 && count*4>=phrase.notes.count*3
    }

    func phrase(at time:Double,beat:Double,limit:Int=8,part:LeadPhrase.Part = .keys)->LeadPhrase? {
        guard beat.isFinite,(0.20...1.5).contains(beat),time.isFinite,time>=0 else{return nil}
        let low=part == .bass
        let line=low ? bass:keys
        guard !line.isEmpty else{return nil}
        var best:LeadPhrase?
        for span in [8,4] where span<=limit {
            let duration=Double(span)*beat,end=time+duration
            let window=Self.range(line,time-0.035,end-0.035)
            let attacks=Self.attacks(window).filter{$0.start>=time-0.035}
            guard let strongest=attacks.map(\.level).max(),strongest>(low ? 0.013:0.009) else{continue}
            let body=attacks.filter{$0.level>max(0.0035,strongest*0.16) && $0.confidence>0.59}
            guard (3...20).contains(body.count),let first=body.first,let last=body.last,
                  first.start-time<beat*1.74,last.end-time>duration*0.61,last.end<=end+0.040 else{continue}
            let occupied=body.reduce(0.0){$0+$1.length}
            let voiced=occupied/duration
            let clarity=body.reduce(0.0){$0+$1.confidence*$1.length}/occupied
            let gaps=zip(body,body.dropFirst()).map{$1.start-$0.end}
            let longest=max(first.start-time,end-last.end,gaps.max() ?? 0)
            guard voiced >= (low ? 0.24:0.30),clarity >= (low ? 0.79:0.73),
                  longest<beat*2.12,(gaps.min() ?? 0) >= -0.0001 else{continue}
            for lane in 0...(low ? 0:first.chord.count) {
                guard let notes=Self.line(body,lane:lane) else{continue}
                let values=notes.map(\.key),distinct=Set(values).count
                guard (2...8).contains(distinct),values.max()!-values.min()!<=15 else{continue}
                let moves=zip(values,values.dropFirst()).map{abs($0-$1)}.filter{$0>0}
                let steps=moves.count
                let jumps=moves.filter{$0>7}.count
                let solid=notes.filter{$0.length>=max(0.087,0.18*beat)}
                guard Set(solid.map(\.key)).count>=2,solid.count*4>=notes.count*3 else{continue}
                let repetition=Self.repeated(notes,in:line,at:time,beat:beat,span:span,lane:lane)
                if (steps==1 || steps>=6 && Double(steps)>Double(notes.count)*0.65) && repetition<0.56 {continue}
                // Repetition and a clear contour beat an isolated run of roots.
                let motion=min(1,Double(steps)/3)
                var quality=0.31*clarity+0.14*min(1,voiced/0.66)+0.12*motion
                quality+=0.25*repetition+0.06*min(1,Double(distinct-1)/3)
                quality+=(span==8 ? 0.11:0)-0.043*Double(jumps)-0.035*min(1,longest/beat)
                if quality>(best?.quality ?? 0.49) {
                    best=LeadPhrase(part:part,notes:notes,span:span,quality:min(1,quality),recurrence:repetition)
                }
            }
        }
        return best
    }
}
#if !PITCH_PLAN_CHECK
/// Short-time period estimation on isolated stems. A centred 10 ms clock is
/// deliberately independent of BPM. The RMS gate and repeated-onset pass use
/// much shorter windows than the pitch detector so gaps do not disappear.
enum LeadTracker {
    static let rate=44100.0
    private static let hop=441
    private struct Tick {
        var note=0.0,clarity=0.0,amp=0.0
    }

    static func follow(_ pcm:AVAudioPCMBuffer,origin:Double=0,instrument:Bool=false)->[LeadNote] {
        let count=Int(pcm.frameLength)
        guard pcm.format.sampleRate==rate,pcm.format.channelCount==2,!pcm.format.isInterleaved,
              origin>=0,count>3300,let p=pcm.floatChannelData else{return []}
        let hz=rate/8,n=count/8,lag=70,span=176,total=count/hop
        var signal=[Float](repeating:0,count:n)
        // Average stereo first. A short DC block leaves breathing and
        // separation rumble out of the musical period decision.
        var slow:Float=0
        for i in 0..<n {
            var x:Float=0
            for j in 0..<8 {x+=p[0][8*i+j]+p[1][8*i+j]}
            x *= 0.0625
            slow += 0.074*(x-slow)
            signal[i]=x-slow
        }
        var ticks=[Tick](repeating:Tick(),count:total)
        var distances=[Float](repeating:1,count:lag+1)
        signal.withUnsafeBufferPointer { ptr in
            let s=ptr.baseAddress!
            for i in 0..<total {
                let mid=(i*hop+hop/2)/8
                var amp:Float=0
                vDSP_rmsqv(s+max(0,min(mid-27,n-55)),1,&amp,55)
                guard amp.isFinite,amp>(instrument ? 0.0026:0.0011) else{continue}
                ticks[i].amp=Double(amp)
                let a=s+max(0,min(mid-(span+lag)/2,n-span-lag))
                var accum:Float=0
                for d in 1...lag {
                    var diff:Float=0
                    vDSP_distancesq(a,1,a+d,1,&diff,vDSP_Length(span))
                    accum+=diff
                    distances[d]=accum>1e-10 ? diff*Float(d)/accum:1
                }
                var k=0
                for d in 5..<lag where distances[d]<distances[d-1] && distances[d]<=distances[d+1] {
                    if k==0 || distances[d]<distances[k] {k=d}
                    if distances[d]<0.15 {break}
                }
                guard k>0,distances[k]<(instrument ? 0.25:0.36) else{continue}
                let x=Double(distances[k-1]),y=Double(distances[k]),z=Double(distances[k+1])
                let delta=0.5*(x-z)/max(1e-10,x+z-2*y)
                let note=69+12*log2(hz/((Double(k)+delta)*440))
                guard (instrument ? 43.0...85.0:40.0...82.0).contains(note) else{continue}
                ticks[i].note=note;ticks[i].clarity=1-y
            }
        }
        // Local median removes the isolated octave errors one often gets
        // at a consonant. Silence cannot be bridged by that vote.
        let floor=instrument ? 0.004:0.002
        var clean=ticks
        for i in 2..<(total-2) {
            let a=ticks[i-2],b=ticks[i-1],c=ticks[i],d=ticks[i+1],e=ticks[i+2]
            if c.amp<floor || (b.note==0 && d.note==0) {clean[i].note=0;continue}
            if b.note != 0 && abs(b.note-d.note)<0.56 {
                if c.note==0 || abs(c.note-b.note)>0.65 {
                    clean[i].note=(b.note+d.note)/2
                    clean[i].clarity=min(b.clarity,d.clarity)*0.90
                }
            } else if a.note==0 && b.note==0 && d.note==0 && e.note==0 {clean[i].note=0}
        }
        var notes=[LeadNote]()
        func emit(_ first:Int,_ end:Int) {
            guard end-first>=(instrument ? 9:7) else{return}
            let body=clean[first..<end]
            let valid=body.filter{$0.note>0}
            guard valid.count*5>=body.count*4 else{return}
            let ordered=valid.map(\.note).sorted(),pitch=ordered[ordered.count/2]
            let spread=ordered[ordered.count*4/5]-ordered[ordered.count/5]
            let clarity=valid.reduce(0.0){$0+$1.clarity}/Double(valid.count)
            let power=sqrt(valid.reduce(0.0){$0+$1.amp*$1.amp}/Double(valid.count))
            guard spread<1.18,clarity>(instrument ? 0.755:0.677),power>(instrument ? 0.006:0.003) else{return}
            let reliability=clarity*(1-0.16*min(1,spread))
            var bend=[Int8]()
            let length=end-first
            let steps=min(120,max(3,length/2))
            for j in 0..<steps {
                let i=first+(length-1)*j/(steps-1)
                var sum=0.0,w=0.0
                for k in max(first,i-2)...min(end-1,i+2) where clean[k].note>0 {
                    let u=Double(3-abs(k-i))
                    sum+=u*(clean[k].note-pitch);w+=u
                }
                bend.append(Int8(min(30,max(-30,(20*sum/max(w,1)).rounded()))))
            }
            notes.append(.init(start:origin+Double(first)*0.01,end:origin+Double(end)*0.01,
                               midi:pitch,level:power,confidence:reliability,curve:bend))
        }
        var first=0
        while first<total {
            guard clean[first].note>0 else{first+=1;continue}
            var end=first+1,centre=clean[first].note,peak=clean[first].amp
            while end<total {
                let q=clean[end]
                if q.note==0 {break}
                if abs(q.note-centre)>0.76 {
                    // Confirm a direction for 30 ms before splitting vibrato.
                    let signed=(q.note-centre)>0 ? 1.0 : -1.0
                    if end+2<total && (1...2).allSatisfy({j in
                        let v=clean[end+j].note
                        return v>0 && (v-centre)*signed>0.63
                    }) {break}
                }
                if end-first>=9,end+3<total,clean[end-1].amp<peak*0.27,
                   clean[end-1].amp*2.45<min(clean[end+1].amp,clean[end+2].amp),
                   q.amp>clean[end-1].amp,clean[end+3].note>0 {break}
                if abs(q.note-centre)<0.66 {centre+=(q.note-centre)/Double(min(12,end-first+1))}
                peak=max(q.amp,peak*0.969);end+=1
            }
            emit(first,end)
            first=end
        }
        return notes
    }
}

#endif
