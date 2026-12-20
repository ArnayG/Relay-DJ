import AVFoundation

/// Heuristic 4/4 landmarks, in the original track's timebase. A change in
/// arrangement is evidence for a section boundary, not proof of a chorus.
struct PhraseMap:Codable {
    private struct Feature:Codable {
        var level = 0.0
        var bass = 0.0
        var brightness = 0.0
        var attack = 0.0
    }
    private struct Mark:Codable {
        let at: Double
        let exit: Double
        let arrival: Double
    }

    private var beat = 0.0
    private var origin=0.0
    private var profile=[Feature]()
    private var marks: [Mark] = []
    private var prepared:[Boundary]?
    private(set) var changes:[MusicStructure.Change]?
    private(set) var confidence:Double?
    private(set) var pulseAgreement:Double?
    private(set) var pulses:[Double]?
    private(set) var barPulses:[Double]?

    init(_ b: AVAudioPCMBuffer, bpm: Double, grid: Double) {
        let sr = b.format.sampleRate
        guard (40...240).contains(bpm), grid.isFinite, grid >= 0,
              !b.format.isInterleaved, let data = b.floatChannelData, sr >= 8000 else { return }
        let period = 60 / bpm
        let duration = Double(b.frameLength) / sr
        guard duration - grid >= 16 * period else { return }
        beat = period
        let n = Int((duration - grid) / period)
        let l = data[0], r = data[b.format.channelCount > 1 ? 1 : 0]
        let step = max(1, Int(sr / 8000))
        let roll=1-exp(-2*pi*155*Double(step)/sr)
        var lp=0.0,sub=0.0

        // Subsample short stereo pairs. Local differences estimate brightness,
        // while attack compares the initial transient to the rest of each beat.
        var features = [Feature]()
        features.reserveCapacity(n)
        for i in 0..<n {
            let first = Int((grid + Double(i) * period) * sr)
            let end = min(Int(b.frameLength), Int((grid + Double(i+1) * period) * sr))
            let attackEnd = first + (end-first)/5
            var power = 0.0, high = 0.0, front = 0.0,bass=0.0
            var j = first + 1
            while j < end {
                let energy = Double(l[j]*l[j] + r[j]*r[j])
                let dl = l[j] - l[j-1], dr = r[j] - r[j-1]
                power += energy
                lp+=roll*(Double(l[j]+r[j])*0.5-lp)
                sub+=roll*(lp-sub);bass+=sub*sub
                high += Double(dl*dl + dr*dr)
                if j < attackEnd { front += energy }
                j += step
            }
            let level = sqrt(power * Double(step) / Double(2*(end-first)))
            guard level.isFinite, high.isFinite else { return }
            let brightness = sqrt(high / max(1e-9, power))
            let attack = min(1, max(0, 3*(front/max(power,1e-9) - 0.16)))
            features.append(Feature(level:level,bass:sqrt(bass*Double(step)/Double(end-first)),brightness:brightness,attack:attack))
        }

        origin=grid
        let reference = features.map(\.level).sorted()[n*4/5]
        guard reference > 0.0001 else { return }
        let bassReference=max(0.015,features.map(\.bass).sorted()[n*4/5])
        for i in features.indices {
            features[i].bass=min(1.8,features[i].bass/bassReference)
            features[i].level = min(1.6, features[i].level / reference)
        }
        profile=features
        func mean(_ range: Range<Int>) -> Feature {
            var summary = Feature()
            for i in range {
                summary.level += features[i].level
                summary.brightness += features[i].brightness
                summary.attack += features[i].attack
            }
            let count = Double(range.count)
            return Feature(level:summary.level/count, brightness:summary.brightness/count,
                           attack:summary.attack/count)
        }
        var novelty = [Double](repeating:0, count:n)
        var salience = novelty
        for i in 4..<(n-3) {
            let width = i >= 8 && n-i >= 8 ? 8 : 4
            let a = mean((i-width)..<i), z = mean(i..<(i+width))
            let contrast = abs(a.level-z.level) + 0.8*abs(a.brightness-z.brightness)
            novelty[i] = min(1, contrast + 0.25*abs(a.attack-z.attack))
            let accent = max(0, features[i].level - features[i-1].level)
            salience[i] = novelty[i] + min(0.5,accent)*0.55 + features[i].attack*0.12
        }
        // Estimate bar phase from local recurring accents. Don't assume the
        // onset detector's first beat is beat one, especially after an intro.
        for i in 4..<(n-3) {
            var votes = [Double](repeating:0, count:4)
            let lower = max(4, i-32), upper = min(n-4, i+32)
            for j in lower...upper { votes[j%4] += salience[j] }
            let bar = votes[i%4] >= (votes.max() ?? 0)*0.94
            let nearbyPeak = salience[i] >= max(salience[i-1],salience[i+1])
            guard nearbyPeak, bar || novelty[i] > 0.22 else { continue }
            let before = mean((i-4)..<i).level, after = mean(i..<(i+4)).level
            let jump = after-before
            let downbeat = (bar ? 0.06:0) + 0.3*features[i].attack
            let change = novelty[i] + downbeat + max(0,features[i].level-features[i-1].level)*0.3
            guard change > 0.15 else { continue }
            let exit = before > 0.22 ? change + max(0,-jump)*0.55 : 0
            let arrival = after > 0.58 && features[i].level > 0.34
                ? change + max(0,jump)*0.6 + after*0.14 : 0
            if bar && (exit > 0 || arrival > 0) {
                marks.append(Mark(at:grid+Double(i)*period,exit:exit,arrival:arrival))
            }
        }
    }

