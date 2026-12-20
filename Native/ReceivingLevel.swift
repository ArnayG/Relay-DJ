import AVFoundation

/// Test the mix that will remain after an assisted handoff. The isolated
/// tracks are already in RAM. Sample a few short blocks within each fifth of
/// a second, keeping the work off the audio callback and out of display ticks.
enum ReceivingLevel {
    static func audible(_ dry:AVAudioPCMBuffer,voice:AVAudioPCMBuffer,drums:AVAudioPCMBuffer,
                        bass:AVAudioPCMBuffer,mask:[Double],at time:Double,seconds:Double)->Bool {
        let total=Int(dry.frameLength)
        guard time>=0,time<Double(total)/rate,seconds.isFinite,seconds>0,
              mask.count==4,mask.allSatisfy({$0.isFinite && (0...1).contains($0)}),
              [dry,voice,drums,bass].allSatisfy({$0.frameLength==total && $0.format==stereo}),
              let raw=dry.floatChannelData,let v=voice.floatChannelData,
              let d=drums.floatChannelData,let b=bass.floatChannelData else{return false}
        let other=Float(mask[3]),lead=Float(mask[0])-other
        let kit=Float(mask[1])-other,low=Float(mask[2])-other
        let start=Int(time*rate),end=min(total,start+Int(min(4,seconds)*rate))
        guard end>start else{return false}
        // Match the rack's residual math (including cancellation), checking
        // both channels independently so anti-phase material counts.
        let stride=max(1,(end-start)/2048)
        var sum=0.0,samples=0,body=0
        for frame in Swift.stride(from:start,to:end,by:stride) {
            var peak:Float=0
            for side in 0...1 {
                let sample=raw[side][frame]*other+v[side][frame]*lead+d[side][frame]*kit+b[side][frame]*low
                guard sample.isFinite else{return false}
                peak=max(peak,abs(sample))
            }
            samples+=1;sum+=Double(peak*peak)
            if peak>0.004 {body+=1}
        }
        // A very low separator noise floor or a lone click should never
        // qualify a solo lane as music. Quiet intros keep a generous margin.
        return sum>Double(samples)*0.0032*0.0032 && body>=max(4,samples/100)
    }
}

extension Booth {
    /// A soloed vocal can have several empty bars exactly where the bass
    /// returns. Only guard automatic moves. Never unmute a manual selection.
    @discardableResult
    func checkSelectedPart(_ index:Int,at landing:Double)->Bool {
        let d=decks[index],name=index==0 ? "A":"B"
        guard d.stems.changed,let parts=d.stems.parts else{return true}
        let position:Double,span:Double
        if let loop=d.loopStart {position=loop;span=d.loopLength}
        else {position=max(0,landing-0.15*d.beat);span=clamp(4*d.beat,1.3,3.5)}
        if ReceivingLevel.audible(d.buffer,voice:parts.vocals,drums:parts.drums,bass:parts.bass,
                                  mask:d.stems.values,at:position,seconds:span) {return true}
        let note="Quiet \(name) stems at \(timeString(position)) • cue another phrase or press ALL"
        if performingSet {takeOver();setStatus=note}
        message=note
        return false
    }
}
