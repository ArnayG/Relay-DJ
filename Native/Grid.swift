import AVFoundation

/// Refine a coarse tempo without changing its octave. Evaluate timing across the
/// whole song, so tempo errors that barely affect a single beat cannot quietly
/// accumulate into an off-beat phrase near the end of a track.
func refinedGrid(_ buffer:AVAudioPCMBuffer,_ bpm:Double,_ phase:Double,strict:Bool=false)->(Double,Double) {
    let fallback=strict ? (0.0,0.0):(bpm,phase)
    let sr=buffer.format.sampleRate, frames=Int(buffer.frameLength)
    guard (40...240).contains(bpm),sr>=8000,!buffer.format.isInterleaved,
          let data=buffer.floatChannelData else{return fallback}
    let duration=Double(frames)/sr
    guard duration*bpm/60>40 else{return fallback}

    // Emphasize *changes* in bass, broadband and high-frequency energy.
    // Requiring local maxima keeps the periodicity search small even for long tracks.
    let hop=max(1,Int(sr*0.005)), skip=max(1,Int(sr/11025))
    let coeff=1-exp(-2*Double.pi*165*Double(skip)/sr)
    let left=data[0],right=data[buffer.format.channelCount>1 ? 1:0]
    var bass=0.0,meanBass=0.0,meanFull=0.0,meanHi=0.0
    var novelty=[Double](repeating:0,count:frames/hop)
    for i in novelty.indices {
        var low=0.0,full=0.0,hi=0.0
        for j in stride(from:i*hop+1,to:(i+1)*hop,by:skip) {
            let value=0.5*Double(left[j]+right[j])
            bass+=coeff*(value-bass)
            low+=abs(bass);full+=abs(value);hi+=abs(Double(left[j]-left[j-1]))
        }
        let l=max(0,low-meanBass),f=max(0,full-meanFull),h=max(0,hi-meanHi)
        novelty[i]=(0.9*l+f+2.5*h).squareRoot()
        meanBass+=0.28*(low-meanBass);meanFull+=0.28*(full-meanFull);meanHi+=0.28*(hi-meanHi)
    }
    var attacks=[(time:Double,weight:Double)]()
    let average=novelty.reduce(0,+)/Double(novelty.count)
    for j in 3..<(novelty.count-3) where novelty[j]>average*1.6 {
        if novelty[j] != novelty[(j-3)...(j+3)].max() {continue}
        let time=Double(j*hop)/sr
        attacks.append((time,min(novelty[j]*novelty[j],36*average*average)))
    }
    let weight=attacks.reduce(0.0){$0+$1.weight}
    guard weight>1e-10,attacks.count>=40 else{return fallback}

    // Fold the attacks on a circle. The phase kernel is continuous at beat
    // zero and slightly narrower than a hi-hat shuffle.
    let bins=96
    func fit(_ tempo:Double)->(strength:Double,phase:Double) {
        let frequency=tempo*Double(bins)/60
        var histogram=[Double](repeating:0,count:bins)
        for attack in attacks {
            let q=attack.time*frequency
            let index=Int(q)%bins
            let fractional=q-q.rounded(.down)
            histogram[index]+=attack.weight*(1-fractional)
            histogram[(index+1)%bins]+=attack.weight*fractional
        }
        var high=0.0,slot=0
        for i in 0..<bins {
            var score=histogram[i]
            for d in 1...4 {
                score+=(histogram[(i+bins-d)%bins]+histogram[(i+d)%bins])*(1-Double(d)/5)
            }
            if score>high {high=score;slot=i}
        }
        return (high/weight,Double(slot)/Double(bins))
    }
    let steps=min(400,max(20,Int(ceil(duration*bpm/60*0.01/0.04))))
    let step=bpm*0.01/Double(steps)
    var best=fit(bpm),tempo=bpm
    for n in -steps...steps {
        let candidate=bpm+Double(n)*step
        let score=fit(candidate)
        if score.strength>best.strength {best=score;tempo=candidate}
    }
    let center=tempo
    for n in -10...10 {
        let candidate=center+Double(n)*step/10
        guard abs(candidate-bpm)<=bpm*0.01 else{continue}
        let score=fit(candidate)
        if score.strength>best.strength {best=score;tempo=candidate}
    }

    // Uniformly distributed attacks have score 5/96. Require agreement in
    // different parts of the recording, not just one strong loop or fill.
    guard best.strength>0.099 else{return fallback}
    // Avoid detuning a stable integer tempo by a fraction of a millisecond
    // per beat just because one onset rounded to a neighboring bin.
    let integer=tempo.rounded()
    if abs(tempo-integer)*duration/tempo<0.012 && abs(integer-bpm)<=bpm*0.01 {
        let clocked=fit(integer)
        if clocked.strength>=best.strength*0.95 {tempo=integer;best=clocked}
    }
    var energy=[Double](repeating:0,count:4), aligned=energy
    for attack in attacks {
        let part=min(3,Int(4*attack.time/duration))
        let distance=attack.time*tempo/60-best.phase
        energy[part]+=attack.weight
        if abs(distance-distance.rounded())<0.047 {aligned[part]+=attack.weight}
    }
    guard (0..<4).filter({energy[$0]>weight*0.025 && aligned[$0]>energy[$0]*0.132}).count>=3 else{return fallback}
    return (tempo,best.phase*60/tempo)
}
