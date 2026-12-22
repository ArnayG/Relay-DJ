import Foundation

/// Source time throughout. The seam is the first attenuation or rearrangement
/// of the singer. For a loop that can be many bars before the incoming drop.
struct VocalPhrases {
    let words:[Word],stem:VocalStem?
    let beat:Double,grid:Double,duration:Double
    let map:PhraseMap?
    // Prefix end times let us find a held note underneath later ad-libs.
    // Build once per guide. Each query is logarithmic in the word count.
    private let sungUntil:[Double]
    init(_ side:ScoredSide,_ words:[Word]) {
        self.words=words;stem=side.stem;beat=side.beat;grid=side.grid
        duration=side.length;map=side.map
        var end = -8.0
        sungUntil=words.map { w in
            if w.confidence>=0.38 {end=max(end,w.end)}
            return end
        }
    }
    var available:Bool {!words.isEmpty || (stem?.voicedSeconds ?? 0)>0}
    private func first(_ t:Double)->Int {
        var a=0,b=words.count
        while a<b {
            let m=(a+b)/2
            if words[m].start<t {a=m+1}else{b=m}
        }
        return a
    }
    func active(_ t:Double,_ stop:Double)->Bool {
        guard stop>t else{return false}
        if let stem,stem.voiced(t,stop)>0.08 {return true}
        let i=first(stop)
        return i>0 && sungUntil[i-1]>t
    }
    /// A sharp attack just after the downbeat is a good way to announce
    /// the new record. A sustained note crossing it has lost its attack.
    func canEnter(_ time:Double)->Bool {
        guard !lyricEdge(time).breaksLine else{return false}
        guard let stem else{return true}
        return stem.voiced(time-0.14,time)<=0.65 || stem.voiced(time,time+0.14)<=0.65
    }
    /// Measure an uninterrupted opening in the isolated voice. The text
    /// alone often ends while a vowel or a harmony is still on the record.
    private func silence(_ t:Double)->(Double,Double) {
        guard let stem else{return (8,8)}
        let levels=stem.activity,h=stem.hop
        let j=max(0,min(levels.count,Int(floor(t/h))))
        let span=Int(4/h)+1
        var a=j,b=j
        while a>0,j-a<span,levels[a-1]<0.25 {a-=1}
        while b<levels.count,b-j<span,levels[b]<0.25 {b+=1}
        if b==j && b<levels.count {return (0,0)}
        return (max(0,t-Double(a)*h),max(0,Double(b)*h-t))
    }

    struct Edge {
        let pre,post:Double
        let stop,cut,joined,complete:Bool
        var breaksLine:Bool {cut || joined}
    }
    func lyricEdge(_ t:Double)->Edge {
        let i=first(t),last=i>0 ? words[i-1]:nil,next=i<words.count ? words[i]:nil
        let left=t-(i>0 ? sungUntil[i-1]:-8),right=(next?.start ?? (duration+8))-t
        let cut=left < -0.018
        let stop=last?.word.last.map{".?!।…！？".contains($0)} ?? false
        let authored=last?.line != nil && last?.line==next?.line
        // ASR has no line numbers. A sixteenth-note breath between two
        // confident syllables is rarely a safe place to swap singers.
        let packed=last?.line==nil && next?.line==nil && !stop &&
            (last?.confidence ?? 0)>=0.5 && (next?.confidence ?? 0)>=0.5 &&
            left+right<min(0.32,max(0.16,0.48*beat))
        return Edge(pre:left,post:right,stop:stop,cut:cut,joined:authored || packed,
                    complete:last?.line != nil && !authored)
    }

