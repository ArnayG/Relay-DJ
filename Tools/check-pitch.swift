// Offline DSP checks. No AVAudioEngine, player, source node or device.
// Focused run, independent of the booth and the user's analysis cache:
// d=$(mktemp -d)
// sed '/^struct DeckMatch/,$d' Native/Harmonic.swift > "$d/NoteKey.swift"
// swiftc -D PITCH_CHECK -j 1 -module-cache-path "$d/modules" "$d/NoteKey.swift" Native/Pitch{Play,Guide}.swift Tools/check-pitch.swift -o "$d/test"
// "$d/test"
import AVFoundation
#if PITCH_CHECK
let rate=44100.0
let stereo=AVAudioFormat(standardFormatWithSampleRate:rate,channels:2)!
struct BassMap {
    let pitches:[Double],beat:Double
    func sample(_ time:Double)->(confidence:Double,bass:Double,pitch:Double) {
        (0.85,0.82,pitches[Int(time/beat)%pitches.count])
    }
}
#endif

@main struct PitchCheck {
    static func tone(_ notes:[Double],seconds:Double)->AVAudioPCMBuffer {
        let per=Int((seconds*rate).rounded())
        let count=per*notes.count
        let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count))!
        pcm.frameLength=pcm.frameCapacity
        let channels=pcm.floatChannelData!
        for i in 0..<count {
            let t=Double(i%per)/rate
            let x=Float(0.30*sin(2*Double.pi*notes[i/per]*t+0.75))
            channels[0][i]=x;channels[1][i]=x*0.7
        }
        return pcm
    }

    static func frequency(_ sample:PitchBank.View)->Double {
        var times=[Double]()
        for i in 220..<(sample.length-542) {
            let a=sample.data[i-1].x,b=sample.data[i].x
            if a<=0 && b>0 {times.append(Double(i-1)+Double(-a/(b-a)))}
        }
        precondition(times.count>=4)
        return Double(times.count-1)*rate/(times.last!-times.first!)
    }

    static func main() {
        for frequency in [45.0,55,82.41,110,220,440,554,660,880] {
            let sample=tone([frequency],seconds:0.15)
            let pitch=PitchDSP.note(sample,first:0,count:Int(sample.frameLength))!
            precondition(abs(pitch-(69+12*log2(frequency/440)))<0.001)
        }
        let clip=tone([222.5],seconds:0.25)
        let n=Int(clip.frameLength)
        let pitch=PitchDSP.note(clip,first:0,count:n)!
        precondition(abs(pitch-(69+12*log2(222.5/440)))<0.02)
        let minor=PitchScale(pitch,key:"Am~",shift:0.26)
        precondition(minor.notes.map{$0%12}==[9,11,0,2,4,5,7,9])
        let bank=PitchDSP.make(clip,first:0,count:n,scale:minor)!
        var maxError=0.0
        for i in 0..<8 {
            let view=bank.table[i]
            let heard=69+12*log2(frequency(view)/440)
            maxError=max(maxError,100*abs(heard-Double(minor.notes[i])-0.26))
            precondition(view.data[0] == .zero && view.data[view.length-1] == .zero)
        }
        precondition(maxError<0.10)
        let major=PitchScale(pitch,key:"C",shift:0)
        precondition(major.notes.map{$0%12}==[0,2,4,5,7,9,11,0])
        let unpitched=PitchScale(nil,key:"C",shift:0)
        precondition(unpitched.notes.isEmpty && unpitched.shifts==Array(-3...4))
        let empty=tone([0],seconds:0.25)
        for c in 0...1 {memset(empty.floatChannelData![c],0,n*MemoryLayout<Float>.stride)}
        precondition(!PitchDSP.audible(empty,first:0,count:n))
        precondition(PitchDSP.note(empty,first:0,count:n)==nil)

        let phrase=[220.0,246.942,261.626,329.628]
        let guide=tone([395,395]+phrase+phrase,seconds:0.25)
        let pattern=PitchDSP.motif(guide,bass:nil,at:0.50,beat:0.25,shift:0,scale:minor)
        precondition(pattern==[0,1,2,4])
        let octave=[220.0,261.626,329.628,440.0]
        let climb=tone(octave+octave,seconds:0.25)
        precondition(PitchDSP.motif(climb,bass:nil,at:0,beat:0.25,shift:0,scale:minor)==[0,2,4,7])

        // The drop's melodic pivot is in the middle of an EQ exchange.
        // An echo or loop exits onto the recorded landing itself.
        precondition(PitchLanding.pivot(hit:42,beat:0.5,bars:8,blend:true)==34)
        precondition(PitchLanding.pivot(hit:42,beat:0.5,bars:8,blend:false)==42)
        let locked=PitchLanding(at:1,beat:0.25,key:"Am",speed:1.045,locked:true,shift:1)
        precondition(locked.key=="A#m" && locked.shift==1)
        let linked=PitchLanding(at:1,beat:0.25,key:"Am",speed:exp2(0.4/12),locked:false,shift:2)
        precondition(linked.key=="Am~" && abs(linked.shift-0.4)<0.0001 && !linked.sameSound(as:locked))
        let after=tone(phrase+octave+octave,seconds:0.25)
        let tuned=PitchScale(pitch,key:locked.key,shift:locked.shift)
        let next=PitchDSP.motif(after,bass:nil,at:locked.at,beat:locked.beat,shift:locked.shift,scale:tuned)
        precondition(next==[0,2,4,7] && tuned.labels[0].starts(with:"A#"))
        let eighths=[220.0,246.942,261.626,329.628,293.665,261.626,246.942,220]
        let lively=tone(eighths+eighths,seconds:0.125)
        let fast=PitchDSP.motif(lively,bass:nil,at:0,beat:0.25,shift:0,scale:minor)
        precondition(fast==[0,1,2,4,3,2,1,0])
        let quiet=tone([220,220,220,220]+phrase+phrase,seconds:0.25)
        for c in 0...1 {memset(quiet.floatChannelData![c],0,Int(rate)*MemoryLayout<Float>.stride)}
        precondition(PitchDSP.motif(quiet,bass:nil,at:0,beat:0.25,shift:0,scale:minor).isEmpty)
        precondition(PitchDSP.motif(after,bass:nil,at:2.75,beat:0.25,shift:0,scale:minor).isEmpty)
        precondition(PitchDSP.motif(after,bass:nil,at:0,beat:0.25,shift:0,scale:unpitched).isEmpty)
        #if PITCH_CHECK
        let bass=BassMap(pitches:[45,47,48,52],beat:0.25)
        precondition(PitchDSP.motif(quiet,bass:bass,at:0,beat:0.25,shift:1,scale:tuned)==[0,1,2,4])
        #endif
        precondition(PitchGuide.upcoming(next,phase:-1,repeatLoop:false)==0)
        precondition(PitchGuide.upcoming(next,phase:0,repeatLoop:false)==2)
        precondition(PitchGuide.upcoming(next,phase:3,repeatLoop:false)==nil)
        precondition(PitchGuide.upcoming(next,phase:-5,repeatLoop:true)==0)
        precondition(PitchGuide.upcoming(fast,phase:0.50,repeatLoop:true)==4)
        precondition(PitchGuide.upcoming([],phase:0,repeatLoop:true)==nil)
        for notes in [next,fast] {
            let preview=PitchDSP.demo(bank,pads:notes,beat:0.25)!
            precondition(Int(preview.frameLength)==Int(rate)+PitchBank.attack)
            precondition(preview.floatChannelData![0][Int(preview.frameLength)-1]==0)
            for (i,pad) in notes.enumerated() {
                let at=Int((Double(i)*rate/Double(notes.count)).rounded())+330
                precondition(preview.floatChannelData![0][at]==bank.table[pad].data[330].x)
            }
        }

        // The octave-up pad would fold a 15 kHz component back into the
        // audible range without the rate-dependent resampling filter.
        let high=tone([15000],seconds:0.25)
        let clean=PitchDSP.make(high,first:0,count:n,scale:PitchScale(57,key:"A",shift:0))!
        let up=clean.table[7]
        var alias:Float=0
        for i in 250..<(up.length-550) {alias=max(alias,abs(up.data[i].x))}
        precondition(alias<0.01)

        let voice=PitchVoice()
        var prior:Float=0,jump:Float=0
        func render(_ size:Int) {
            var left=[Float](repeating:.nan,count:size),right=left
            _=voice.fill(&left,&right,size)
            for i in 0..<size {
                precondition(left[i].isFinite && abs(left[i])<0.59)
                precondition(abs(right[i]-0.70*left[i])<0.00001)
                jump=max(jump,abs(left[i]-prior));prior=left[i]
            }
        }
        // Right on sample 137 in an arbitrary device callback, then 512
        // contiguous frames. A late callback must catch up by sample count.
        for offset in [137,-83,849] {
            let timed=PitchVoice()
            let host=mach_absolute_time()+AVAudioTime.hostTime(forSeconds:0.50)
            let distance=AVAudioTime.hostTime(forSeconds:Double(abs(offset))/rate)
            timed.install(bank,at:offset<0 ? host-distance:host+distance)
            var progress=0
            for frames in [512,512,249] {
                var l=[Float](repeating:.nan,count:frames),r=l
                _=timed.fill(&l,&r,frames,host:host+AVAudioTime.hostTime(forSeconds:Double(progress)/rate))
                for j in 0..<frames {
                    let t=progress+j-offset
                    precondition(l[j]==(t<0 ? 0:bank.table[0].data[t].x))
                    precondition(r[j]==(t<0 ? 0:bank.table[0].data[t].y))
                }
                progress+=frames
            }
        }
        voice.install(bank)
        voice.play(0);render(1331)
        for i in 0..<72 {
            voice.play(i%8)
            precondition(voice.lit==i%8)
            render([23,67,93,136,257][i%5])
        }
        voice.play(nil);render(265)
        precondition(prior==0 && voice.lit==nil)
        voice.play(3);render(419);voice.install(nil);render(240)
        precondition(prior==0 && voice.lit==nil)
        voice.install(bank);voice.play(2);render(bank.table[2].length+32)
        precondition(prior==0 && voice.lit==nil && jump<0.10)
        print(String(format:"Pitch pads passed • worst %.2f cents • alias %.5f • max step %.4f",maxError,alias,jump))
    }
}
