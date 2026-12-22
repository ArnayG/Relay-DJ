import AppKit
import AVFoundation

struct Caption {
    let words:[Word]
    var start:Double {words[0].start}
    var end:Double {words.reduce(start){max($0,$1.end)}}
    // All surfaces select the line by its first audible word. Keep the
    // outgoing line until the next one actually starts, even in fast rap.
    static func current(_ rows:[Caption],at t:Double,hold:Double=0.26)->(index:Int,end:Double)? {
        guard t.isFinite else{return nil}
        var lo=0,hi=rows.count
        while lo<hi {
            let i=(lo+hi)/2
            if rows[i].start<=t {lo=i+1}else{hi=i}
        }
        guard lo>0 else{return nil}
        let end=min(rows[lo-1].end+hold,lo<rows.count ? rows[lo].start:.infinity)
        return t<end ? (lo-1,end):nil
    }

    // Break on rests, punctuation or the width of a short vocal phrase.
    static func group(_ words:[Word])->[Caption] {
        var result=[Caption](),run=[Word](),length=0,heldUntil=0.0
        for word in words {
            if let last=run.last, last.line != word.line || word.start-heldUntil>0.58 || run.count==7 || length+word.word.count>33 ||
                (run.count>=3 && [".","!","?","।","！","？","…"].contains(String(last.word.suffix(1)))) {
                result.append(Caption(words:run));run=[];length=0;heldUntil=0
            }
            run.append(word);length+=word.word.count+1;heldUntil=max(heldUntil,word.end)
        }
        if !run.isEmpty {result.append(Caption(words:run))}
        return result
    }
}

extension Deck {
    // Only compensate the display. Never move a musical cue to chase latency.
    var heardPosition:Double {
        guard running else{return held}
        let sample=stems.clock
        guard sample.host != 0 else{return held}
        // The audio thread may already have rendered the next hardware block.
        // Compare its timestamp to this paint, then compensate the downstream
        // latency once. Wrap loops only after converting to audible time.
        let now=mach_absolute_time()
        var delta=0.0
        if sample.host != 0 {
            let age=now>=sample.host ? AVAudioTime.seconds(forHostTime:now-sample.host):
                -AVAudioTime.seconds(forHostTime:sample.host-now)
            if abs(age)<0.12 {delta=age}
        }
        let lag=clamp(player.outputPresentationLatency,0,1.5)
        let elapsed=sample.elapsed+(delta-lag)*Double(speed.effectiveRate)
        guard elapsed>0 else{return held}
        if let edit {return edit.incoming(at:elapsed)}
        if let s=loopStart {return s+max(0,start-s+elapsed).truncatingRemainder(dividingBy:loopLength)}
        let raw=start+elapsed
        return clamp(mixLoop?.read(raw) ?? raw,0,duration)
    }
}

extension Booth {
    func displayWords(_ index:Int)->[Word]? {
        if romanScript,let words=romanWords[index] {return words}
        return transcripts[index]
    }
    func displayLines(_ index:Int)->[Caption]? {
        if romanScript,let rows=romanCaptions[index] {return rows}
        return captions[index]
    }
    func projectorLines(_ index:Int)->[Caption]? {
        if allowStageSpeech {return displayLines(index)}
        switch lyricSources[index] {
        case "SYNC","LRC","VDJ":return displayLines(index)
        default:return romanScript ? romanPassages[index] ?? stagePassages[index]:stagePassages[index]
        }
    }
    func addScriptOption(_ menu:NSMenu) {
        let button=menu.addItem(withTitle:"Show lyrics in English letters",action:#selector(toggleScript),keyEquivalent:"")
        button.target=self;button.state=romanScript ? .on:.off
        button.toolTip="Pronunciation only. Keep original words and timing on both decks and the projector."
    }
    @objc func toggleScript() {useRomanScript(!romanScript)}
    func useRomanScript(_ on:Bool) {
        romanScript=on
        if !CommandLine.arguments.contains("--check") {UserDefaults.standard.set(on,forKey:"booth.romanScript")}
        message=on ? "Lyrics • English letters":"Lyrics • Original script"
        needsDisplay=true;projector?.needsDisplay=true
    }

    func lyricMenu(_ i:Int) {
        let menu=NSMenu(),track=decks[i].track!
        let ms=Int(((lyricOffsets[track.key] ?? 0)*1000).rounded())
        menu.addItem(withTitle:"Deck "+(i==0 ? "A":"B")+" lyrics  •  \(ms) ms",action:nil,keyEquivalent:"")
        menu.addItem(withTitle:"Option-drag the lyric strip to align   •   Double-click with Option to reset",action:nil,keyEquivalent:"")
        if sungTracks.contains(track.index) {
            menu.addItem(withTitle:"Word timing matched to the vocal stem",action:nil,keyEquivalent:"")
        }
        if !allowStageSpeech,stageWords,let rows=stagePassages[track.index] {
            menu.addItem(withTitle:"Projector  •  \(rows.count) matched lines only",action:nil,keyEquivalent:"")
        } else if !allowStageSpeech,stageWords,let source=lyricSources[track.index],["VOCALS","MIX"].contains(source) {
            menu.addItem(withTitle:"Recognition shown on decks only",action:nil,keyEquivalent:"")
        }
        for (name,delta) in [("Earlier  20 ms",-20),("Later  20 ms",20),("Earlier  100 ms",-100),("Later  100 ms",100),("Earlier  1 sec",-1000),("Later  1 sec",1000),("Reset timing",0)] {
            let item=menu.addItem(withTitle:name,action:#selector(retime(_:)),keyEquivalent:"")
            item.representedObject=i;item.tag=delta;item.target=self
        }
        menu.addItem(.separator())
        addScriptOption(menu)
        menu.addItem(.separator())
        let preference=lyricPreferences[track.key] ?? "Auto"
        let sources=[("Auto","Automatic • keep imported timings first"),("Aligned","Prefer lyrics aligned to this recording"),("Speech","Local recognition only")]
        for (key,title) in sources {
            let item=menu.addItem(withTitle:title,action:#selector(chooseLyrics(_:)),keyEquivalent:"")
            item.representedObject=key;item.tag=i;item.target=self;item.state=preference==key ? .on:.off
        }
        menu.popUp(positioning:nil,at:NSPoint(x:205+700*i,y:94),in:self)
    }
    @objc func chooseLyrics(_ sender:NSMenuItem){
        guard let value=sender.representedObject as? String,decks.indices.contains(sender.tag) else{return}
        let track=decks[sender.tag].track!
        lyricPreferences[track.key]=value
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(lyricPreferences,forKey:"booth.lyricPreferences")
        }
        let side=sender.tag
        stamps[track.index]=nil
        message="Reading lyrics • "+track.title
        refreshWordsAsync(interactive:true) { [weak self] in
            guard let self,self.decks[side].track?.key==track.key else{return}
            let source=self.lyricSources[track.index] ?? "No lyrics"
            self.message=value=="Aligned" && source != "SYNC" ? "Unverified timing • using "+source:source+" • "+track.title
        }
    }
    @objc func retime(_ sender:NSMenuItem){
        guard let i=sender.representedObject as? Int else{return}
        let t=decks[i].track!,key=t.key
        let shift=sender.tag==0 ? 0:clamp((lyricOffsets[key] ?? 0)+Double(sender.tag)/1000,-30,30)
        commitLyricShift(shift,t)
    }
}