    struct Seam {
        let quality:Double
        let clear:Bool,section:Bool,midLine:Bool
    }
    func seam(_ t:Double)->Seam {
        if !available {return Seam(quality:0,clear:true,section:true,midLine:false)}
        let edge=lyricEdge(t)
        let left=edge.pre,right=edge.post,stop=edge.stop,cut=edge.cut,joined=edge.joined
        let (a,b)=silence(t)
        let pre=min(a,left),post=min(b,right)
        let open=pre>=0.024 && post>=0.055
        let rest=max(0,pre)+max(0,post)
        let gap=rest>=max(0.78,1.45*beat) && !joined
        let complete=edge.complete
        let across=(stem?.voiced(t-0.08,t+0.09) ?? 0)>0.53
        var q=0.0
        if cut {q-=6}
        if joined {q-=3.2}
        if across {q-=4.2}
        if open {q+=1.2}
        if !joined && !cut {
            if complete {q+=0.78}
            if stop {q+=0.48}
            q+=1.48*min(1,rest/1.5)+min(1,post/0.40)*0.70+min(1,pre/0.18)*0.44
            if gap && open {q+=2.9}
            if rest>=1.65 && open {q+=0.9}
        }
        return Seam(quality:q,clear:open && !joined && !across,section:gap && open && !across,midLine:joined || cut || across)
    }

    /// Do not turn a tiny breath in a verse into a cut. Search for the
    /// earliest complete section, then a full line, then a beat in a rest.
    /// Only the start of an edit can move. Its beat count is unchanged.
    func release(proposed:Double,starts:ClosedRange<Double>,after offset:Double,
                 playingFrom now:Double,near requested:Double?=nil)->Double {
        guard available,beat>0,proposed.isFinite else{return proposed}
        let lower=starts.lowerBound,upper=starts.upperBound
        let center=requested ?? proposed
        let firstVocal=lower+offset
        if requested==nil && starts.contains(proposed) && !seam(proposed+offset).midLine && !active(now-0.18,firstVocal+0.42) && !active(proposed+offset-0.24,proposed+offset+0.32) {return proposed}
        var best=proposed,high = -Double.infinity
        let marks=map?.boundaries(from:lower+offset-beat,through:upper+offset+beat) ?? []
        let measured=map?.barPulses ?? []
        let pressed=active(now-0.18,now+0.35)
        func consider(_ t:Double) {
            guard starts.contains(t) else{return}
            let out=t+offset,s=seam(out)
            let delta=abs(t-center)
            let phrase=marks.first{abs($0.at-out)<beat*0.34}
            let focus=measured.contains{abs($0-out)<beat*0.25}
            let bar=abs((out-grid)/beat/4-((out-grid)/beat/4).rounded())<0.075
            // Prefer a complete line to any interior cut, even when a
            // measured pulse lands in the middle of the outgoing vowel.
            var merit=s.quality-(s.midLine ? 10:0)
            merit+=focus ? 0.86:bar ? 0.55:0
            merit+=min(0.86,(phrase?.weight ?? 0)*0.55)
            if requested==nil {
                merit-=0.16*delta+0.21*max(0,t-lower-10)
                if s.section && pressed {merit+=1.5}
            } else {
                merit-=0.21*delta
            }
            if abs(t-proposed)<0.005 {merit+=0.61}
            if let map,map.density(at:max(0,out-2*beat),beats:2)<0.12 {merit-=2}
            if merit>high {best=t;high=merit}
        }
        consider(proposed)
        let firstBeat=grid+ceil((lower-grid)/beat)*beat
        if firstBeat<=upper {
            for t in stride(from:firstBeat,through:upper,by:beat){consider(t)}
        }
        // Use measured pulses for recordings with tempo drift. Avoid a
        // second phase grid on stable electronic records.
        if let pulses=map?.pulses {
            for pulse in pulses where pulse>=lower && pulse<=upper {
                let t=(pulse-grid)/beat
                if abs(t-t.rounded())>0.09 {consider(pulse)}
            }
        }
        return best
    }
    // Both the deck and Suggested Next use this exact placement. A delay
    // throw, a brake and a drum fill disturb the singer at different beats.
    func place(start:Double,span:Double,offset:Double,now:Double,speed:Double,
               window:ClosedRange<Double>?=nil,paired:Bool=false)->Double {
        let lower=max(now+0.72*speed,(window?.lowerBound ?? 0)-span)
        let upper=min(duration-span-0.08,window.map{$0.upperBound-span} ?? (lower+max(14*speed,26*beat)))
        guard lower<=upper else{return start}
        // A scored overlap is a pair of musical positions. Sliding just one
        // record in pursuit of a longer rest can unpair them.
        if paired && (lower...upper).contains(start) && !seam(start+offset).midLine {return start}
        return release(proposed:start,starts:lower...upper,after:offset,playingFrom:now,near:window==nil ? nil:start)
    }
    func desk(_ kind:Int,from now:Double,speed:Double,proposed:Double,near target:Double?=nil)->Double {
        let span=DeskMotion.length(kind,pulse:beat/speed)*speed
        let offset=beat*EnvelopeTiming.voiceOut(kind,beats:span/beat)
        let lower=max(now+0.10*speed,target.map{$0-8*beat} ?? now)
        let upper=min(duration-span-0.03,target.map{$0+8*beat} ?? (lower+max(14*speed,beat*26)))
        guard lower<upper else{return proposed}
        return release(proposed:proposed,starts:lower...upper,after:offset,playingFrom:now,near:target)
    }