    // Reward a compact, accented two-beat fragment and avoid repeating
    // silence or catching a kick at the very end of the loop.
    func loopAnchor(after:Double,within:Double)->Double? {
        guard beat>0,profile.count>8 else{return nil}
        var best=0.0,position:Double?
        let start=max(0,Int(ceil((after-origin)/beat)))
        for i in stride(from:start,to:min(profile.count-2,start+Int(within/beat)),by:1){
            let f=profile[i],g=profile[i+1]
            let score=min(f.level,g.level)*0.6+f.attack+0.2*g.attack+0.2*f.brightness+(i%4==0 ? 0.22:0)
            if min(f.level,g.level)>0.25 && score>best {best=score;position=origin+Double(i)*beat}
        }
        return position
    }
    func bass(at seconds:Double,beats:Int=4)->Double {
        guard beat>0,!profile.isEmpty,beats>0 else{return 0}
        let i=max(0,Int(((seconds-origin)/beat).rounded()))
        guard i<profile.count else{return 0}
        let slice=profile[i..<min(profile.count,i+beats)]
        return slice.reduce(0){$0+$1.bass}/Double(slice.count)
    }
    func density(at seconds:Double,beats:Int=4)->Double {
        guard beat>0,!profile.isEmpty else{return 0}
        let i=max(0,Int(((seconds-origin)/beat).rounded()))
        guard i<profile.count else{return 0}
        let slice=profile[i..<min(profile.count,i+beats)]
        return slice.reduce(0){$0+$1.level}/Double(slice.count)
    }

    /// Keep exits in the user's scheduling window. Prefer an energy release.
    func exit(after: Double, within: Double) -> Double? {
        guard after.isFinite, within.isFinite, within >= 0 else { return nil }
        var best = 0.0, result: Double?
        for mark in marks where mark.at >= after && mark.at <= after+within {
            let score = mark.exit / (1 + (mark.at-after) / max(1,within)*0.35)
            if score > best { best=score; result=mark.at }
        }
        return result
    }

    /// Returns the arrival, not the start of the lead-in. The caller may
    /// subtract leadBeats * beat. Reject distant sections and short lead-ins.
    func entry(near: Double, leadBeats: Int) -> Double? {
        guard near.isFinite, leadBeats >= 0 else { return nil }
        let lead = Double(leadBeats)*beat
        var best = 0.0, result: Double?
        for mark in marks where mark.at >= lead && abs(mark.at-near) <= 24 {
            let before=density(at:mark.at-lead,beats:max(2,leadBeats))
            let body=density(at:mark.at,beats:8)
            if leadBeats>0 && before<0.24 {continue}
            let score = (mark.arrival+body*0.42+min(0.7,before)*0.34)/(1+abs(mark.at-near)/24)
            if score > best { best=score; result=mark.at }
        }
        return result
    }
}

