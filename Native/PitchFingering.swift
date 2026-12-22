import Foundation

/// The rows are in physical order, starting at the upper left. Each page
/// contains the exact cue at zero and seven other chromatic pads.
enum PitchPage:String,CaseIterable {
    case middle,up,down
    var steps:[Int] {
        switch self {
        case .middle:return [-4,-3,-2,-1,0,1,2,3]
        case .up:return [4,5,6,7,0,1,2,3]
        case .down:return [-3,-2,-1,0,-7,-6,-5,-4]
        }
    }
}

/// The complete plan is small enough to check using only cached notes. No
/// audio, transposition tables or app state are touched by this search.
struct PitchFingering:Equatable {
    struct Strike:Codable,Equatable {
        let at:Double,pad:Int,gate:Double,velocity:Double
    }
    let cue:LeadNote,phrase:LeadPhrase,page:PitchPage,register:Int
    let taps:[Strike],notes:[Int],ratios:[Double]
    let merit:Double,hit:Double
    var reference:Int {page.steps.firstIndex(of:0)!}

    // 'transpose' is how far the *finished bank* will be shifted by the
    // player's output path. The manual sampler bypasses the deck processor.
    static func fit(_ phrase:LeadPhrase,hit:Double,beat:Double,ending:Double,
                    cue:LeadNote,aShift:Double,bShift:Double,transpose:Double,
                    playbackBeat:Double)->Self? {
        guard (0.2...1.5).contains(beat),(0.1...3).contains(playbackBeat),
              hit.isFinite,ending.isFinite,ending>=Double(phrase.span),
              [4,8].contains(phrase.span),(3...20).contains(phrase.notes.count),
              cue.chord.isEmpty,(21...85).contains(cue.midi),cue.length.isFinite,cue.length>0,
              [aShift,bShift,transpose].allSatisfy({(-12...12).contains($0)}),
              let peak=phrase.notes.map(\.level).max(),peak.isFinite,peak>0 else{return nil}
        let base=cue.midi+aShift,origin=ending-Double(phrase.span)
        var steps=[Int](),events=[Strike](),error=0.0
        var previous=origin
        for note in phrase.notes {
            guard note.chord.isEmpty,(21...85).contains(note.midi),note.start.isFinite,note.end.isFinite,
                  note.level>0,note.start>=hit-0.0001,note.end<=hit+beat*Double(phrase.span)+0.0001 else{return nil}
            let delta=note.midi+bShift-base,step=Int(delta.rounded())
            let off=abs(delta-Double(step))
            guard off<=0.36 else{return nil}
            error+=off
            let start=max(origin,origin+(note.start-hit)/beat)
            let stop=min(ending,origin+(note.end-hit)/beat)
            guard start>=previous-0.00001,stop-start>=0.05 else{return nil}
            previous=stop
            steps.append(step)
            let strength=max(0.4,min(1,pow(note.level/peak,0.39)))
            events.append(.init(at:start,pad:0,gate:stop-start,velocity:strength))
        }
        let mean=error/Double(steps.count)
        guard mean<=0.22,Set(steps).count>1,steps.max()!-steps.min()!<=7 else{return nil}
        // The entire instrumental phrase can move one octave as a unit.
        // A bassline must stay in its original register. Never fold a
        // single note or jump to a different page to rescue a bad fit.
        for register in (phrase.part == .bass ? [0]:[0,-12,12]) {
            let offsets=steps.map{$0+register}
            let low=offsets.min()!,high=offsets.max()!
            let page:PitchPage
            if low >= -4 && high<=3 {page = .middle}
            else if low>=0 && high<=7 {page = .up}
            else if low >= -7 && high<=0 {page = .down}
            else {continue}
            let layout=page.steps
            let ratios=layout.map{exp2((Double($0)+aShift-transpose)/12)}
            guard ratios.allSatisfy({(0.25...4).contains($0)}) else{continue}
            var taps=[Strike]()
            for (offset,event) in zip(offsets,events) {
                guard let pad=layout.firstIndex(of:offset),
                      event.gate*playbackBeat*ratios[pad]<=cue.length else{break}
                taps.append(.init(at:event.at,pad:pad,gate:event.gate,velocity:event.velocity))
            }
            if taps.count != events.count {continue}
            let travel=Double(offsets.reduce(0){$0+abs($1)})/Double(offsets.count)
            let quality=1-0.041*travel-0.6*mean-(register==0 ? 0:0.19)
            return Self(cue:cue,phrase:phrase,page:page,register:register,taps:taps,
                        notes:layout.map{Int(base.rounded())+$0},ratios:ratios,merit:quality,hit:hit)
        }
        return nil
    }
}