    /// A nice drop is a poor vocal entry if the first audible word is
    /// already halfway through its line. Preserve explicit DJ cue points.
    func opening(_ cue:Double,offset:Double,range:ClosedRange<Double>)->Double {
        let t=cue+offset
        guard available,seam(t).midLine else{return cue}
        var best=cue,score = -Double.infinity
        for step in -8...4 {
            let c=cue+Double(step)*beat
            guard range.contains(c) else{continue}
            let at=c+offset,s=seam(at)
            var value=(s.midLine ? -8.0:0)+min(0.6,s.quality*0.10)
            value-=0.26*Double(abs(step))
            if step%4==0 {value+=0.76}
            if let map {
                value+=map.density(at:at)+map.bass(at:at)*0.46
                if map.density(at:at,beats:2)<0.20 {value-=4}
            }
            if value>score {score=value;best=c}
        }
        return best
    }
}

extension Edit {
    var voiceRelease:Double {start+EnvelopeTiming.voiceOut(self)*a.beat}
    var voiceEntry:Double {hit+EnvelopeTiming.voiceIn(self)*b.beat}
    func phrased(_ left:VocalPhrases,_ right:VocalPhrases,manual:Bool=false,
                 window:ClosedRange<Double>?=nil,saved:[Double]=[],limit:Double?=nil)->Edit {
        // A word match, a named pair, fitted loop, double drop or stem
        // arrangement depends on one exact piece of source audio.
        if splitMove(kind),routine==nil,!manual {
            // Freeze the same singer handoff for the mixer, screens, saved
            // set and preview. Neither backing track nor hot cue moves.
            var copy=self
            copy.singerTurn=StemPhrasing(self,lyrics:(left,right)).voiceTurn
            return copy
        }
        if routine != nil || [9,16,20].contains(kind) || stemMove(kind) || splitMove(kind) || drumSource != nil {return self}
        let span=beats*a.beat
        let revised=left.place(start:start,span:span,offset:voiceRelease-start,now:a.position,
                               speed:a.speed,window:window,paired:liveExchange(kind))
        let first=lead*b.beat,last=b.length-4*b.beat-0.18
        var landing=hit
        if [3,17,23].contains(kind),!manual,!saved.contains(where:{abs($0-voiceEntry)<0.16*b.beat}),
           let gap=BassPickup(a,start:revised,beats:Int(beats)),
           let later=gap.landing(b,hit:hit,beats:Int(beats),voice:right,limit:min(last,limit ?? last)) {
            landing=later
        }else if !manual,first<last,!longOverlap(kind),![19,25,PitchArrange.style].contains(kind) {
            landing=right.opening(hit,offset:voiceEntry-hit,range:first...last)
        }
        if revised==start && landing==hit {return self}
        return Edit(prepared:a,next:b,style:kind,exit:revised+span,hit:landing,bars:bars) ?? self
    }
}