// Candidate boundaries are scored at the moment the bass changes hands.
// A recurring accent is a better guide to bar one than the decoder's start.
extension PhraseMap {
    struct Boundary:Codable {
        let at:Double,weight:Double,rise:Double
    }
    mutating func incorporate(_ fit:MusicStructure) {
        changes=fit.points;confidence=fit.confidence;pulseAgreement=fit.agreement
        pulses=fit.beats;barPulses=fit.downbeats
        guard beat>0 else{return}
        for change in fit.points where change.strength>0.37 {
            let t=change.at,strength=change.strength*(0.6+0.4*fit.agreement)
            let body=density(at:t,beats:8)
            let release=strength*max(0.0,0.60-change.rise)
            let arrival=body>0.50 ? strength*(0.75+max(0,change.rise)):0
            marks.append(Mark(at:t,exit:release,arrival:arrival))
        }
        marks.sort{$0.at<$1.at}
        prepared=computeBoundaries()
    }
    func boundaries(from:Double,through:Double)->[Boundary] {
        guard through>=from else{return []}
        let list=prepared ?? computeBoundaries()
        var lo=0,hi=list.count
        while lo<hi {
            let mid=(lo+hi)/2
            if list[mid].at<from {lo=mid+1}else{hi=mid}
        }
        var result=[Boundary]()
        while lo<list.count,list[lo].at<=through {result.append(list[lo]);lo+=1}
        return result
    }
    private func computeBoundaries()->[Boundary] {
        guard beat>0,profile.count>=32 else{return []}
        let n=profile.count
        var energy=[Double](repeating:0,count:n+1),air=energy,punch=energy
        for i in 0..<n {
            energy[i+1]=energy[i]+profile[i].level
            air[i+1]=air[i]+profile[i].brightness
            punch[i+1]=punch[i]+profile[i].attack
        }
        var scores=[Double](repeating:0,count:n),votes=[Double](repeating:0,count:16)
        for i in 8..<(n-7) {
            let window=min(16,i,n-i)
            func contrast(_ samples:[Double])->Double {
                abs(samples[i+window]+samples[i-window]-2*samples[i])/Double(window)
            }
            let jump=max(0,profile[i].level-profile[i-1].level)
            scores[i]=contrast(energy)+0.7*contrast(air)+0.5*contrast(punch)+0.38*jump+0.13*profile[i].attack
            votes[i%16]+=scores[i]*scores[i]
        }
        let maxVote=max(0.001,votes.max() ?? 0)
        let phase=votes.firstIndex(of:maxVote) ?? 0
        let trust=(confidence ?? 0)>=0.47 && (pulseAgreement ?? 0)>=0.60
        var structure=[Int:MusicStructure.Change]()
        for p in changes ?? [] {structure[Int(((p.at-origin)/beat).rounded())]=p}
        var list=[Boundary]()
        for i in 8..<(n-7) {
            let at=origin+Double(i)*beat
            let strong=scores[i]>0.24 && scores[i]>=max(scores[i-1],scores[i+1])
            let down=trust ? i%4==0:i%4==phase%4
            let p=structure[i]
            guard down || p != nil || (strong && !trust) else{continue}
            let rise=(energy[i+8]+energy[i-8]-2*energy[i])/8
            let base=scores[i]+0.25*votes[i%16]/maxVote+(down ? 0.1:0)
            let weight=base+(p?.strength ?? 0)*(0.48+0.38*(pulseAgreement ?? 0))
            list.append(Boundary(at:at,weight:weight,rise:p.map{0.7*rise+0.3*$0.rise} ?? rise))
        }
        return list
    }
}

extension PhraseMap {
    // Check this particular overlap against measured pulse times. An overall
    // BPM fit can conceal a drifting live drummer, or a late edit in the file.
    func timingTrust(at pivot:Double,half:Int)->Double {
        guard beat>0,let ticks=pulses else{return 0.78}
        guard half>0,!ticks.isEmpty,pivot.isFinite else{return 0}
        let from=pivot-Double(half)*beat,to=pivot+Double(half)*beat
        var l=0,r=ticks.count
        while l<r {
            let mid=(l+r)/2
            if ticks[mid]<from-0.06 {l=mid+1}else{r=mid}
        }
        var hit=0.0,n=0.0,before=0.0,after=0.0,nb=0.0,na=0.0
        var early=0,late=0,evenAfter=0,lastSlot=Int.min,contradictions=0
        var onPivot=false
        while l<ticks.count,ticks[l]<=to+0.06 {
            let t=ticks[l],slot=((t-pivot)/beat).rounded()
            let res=t-pivot-slot*beat
            l+=1
            // A half-time external grid may have a measured pulse halfway
            // between every pair of main beats.
            if abs(res)>beat*0.41 && (pulseAgreement ?? 0)>0.8 {continue}
            let weight=clamp((0.078-abs(res))/0.050)
            hit+=weight;n+=1
            // Count distinct beat positions. Double triggers and a single
            // accented downbeat cannot establish tempo across the blend.
            if abs(res)<=0.055 {
                if Int(slot) != lastSlot {
                    lastSlot=Int(slot)
                    if slot<0 {early+=1}
                    else if slot>0 {
                        late+=1
                        if lastSlot.isMultiple(of:2) {evenAfter+=1}
                    }
                    else {onPivot=true}
                }
            } else if slot<0 {contradictions+=1}
            guard abs(res)<beat*0.25 else{continue}
            if slot<0 {before+=res;nb+=1}else if slot>0 {after+=res;na+=1}
        }
        // Never borrow confidence from another section to clear the 0.44
        // short-blend threshold. Account for windows clipped by file edges.
        let span=Double(half)
        let left=clamp(floor((pivot+0.06)/beat),0,span)
        let end=origin+Double(profile.count)*beat
        let right=profile.isEmpty ? span:clamp(floor((end-pivot)/beat),0,span)
        let weak=min(0.40,pulseAgreement ?? 0.40)
        guard n>0,Double(early+late)>=span*0.60 else{return weak}
        let drift=nb>0 && na>0 ? abs(before/nb-after/na):0
        let score=clamp(hit/n-0.38*clamp((drift-0.018)/0.046))
        guard Double(late)>=right*0.35 else{return weak}
        if Double(early)<left*0.35 {
            // A quiet breakdown can lead directly to a well-timed drop.
            // Require a pulse on the landing itself and a sustained return,
            // without accepting a conflicting rhythm in the lead-in.
            let halfTime=half>=8 && evenAfter==half/2 && (pulseAgreement ?? 0)>0.8 && score>0.8
            guard onPivot,contradictions<=1,Double(late)>=span*0.75 || halfTime else{return weak}
            return min(score,half<=16 ? 0.69:0.60)
        }
        return score
    }
}