/// Candidate sounds come from the same instrumental part heard on A. A
/// vocal, a mixed chord, an isolated transient or a future note cannot win
/// merely by being louder. Preserve the measured attack and clean release.
struct PitchCues {
    private struct Candidate {let note:LeadNote,merit:Double}
    private let choices:[Candidate]
    let part:LeadPhrase.Part,aShift:Double,bShift:Double
    var empty:Bool {choices.isEmpty}
    private var manualBeat:Double?

    init(captured pitch:Double?,duration:Double,part:LeadPhrase.Part,shift:Double,beat:Double) {
        self.part=part;self.aShift=0;self.bShift=shift;manualBeat=beat
        guard let pitch,(21...85).contains(pitch),duration.isFinite,duration>0 else{choices=[];return}
        let note=LeadNote(start:0,end:duration,midi:pitch,level:1,confidence:1,curve:[])
        choices=[Candidate(note:note,merit:1)]
    }

    init(_ sheet:LeadSheet?,at start:Double,beat:Double,part:LeadPhrase.Part,
         aCents:Double,bCents:Double,earliest:Double=0) {
        self.part=part;aShift=aCents/100;bShift=bCents/100
        guard let sheet,(0.2...1.5).contains(beat),start>=0,start.isFinite else{choices=[];return}
        let first=max(earliest,start-8*beat),last=start+4*beat
        let notes=LeadSheet.range(part == .bass ? sheet.bass:sheet.keys,first-0.12,last)
        let peak=notes.map(\.level).max() ?? 0
        var found=[Candidate]()
        for i in notes.indices {
            let n=notes[i]
            guard n.start>=first,n.end<=last,n.chord.isEmpty,(0.12...3).contains(n.length),
                  (part == .bass ? 24...52:40...83).contains(n.midi),
                  n.confidence>=0.82,n.level>=max(0.009,peak*0.33),
                  n.curve.allSatisfy({abs(Int($0))<=7}) else{continue}
            // A vocal bleed in A's harmonic residue would become eight
            // transposed syllables. Reject coincident strong sung attacks,
            // while leaving an unrelated overlapping singer alone.
            if part == .keys {
                let radius=min(0.055,0.11*beat)
                let voices=LeadSheet.range(sheet.voice,n.start-radius,n.start+radius)
                if voices.contains(where:{abs($0.start-n.start)<=radius && abs($0.midi-n.midi)<0.42 &&
                    $0.confidence>=0.82 && $0.level>=n.level*0.80}) {continue}
            }
            let before=i>notes.startIndex ? notes[i-1]:nil
            let gap=n.start-(before?.end ?? first-0.12)
            guard gap>=0.018 || (before?.key != n.key && gap>=0) else{continue}
            let repeated=notes.contains{$0.start != n.start && $0.start>=first && $0.end<=last &&
                $0.chord.isEmpty && abs($0.midi-n.midi)<0.38 && $0.confidence>=0.78 && $0.level>n.level*0.42}
            // A single strike must be especially exposed. A familiar stab
            // heard several times needs less space in front of its attack.
            guard repeated || (gap>=0.038 && n.confidence>=0.9 && n.level>=peak*0.58) else{continue}
            let recent=1-(last-n.end)/(12*beat)
            let score=0.30*n.confidence+0.19*n.level/peak+0.14*recent
                + 0.13*min(1,gap/0.09)+(repeated ? 0.24:0)
            found.append(.init(note:n,merit:score))
        }
        choices=found
    }

