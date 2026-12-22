import AVFoundation

/// The preview and the prepared mix read the same eight immutable sample
/// buffers as the pads. Each hit starts from frame zero of a single cue.
extension PitchFingering {
    var labels:[String] {
        notes.map{NoteKey.names[($0%12+12)%12]+String($0/12-1)}
    }

    static func manual(_ target:SongSide,at hit:PitchLanding,source:Double?,duration:Double)->Self? {
        guard target.known,hit.at>=0,hit.at<target.length,
              let line=target.stem?.lead?.phrase(at:hit.at,beat:hit.beat,part:hit.part) else{return nil}
        let cues=PitchCues(captured:source,duration:duration,part:hit.part,shift:hit.shift,beat:hit.outputBeat)
        return cues.fit(line,hit:hit.at,beat:hit.beat,ending:Double(line.span))
    }

    func bank(_ clip:AVAudioPCMBuffer,usedOnly:Bool=false)->PitchBank? {
        PitchDSP.make(clip,first:0,count:Int(clip.frameLength),ratios:ratios,
                      active:usedOnly ? Set(taps.map(\.pad)):nil)
    }

    /// Write exactly one voice at a time on the prepared buffer's clock.
    /// A short release prevents clicks when a finger lifts before the end
    /// of a cue. A too-short cue fails the entire score, never just one hit.
    func place(_ bank:PitchBank,in out:AVAudioPCMBuffer,beat:Double,offset:Int=0,
               target:Double?=nil)->Bool {
        guard (0.10...4).contains(beat),let p=out.floatChannelData else{return false}
        let width=beat*rate
        var gain=1.0
        if let target {
            // One normalization for the whole instrument keeps accents
            // and relative dynamics intact across repeated pad strikes.
            var peak=0.0,power=0.0,frames=0
            for pad in Set(taps.map(\.pad)).sorted() {
                let voice=bank.table[pad]
                for i in 0..<voice.length {
                    let v=voice.data[i]
                    power+=Double((v*v).sum())
                    peak=max(peak,Double(abs(v.x)),Double(abs(v.y)))
                }
                frames+=voice.length
            }
            guard frames>0,peak>0.001,power.isFinite else{return false}
            let rms=sqrt(power/(2*Double(frames)))
            guard rms>0.001 else{return false}
            gain=min(target/rms,0.32/peak,6)
        }
        var last=0
        for tap in taps {
            let voice=bank.table[tap.pad]
            let at=Int((tap.at*width).rounded())-offset
            let stop=Int(((tap.at+tap.gate)*width).rounded())-offset
            let count=stop-at
            guard at>=last,count>0,stop<=Int(out.frameLength),count<=voice.length else{return false}
            let tail=max(1,min(441,count/5))
            let level=Float(tap.velocity*gain)
            for i in 0..<count {
                let u=Float(min(tail,count-1-i))/Float(tail)
                let v=voice.data[i]*(level*u*u*(3-2*u))
                p[0][at+i]=v.x;p[1][at+i]=v.y
            }
            last=stop
        }
        return true
    }

    func audition(_ bank:PitchBank,beat:Double)->AVAudioPCMBuffer? {
        guard (0.1...4).contains(beat) else{return nil}
        let frames=Int((Double(phrase.span)*beat*rate).rounded())
        guard let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(frames)),
              let p=out.floatChannelData else{return nil}
        out.frameLength=out.frameCapacity
        for c in 0...1 {p[c].update(repeating:0,count:frames)}
        return place(bank,in:out,beat:beat) ? out:nil
    }
}
