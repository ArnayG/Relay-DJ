import AppKit
import AVFoundation

extension Booth {
    // Optional local listening-set annotations contain identifiers and time
    // ranges only. Never depend on the private collection in a fresh checkout.
    func checkPhrasing(_ shot:(NSView,String)->Void)throws{
        struct Fixture:Decodable {
            let key,title:String,position,earliestEnd:Double,windows:[[Double]]
        }
        let entries=decodeLocal([Fixture].self,at:dataRoot.appendingPathComponent("phrase-audit/tests.json")) ?? []
        refreshWords()
        var made=0,clean=0,early=0,prior=0,strong=0,roman=0
        let original=romanScript
        useRomanScript(true)
        for (index,reading) in romanWords {
            guard let base=transcripts[index],let rows=displayLines(index),
                  base.count==reading.count,rows.flatMap(\.words).map(\.word)==reading.map(\.word),
                  zip(base,reading).allSatisfy({$0.start==$1.start && $0.end==$1.end && $0.line==$1.line}) else{
                throw BuildFailure("Romanization changed a cue")
            }
            roman+=1
        }
        useRomanScript(false)
        for (index,_) in romanWords {precondition(displayWords(index)?.map(\.word)==transcripts[index]?.map(\.word))}
        useRomanScript(original)
        let files=Dictionary(library.compactMap{t in t.file.map{(TrackAnalysis.hash($0.path),t)}},uniquingKeysWith:{x,_ in x})
        for f in entries {
            guard let t=files[f.key],let info=t.analysis else{continue}
            try autoreleasepool {
                var a=SongSide(try t.decode(),t.bpm,info.grid,f.position,info.phrases)
                a.stem=t.stem;a.bassMap=t.bassMap
                let guide=VocalPhrases(a,transcripts[t.index] ?? [])
                var count=0,cut=0
                for style in moveNames.indices where style != 9 {
                    let span=renderedMove(style) ? Double(editBars(style)*4):DeskMotion.length(style,pulse:a.beat)/a.beat
                    let offset=EnvelopeTiming.voiceOut(style,beats:span)*a.beat
                    let quant=[1,2].contains(style) ? a.beat:4*a.beat
                    let lead=renderedMove(style) ? 0.72:0.10
                    let start=a.grid+ceil((f.position+lead-a.grid)/quant)*quant
                    let end=min(a.length-span*a.beat-0.06,f.position+max(14,26*a.beat))
                    if end<=f.position+lead {continue}
                    let at=guide.release(proposed:start,starts:(f.position+lead)...end,after:offset,playingFrom:f.position)+offset
                    if at<f.earliestEnd {early+=1;cut+=1}
                    if start+offset<f.earliestEnd {prior+=1}
                    made+=1
                    if f.windows.contains(where:{$0.count==2 && $0[0]<=at && at<=$0[1]}) {clean+=1;count+=1}
                    if guide.seam(at).midLine {strong+=1}
                }
                print("Window",f.title,"in",count,"early",cut)
            }
        }
        print("Roman",roman,"tracks. Timing probes",made,"preferred window",clean,"early",early,"grid only",prior,"line cuts",strong)
        if !entries.isEmpty && (made<400 || early*2>prior) {throw BuildFailure("Insufficient vocal protection")}
        // Simulate a clock advancing while a page is held. These probes
        // advance source time only, without an audio player or speaker.
        try checkPickClock(shot)
    }
}


extension Booth {
    func checkPickClock(_ shot:(NSView,String)->Void)throws {
        let source=decks[0],start=source.held
        defer {source.running=false;source.held=start;pickWorker.invalidate()}
        played=[];recentMoves=[];cross=0;source.running=true
        shortlist.reset(clearHistory:true);pickWorker.invalidate();rank()
        let first=picks.compactMap(\.cue)
        guard first.count>5 else{throw BuildFailure("Future cues missing")}
        shot(self,"FuturePicks")
        var elapsed=0,retained=0,expired=0
        for sec in 1...62 {
            let prior=picks
            source.held=start+Double(sec)
            rank()
            for (slot,pick) in prior.enumerated() {
                guard let cue=pick.cue else{continue}
                if cue.at>source.position {
                    guard picks.indices.contains(slot),picks[slot].cue==cue else{throw BuildFailure("Moved a usable cue")}
                    retained+=1
                } else {expired+=1}
            }
            if picks.contains(where:{!$0.available(at:source.position,beat:source.beat)}) {throw BuildFailure("Stale clock")}
            elapsed+=1
        }
        print("Queued suggestions •",elapsed,"seconds",retained,"retained",expired,"expired",first.count,"initial")
    }
}