    /// Share the timing rule between automatic offers, the final handoff
    /// and manual previews. A pinned cue that cuts off the attack fails.
    func match(_ sheet:LeadSheet,at time:Double,beat:Double,bars:Int,
               fixed:Bool,automatic:Bool)->PitchFingering? {
        guard !empty,[2,4].contains(bars),
              var phrase=sheet.phrase(at:time,beat:beat,limit:bars*2,part:part),
              !automatic || (phrase.recurringHook && !sheet.followsSinger(phrase,beat:beat)) else{return nil}
        let hit=fixed ? time:min(time,phrase.notes[0].start)
        if hit<time {
            guard let early=sheet.phrase(at:hit,beat:beat,limit:bars*2,part:part),
                  early.notes==phrase.notes,(!automatic || early.recurringHook) else{return nil}
            phrase=early
        }
        return fit(phrase,hit:hit,beat:beat,ending:Double(bars*4))
    }

    func fit(_ phrase:LeadPhrase,hit:Double,beat:Double,ending:Double)->PitchFingering? {
        guard phrase.part==part else{return nil}
        var best:PitchFingering?,value=0.0
        for sample in choices {
            guard let fit=PitchFingering.fit(phrase,hit:hit,beat:beat,ending:ending,cue:sample.note,
                aShift:aShift,bShift:bShift,transpose:manualBeat==nil ? bShift:0,playbackBeat:manualBeat ?? beat) else{continue}
            let score=sample.merit*0.52+fit.merit*0.48
            if score>value {best=fit;value=score}
        }
        return best
    }
}

extension LeadPhrase {
    // Automatic suggestions need independent evidence of the hook. A DJ
    // can still point at a specific, playable one-off phrase by hand.
    var recurringHook:Bool {
        recurrence>=0.68 && quality>=0.63 && notes.count<=span*2 &&
        (notes.map(\.key).max() ?? 0)-(notes.map(\.key).min() ?? 0)<=7
    }
}

/// Saved event data shared by the Mac, controller and projector.
struct PitchPerformance:Codable,Equatable {
    typealias Tap=PitchFingering.Strike
    let labels:[String],taps:[Tap],sample:String,measured:Bool
    var lead:String?,span:Int?
    // Absent on older saved performances. Time in beats from the start
    // of the print at which the isolated record answers the outgoing deck.
    var call:Double?
    // Optional so saved routines from earlier releases keep their own
    // printed audio, pad maps and early hook timing.
    var page:String?,cue:Double?
    var reference:Int? {page.flatMap(PitchPage.init(rawValue:))?.steps.firstIndex(of:0)}
    var singleCue:Bool {reference != nil && cue != nil}
    func section(at t:Double,beats:Double)->String {
        if t>=beats {return "LANDING"}
        if t>=beats-Double(span ?? 8) {return "PADS"}
        if let call,t>=call {return "HOOK"}
        return t<4 ? "SAMPLING":"DRUMS"
    }
    var valid:Bool {
        if let call,!(0...12).contains(call) {return false}
        if page != nil || cue != nil {
            guard singleCue,let cue,cue.isFinite,cue>=0,call==nil,measured,
                  span != nil,lead=="riff" || lead=="bass" else{return false}
        }
        return labels.count==8 && labels.allSatisfy{!$0.isEmpty && $0.count<=6} &&
        (span==nil || span==4 || span==8) && (lead==nil || lead=="voice" || lead=="lead" || lead=="riff" || lead=="bass") &&
        zip(taps,taps.dropFirst()).allSatisfy{a,b in a.at<b.at && (span==nil || a.at+a.gate<=b.at+0.0001)} &&
        (3...24).contains(taps.count) && sample.count<=12 &&
        taps.allSatisfy{(0..<8).contains($0.pad) && (0..<16).contains($0.at)
            && (0.05...8.0001).contains($0.gate) && $0.at+$0.gate<=16.0001 && (0...1).contains($0.velocity)}
    }
    func active(_ beat:Double)->Int? {
        taps.last{$0.at<=beat && beat<$0.at+$0.gate}?.pad
    }
    func next(_ beat:Double)->Int? {
        taps.first{$0.at>beat && $0.at<=beat+0.95}?.pad
    }
}
