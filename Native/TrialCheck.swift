import AppKit
import AVFoundation

extension Booth {
    func checkTrials(_ shot:(NSView,String)->Void)throws {
        func require(_ condition:Bool,_ note:String)throws {
            if !condition {throw BuildFailure(note)}
        }
        try require(TrialOutput.current(id:nil,privateOnly:false,playing:false) == .main,"Stopped rehearsal")
        try require(TrialOutput.current(id:nil,privateOnly:false,playing:true) == .choose,"Speaker leak while live")
        try require(TrialOutput.current(id:92,privateOnly:false,playing:true) == .phones(92),"Output not pinned")
        try require(TrialOutput.current(id:nil,privateOnly:true,playing:false) == .choose,"Fallback on cue loss")
        let input=decks.map{$0.buffer!},positions=decks.map{$0.position},controls=decks.map{$0.knobs}
        let levels=decks.map{$0.volume},fader=cross,history=played
        let a=programSide,t=1-a
        let moves=[0,1,2,10,11,12,13,14,15]
        func measure(_ r:TrialClip,_ kind:Int)throws {
            let peak=stereoPeak(r.audio)
            try require(peak.isFinite && peak>0.025 && peak<2.0 && r.audio.frameLength>2048,
                        "Inaudible or excessive trial \(kind) • \(peak)")
            try require(r.at>=0 && r.hit>=0,"Negative start")
        }
        for k in moves {
            style=k
            try autoreleasepool {
                let plan=snapshotForTrial(nil)
                let recording=try plan.render()
                try measure(recording,k)
                if CommandLine.arguments.contains("--trial-files") {
                    try saveTrialCheck(recording.audio,id:"Desk\(k)")
                }
            }
        }
        print("Nine live fader rehearsals rendered")
        let chosen=style
        guard let p=visiblePicks().first else{throw BuildFailure("Need prepared music for the suggestions check")}
        shot(self,"ListenBeforeLoading")
        let point=NSPoint(x:895,y:pickRowRect(0).midY)
        guard let action=hits.last(where:{$0.0.contains(point)}) else{throw BuildFailure("Missing trial key")}
        let version=shortlist.version
        auditionSuggestion(p,version:version+1,row:0,to:t,route:.main)
        try require(!listening && !audition.isPlaying,"A stale trial started")
        decks[a].running=true
        action.1()
        try require(!listening && !audition.isPlaying && trialOutput == .choose,"Stale public click while playing")
        decks[a].running=false
        action.1()
        try require(listening && trials.matches(p) && loading.isEmpty,"Trial key loaded the deck • "+message)
        shot(self,"PreparingSuggestion")
        stopListen()
        try require(!listening && !audition.isPlaying && trials.pick==nil,"Failed to cancel")
        var rendered=0,range=Set<Int>(),times=[Double](),failures=[String]()
        let pages=CommandLine.arguments.contains("--more-trials") ? 4:1
        for page in 0..<pages {
            if page>0 {showPage(1)}
            for (index,row) in picks.enumerated() {
                let start=clock
                do {
                    try autoreleasepool {
                        let example=try snapshotForTrial(row).render()
                        try measure(example,row.style)
                        if page==0,index<4,CommandLine.arguments.contains("--trial-files") {
                            try saveTrialCheck(example.audio,id:"Row\(index+1)")
                        }
                        let cost=Double(clock-start)
                        times.append(cost)
                        print("Entry",page+1,index+1,row.track.title,example.label,
                              String(format:"%.3f s • A %.2f B %.2f",cost,example.at,example.hit))
                        range.insert(row.style);rendered+=1
                    }
                }catch{
                    failures.append(row.track.title+" / "+moveNames[row.style]+" / "+error.localizedDescription)
                }
            }
        }
        for name in failures {print("Failed trial",name)}
        print("Computed",rendered,"trials",range.count,"styles, worst",times.max() ?? -1,"s")
        if CommandLine.arguments.contains("--trial-sound") {
            if pages>1 {for _ in 1..<pages {showPage(-1)}}
            guard let test=visiblePicks().first else{throw BuildFailure("Missing live trial")}
            auditionSuggestion(test,version:shortlist.version,row:0,to:t,route:trialOutput)
            let timeout=clock+20
            while listening,clock<timeout {RunLoop.current.run(until:Date().addingTimeInterval(0.015));tick()}
            try require(trials.matches(test) && audition.isPlaying,"Preview didn't start • "+message)
            shot(self,"TrialPlayback")
            stopListen()
        }
        try require(zip(input,decks).allSatisfy{$0.0 === $0.1.buffer} && loading.isEmpty,"Trial replaced a deck")
        try require(controls==decks.map{$0.knobs} && levels==decks.map{$0.volume} && cross==fader,
                    "Trial touched the mixer")
        try require(positions==decks.map{$0.position} && style==chosen && played==history && !audition.isPlaying,
                    "Trial changed transport, selection or history")
        try require(rendered>0 && failures.isEmpty,"Some displayed rows could not render")
        print("Verified live-output gate, expiry, cancel, no deck, mixer, history or choice changes")
    }
    private func saveTrialCheck(_ buffer:AVAudioPCMBuffer,id:String)throws {
        var format=stereo.settings;format[AVLinearPCMIsNonInterleaved]=false
        let file=try AVAudioFile(forWriting:URL(fileURLWithPath:"Previews/Trial"+id+".wav"),settings:format)
        try file.write(from:buffer)
    }
}

