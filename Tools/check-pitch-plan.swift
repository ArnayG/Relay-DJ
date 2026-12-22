import Foundation

// A small, silent test of the production planner. No app, media framework,
// user preferences, audio files, stem preparation or playback are involved.
// swiftc -j 1 -D PITCH_PLAN_CHECK Native/{LeadSheet,PitchFingering}.swift \
//   Tools/check-pitch-plan.swift -o .build/check-pitch-plan
@main enum CheckPitchPlan {
    struct Failure:Error,CustomStringConvertible {let description:String}
    static var checks=0
    static func check(_ ok:Bool,_ label:String)throws {
        if !ok {throw Failure(description:label)}
        checks+=1
    }
    static func note(_ midi:Double,_ start:Double,_ length:Double=0.19,_ chord:[Double]=[])->LeadNote {
        .init(start:start,end:start+length,midi:midi,level:0.07,confidence:0.97,curve:[0,0,0],chord:chord)
    }
    static func source(_ notes:[LeadNote],a:Double=0,b:Double=0,part:LeadPhrase.Part = .keys)->PitchCues {
        let sheet=LeadSheet(voice:[],keys:notes,bass:notes)
        return PitchCues(sheet,at:5,beat:0.5,part:part,aCents:a,bCents:b)
    }
    static func core()throws {
        let beat=0.46875
        let positions=[0,3,6,9,12,14,16,19,22,25,28,30]
        let keys=positions.map{note($0%16<9 ? 58:61,Double($0)*beat/4,0.16,[66])}
        let backing=LeadSheet(voice:[note(71,0)],keys:keys)
        guard let line=backing.phrase(at:0,beat:beat) else{throw Failure(description:"Missing lower voice")}
        try check(line.notes.map(\.key)==keys.map(\.key) && line.notes.allSatisfy{$0.chord.isEmpty},"Keep only the moving line")
        try check(line.span==8 && line.recurrence==1,"Both bars kept")
        let cues=source([note(58,3,0.32),note(58,4,0.32)])
        guard let score=cues.fit(line,hit:0,beat:beat,ending:16) else{throw Failure(description:"Missing page")}
        try check(score.page == .middle && score.reference==4 && score.ratios[4]==1,"Original pitch pad")
        try check(score.taps.map(\.pad)==[4,4,4,7,7,7,4,4,4,7,7,7],"Fingering")
        for (n,tap) in zip(keys,score.taps) {
            try check(abs((tap.at-8)*beat-n.start)<1e-8 && abs(tap.gate*beat-n.length)<1e-8,"Onset or release moved")
            try check(score.notes[tap.pad]==n.key,"Label differs from sounding note")
        }
        let labels=["F#3","G3","G#3","A3","A#3","B3","C4","C#4"]
        let saved=PitchPerformance(labels:labels,taps:score.taps,sample:"Keys",measured:true,
                                   lead:"riff",span:8,page:score.page.rawValue,cue:score.cue.start)
        let encoder=JSONEncoder(),decoder=JSONDecoder()
        let restored=try decoder.decode(PitchPerformance.self,from:encoder.encode(saved))
        try check(saved.valid && restored==saved && restored.reference==4,"Saved cue, page and timing")
        try check(restored.active(8.1)==4 && restored.active(8.55)==nil && restored.next(8.55)==4,"Pad on, rest, next")
        try check(restored.active(16)==nil && restored.section(at:16,beats:16)=="LANDING","No struck pad at landing")
        try check(restored.section(at:5,beats:16)=="DRUMS" && restored.section(at:9,beats:16)=="PADS","No early hook")
        var legacy=saved
        legacy.cue=nil;legacy.page=nil;legacy.call=4
        let old=try decoder.decode(PitchPerformance.self,from:encoder.encode(legacy))
        try check(old.valid && !old.singleCue && old.section(at:5,beats:16)=="HOOK","Legacy timing preserved")
        var broken=saved
        broken.page="unavailable"
        try check(!broken.valid,"Invalid bank")
        broken=saved;broken.call=4
        try check(!broken.valid,"Early hook on a one-cue plan")
        let manual=PitchCues(captured:58,duration:0.32,part:.keys,shift:0,beat:beat)
        let demo=manual.fit(line,hit:0,beat:beat,ending:8)
        try check(demo?.ratios==score.ratios && demo?.taps.map(\.pad)==score.taps.map(\.pad),"Manual bank matches the prepared page")
        let short=PitchCues(captured:58,duration:0.17,part:.keys,shift:0,beat:beat)
        try check(short.fit(line,hit:0,beat:beat,ending:8)==nil,"No short manual sample")
        let tuned=PitchCues(captured:58,duration:0.32,part:.keys,shift:1,beat:beat)
        let adjusted=tuned.fit(line,hit:0,beat:beat,ending:8)
        try check(adjusted?.page == .up && abs((adjusted?.ratios[5] ?? 0)-exp2(1/12.0))<1e-9,"Manual sampler bypasses B's deck processor")
        let locked=cues.match(backing,at:0.02,beat:beat,bars:4,fixed:true,automatic:false)
        let grid=cues.match(backing,at:0.02,beat:beat,bars:4,fixed:false,automatic:true)
        try check(locked==nil && grid?.hit==0 && grid?.taps==score.taps,"No clipped pickup or change to pinned cue")
        try check(cues.match(backing,at:0,beat:beat,bars:2,fixed:true,automatic:true)?.phrase.span==4,"Two-bar version")
        let bar=Array(keys.prefix(6))
        let returnAt=beat*32
        let chorus=bar.map{note($0.midi,$0.start+returnAt,$0.length,[66])}
        let distant=LeadSheet(voice:[],keys:bar+chorus)
        try check(cues.match(distant,at:0,beat:beat,bars:2,fixed:true,automatic:true)?.taps.count==6,"Hook after eight bars")
        var alternate=chorus
        alternate[5]=note(63,chorus[5].start,0.16,[66])
        let changed=LeadSheet(voice:[],keys:bar+alternate)
        try check(cues.match(changed,at:0,beat:beat,bars:2,fixed:true,automatic:true)==nil,"Different melodic ending")
        let hits=[note(60,2,0.4),note(60,3,0.4)]
        let badSample=PitchCues(LeadSheet(voice:hits,keys:hits),at:4,beat:beat,part:.keys,aCents:0,bCents:0)
        let goodSample=PitchCues(LeadSheet(voice:[note(68,2),note(69,3)],keys:hits),at:4,beat:beat,part:.keys,aCents:0,bCents:0)
        try check(badSample.empty && !goodSample.empty,"Reject a sung attack in the outgoing cue")
        let leak=LeadSheet(voice:keys,keys:keys)
        try check(cues.match(leak,at:0,beat:beat,bars:4,fixed:true,automatic:true)==nil,"Sung melody leaked into keys")
        try check(cues.match(leak,at:0,beat:beat,bars:4,fixed:true,automatic:false) != nil,"Manual riff remains available")
        let singer=LeadSheet(voice:keys.map{note($0.midi+4,$0.start,$0.length)},keys:keys)
        try check(cues.match(singer,at:0,beat:beat,bars:4,fixed:true,automatic:true) != nil,"Different simultaneous singer")
        let weak=LeadSheet(voice:[],keys:[note(58,0,0.3),note(60,0.55,0.3),note(58,1.2,0.31)])
        try check(cues.match(weak,at:0,beat:beat,bars:2,fixed:false,automatic:true)==nil,"No weak riff in automatic suggestions")
        let prior=LeadSheet(voice:[],keys:[note(58,3,0.32),note(58,4,0.32)])
        let seek=PitchCues(prior,at:5,beat:0.5,part:.keys,aCents:0,bCents:0,earliest:4.5)
        try check(seek.empty,"Do not sample sound skipped during a seek")
        let high=keys.map{note(50,$0.start,$0.length,[$0.midi])}
        try check(LeadSheet(voice:[],keys:high).phrase(at:0,beat:beat)?.notes.map(\.key)==keys.map(\.key),"Moving top over stationary root")
        let fragments=keys.flatMap{[note($0.midi,$0.start,0.08,[66]),note($0.midi,$0.start+0.08,0.08,[66])]}
        let together=LeadSheet(voice:[],keys:fragments).phrase(at:0,beat:beat)
        try check(together?.notes.count==12 && abs((together?.notes.first?.length ?? 0)-0.16)<0.001,"False dyad attack")
        let separate=[note(60,0,0.08,[67]),note(60,0.10,0.08,[67])]
        try check(LeadSheet.attacks(separate[...]).count==2,"Real repeated attacks")
        let unrelated=LeadSheet(voice:keys,keys:[])
        try check(unrelated.phrase(at:0,beat:beat)==nil && PitchCues(unrelated,at:2,beat:beat,part:.keys,aCents:0,bCents:0).empty,"Vocal leakage")
        func fit(_ a:Double,_ b:Double,_ pitch:Double=58,_ length:Double=0.4)->PitchFingering? {
            source([note(pitch,3,length)],a:a,b:b).fit(line,hit:0,beat:beat,ending:16)
        }
        let up=fit(-100,100),down=fit(300,-200)
        try check(up?.page == .up && up?.taps.first?.pad==6 && up?.taps.last?.pad==1,"Up page")
        try check(down?.page == .down && down?.reference==3 && down?.taps.first?.pad==6,"Down page")
        try check(abs((up?.ratios[6] ?? 0)-1)<1e-8 && up?.notes[6]==59,"Receiving deck correction")
        try check(fit(0,0,58,0.17)==nil,"Varispeed cannot sustain the long gate")
        try check(fit(0,0,58.44)==nil,"Tuning mismatch")
        try check(source([note(58,0.2,0.5),note(58,6.8,0.3),note(58,7.1,0.4)]).empty,"Future, clipped and stale cues")
        try check(source([note(58,3,0.4,[65])]).empty,"Source chord")
        func testLine(_ pitches:[Int],_ part:LeadPhrase.Part = .keys)->LeadPhrase {
            let notes=pitches.enumerated().map{note(Double($0.element),Double($0.offset)*beat)}
            return LeadPhrase(part:part,notes:notes,span:4,quality:0.93,recurrence:1)
        }
        try check(cues.fit(testLine([58,62,67,62]),hit:0,beat:beat,ending:8)==nil,"No octave folding")
        try check(cues.fit(testLine([57,62,63,58]),hit:0,beat:beat,ending:8)==nil,"No page switching even within seven semitones")
        try check(cues.fit(testLine([70,73,70,73]),hit:0,beat:beat,ending:8)?.register == -12,"Whole phrase transposition")
        let sub=source([note(39,3,0.5)],part:.bass)
        try check(sub.fit(testLine([27,30,27,30],.bass),hit:0,beat:beat,ending:8)==nil,"No octave change on bass")
        try check(sub.fit(testLine([39,42,39,42],.bass),hit:0,beat:beat,ending:8)?.register==0,"BASS when selected")
        try check(cues.fit(testLine([58,61,58,61],.bass),hit:0,beat:beat,ending:8)==nil,"No automatic part change")
        let rest=testLine([58,61,58,61])
        try check(cues.fit(rest,hit:0,beat:beat,ending:8)?.taps.last?.gate ?? 1 < 0.5,"Keep rests")
    }
    // Optional private fixture contains numeric note windows only. Paths,
    // recordings and artist metadata are never required or followed.
    struct Window:Decodable {
        let name:String,start:Double,hit:Double,beat:Double,shift:Double
        let a,b,lowA,lowB:[[Double]]
        func sheet(_ keys:[[Double]],_ bass:[[Double]])throws->LeadSheet {
            func read(_ row:[Double])throws->LeadNote {
                guard (5...7).contains(row.count),row.allSatisfy(\.isFinite),row[1]>row[0],
                      (21...85).contains(row[2]) else{throw Failure(description:"Bad note")}
                return LeadNote(start:row[0],end:row[1],midi:row[2],level:row[3],confidence:row[4],
                                curve:[0,0,0],chord:Array(row.dropFirst(5)))
            }
            return LeadSheet(voice:[],keys:try keys.map(read),bass:try bass.map(read))
        }
    }
    static func main() {
        do {try run()} catch {print(error);exit(1)}
    }
    static func run()throws {
        try core()
        for file in CommandLine.arguments.dropFirst() {
            let windows=try JSONDecoder().decode([Window].self,from:Data(contentsOf:URL(fileURLWithPath:file)))
            for w in windows {
                let a=try w.sheet(w.a,w.lowA),b=try w.sheet(w.b,w.lowB)
                let cues=PitchCues(a,at:w.start,beat:w.beat,part:.keys,aCents:0,bCents:100*w.shift)
                let phrase=b.phrase(at:w.hit,beat:w.beat)
                let fit=cues.match(b,at:w.hit,beat:w.beat,bars:4,fixed:false,automatic:true)
                let label=fit.map{$0.page.rawValue+" "+$0.taps.map{String($0.pad+1)}.joined()+" cue "+String($0.cue.start)+" hit "+String($0.hit)} ?? "skip"
                print(w.name,"•",cues.empty ? "no clean cue":"cue",phrase?.notes.map(\.key) ?? [],label)
            }
        }
        print("Passed \(checks) silent Pitch Play checks")
    }
}
