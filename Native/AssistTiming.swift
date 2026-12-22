import AVFoundation

// One optional alternate deadline. Once accepted, a queue cannot be
// extended again by a second tap on the same control.
enum PhraseHold {
    case checking, blocked(String), used(Int)
    indirect case ready(Int,QueuedMix)
}

extension QueuedMix {
    var exitTime:Double {
        guard let edit else{return ending.at}
        return edit.start+edit.beats*edit.a.beat
    }

    var moveLength:String {
        let duration=max(0,exitTime-start)
        if kind==2 {return source.known ? "on beat":"instant"}
        guard source.known else{return String(format:"%.1f s",duration/source.speed)}
        let beats=Int((duration/source.beat).rounded())
        if beats==4 {return "1 bar"}
        return beats%4==0 ? "\(beats/4) bars":"\(beats) beats"
    }

    // Work only from the immutable queue snapshot. Never move a lyric,
    // matched loop, paired routine, double drop or isolated stem arrangement
    // away from its prepared musical event. Keep the exact incoming cue.
    func phraseHold(words:[Word],right:[Word]=[])->PhraseHold {
        guard source.known,let map=source.map else{return .blocked("NO GRID")}
        guard loop==nil,edit?.routine==nil,!stemMove(kind),!splitMove(kind),
              ![9,16,19,20,25,36].contains(kind) else{return .blocked("FIXED CUE")}
        let beat=source.beat
        for bars in [8,4] {
            let extra=Double(bars*4)*beat
            let next=start+extra,exit=exitTime+extra
            guard exit+max(0.25,beat)<source.length,
                  map.timingTrust(at:next,half:8)>=0.5,
                  !words.contains(where:{$0.start<exit-0.08 && $0.end>exit+0.08}),
                  (source.stem?.voiced(exit-0.12,exit+0.12) ?? 0)<0.65 else{continue}
            // File duration includes silent tails. Require actual music in
            // each extra bar and at the beginning of the shifted handoff.
            guard (0..<bars).allSatisfy({map.density(at:exitTime+Double($0*4)*beat)>0.16}),
                  map.density(at:next-2*beat,beats:2)>0.20 else{continue}
            var moved:Edit?,audio:AVAudioPCMBuffer?,laterDesk=desk
            if var timing=desk {
                timing.start=next
                guard timing.inspect(VocalPhrases(source,words),VocalPhrases(target,right)).clean else{continue}
                laterDesk=timing
            }
            if let edit {
                guard let replacement=Edit(prepared:edit.a,next:edit.b,style:kind,
                                           exit:exit,hit:edit.hit,bars:edit.bars),
                      replacement.onDeck==edit.onDeck else{continue}
                if !replacement.onDeck {
                    // A printed lead contains samples from the old exit.
                    // Only publish the button after replacing those samples.
                    guard let clip=try? replacement.render() else{continue}
                    audio=clip
                }
                moved=replacement
            }
            let end=Ending(beat:beat,at:exit,reason:"Held \(bars) bars")
            let replacement=QueuedMix(from:from,choice:choice,kind:kind,source:source,target:target,
                                      start:next,ending:end,edit:moved,loop:nil,clip:audio,hold:.used(bars),desk:laterDesk)
            return .ready(bars,replacement)
        }
        return .blocked("LAST PHRASE")
    }
}

extension Booth {
    // A click can arrive after the board has repainted or the primary
    // deadline has entered the audio scheduler. Never cancel or seek here.
    func holdQueuedPhrase(_ token:Int) {
        guard token==laterToken,let q=later,case .ready(let bars,let replacement)=q.hold,
              stillQueued(q),assistIssue(to:1-q.from,route:.move(q.kind))==nil else{return}
        let d=decks[q.from]
        let position=d.beatAtHost(mach_absolute_time()).map{d.grid+$0*d.beat} ?? d.position
        guard (q.start-position)/q.source.speed>QueuedMix.scheduleLead else{return}
        laterToken &+= 1
        later=replacement
        message="Holding \(bars) more bars • "+moveNames[q.kind]+" at "+timeString(replacement.start)
        needsDisplay=true
    }
}

enum AssistTiming {
    static func direction(_ from:Int)->String {from==0 ? "A → B":"B → A"}

    // Edit.step names logical source A and destination B. Swap only
    // standalone deck letters when the right deck is the source.
    static func phase(_ section:String,from:Int)->String {
        guard from==1 else{return section}
        return section.components(separatedBy:" ").map { token in
            switch token {
            case "A":return "B"
            case "B":return "A"
            case "A’s":return "B’s"
            case "B’s":return "A’s"
            default:return token
            }
        }.joined(separator:" ")
    }
}