extension Booth {
    func checkAlternateEntries(_ shot:(NSView,String)->Void)throws {
        let eligible=library.compactMap{ t in alternatives.find(t).map{(t,$0)} }
        guard !eligible.isEmpty else{throw BuildFailure("Run the secondary drop audit after preparing the library")}
        let examples=eligible.sorted{($0.0.crates.contains("Hindi + Punjabi") ? 0:1,$0.0.title) <
                                     ($1.0.crates.contains("Hindi + Punjabi") ? 0:1,$1.0.title)}
        var fired=0
        for (number,pair) in examples.enumerated() {
            let (t,pick)=pair,side=number%2,d=decks[side]
            guard let info=t.analysis,!pick.valid(t,bank:"outdated",marker:LandingCue.read(t)),
                  !pick.valid(t,bank:pick.bankStamp,marker:nil),!pick.valid(t.withBPM(t.bpm+1),bank:pick.bankStamp,marker:LandingCue.read(t)) else{
                throw BuildFailure("Accepted a stale alternate")
            }
            let pcm=try t.decode()
            d.grid=info.grid;d.load(t,pcm);manual[side]=ManualState();installCues(side)
            spectra[side]=Spectrum(pcm);d.seek(info.opening,play:false)
            let initial=d.position,master=cross,originalPad=d.pads,originalExtra=manual[side].extra
            let originalMarker=CueLibrary.shared.correctedDrop(t)
            guard d.alternate==pick,let clip=AlternateDrop.excerpt(pcm,at:pick.at,beat:d.beat),
                  Double(clip.frameLength)>d.beat*rate*11.98,stereoPeak(clip)>0.025,
                  AlternateDrop.excerpt(pcm,at:.nan,beat:d.beat)==nil else{throw BuildFailure("Alternate excerpt")}
            guard let menu=cueMenu(at:NSPoint(x:350+700*side,y:100)),
                  let here=menu.items.first(where:{$0.title.hasPrefix("Cue here")}),let action=here.action,
                  menu.items.filter({$0.title.hasPrefix("Hear on main")}).count==2,
                  menu.items.contains(where:{$0.title.contains(pick.reason)}) else{throw BuildFailure("Missing alternate menu • "+t.title)}
            if number==1 {rank();shot(self,"TwoDropChoices")}
            d.running=true
            _=NSApplication.shared.sendAction(action,to:here.target,from:here)
            d.running=false
            guard d.position==initial else{throw BuildFailure("Moved a playing deck")}
            _=NSApplication.shared.sendAction(action,to:here.target,from:here)
            guard !d.running,d.manualCue,abs(d.position-pick.at)<1/rate,
                  d.pads==originalPad,manual[side].extra==originalExtra,master==cross,
                  originalMarker==CueLibrary.shared.correctedDrop(t) else{throw BuildFailure("Temporary cue changed saved pads")}
            fired+=1
            print(t.title,timeString(pick.originalAt),"→",timeString(pick.at),pick.reason)
        }
        print("\(fired) alternates • confirmed markers, valid previews, stopped-only recall, stale versions and all manual pads")
    }
}
