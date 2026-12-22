import Foundation

/// The loose manual search stays independent. Only suggest a call and response
/// when both sides have a reliably timed word and a gap for a beat-aligned cut.
struct Wordplay {
    struct Cue {
        let start:Double,end:Double,before:Double,after:Double,confidence:Double,hook:Bool
        let opens:Bool,closes:Bool
    }
    static func balanced(_ a:PhraseMap,_ b:PhraseMap,_ link:Connection,beat:Double)->Bool {
        let out=a.density(at:link.outTime-4*beat,beats:4)
        let into=b.density(at:link.inTime,beats:4)
        return min(out,into)>0.36 && abs(out-into)<0.43
    }
    private let index:[Int:[String:[Cue]]]
    private let common=Set("other looking every first thing wanna gotta something nothing everything anything always never again might still doing little right would think through tonight".split(separator:" ").map(String.init))
    init(_ transcripts:[Int:[Word]] = [:]){
        var unique=[String:Int](),bank=[Int:[String:[Cue]]]()
        for (id,line) in transcripts {
            let tokens=line.map(\.token)
            var table=[String:[Cue]]()
            for (i,w) in line.enumerated() {
                let key=tokens[i]
                guard w.confidence>=0.89,(0.13...1.20).contains(w.end-w.start),
                      key.count>=5,key.allSatisfy({$0.isLetter}),!common.contains(key),!filler.contains(key) else{continue}
                let before=i==0 ? w.start:w.start-line[i-1].end
                let after=i+1==line.count ? 2:line[i+1].start-w.end
                let hook=(i>0 && tokens[i-1]==key && before<0.55) ||
                         (i+1<line.count && tokens[i+1]==key && after<0.55)
                let opens=i==0 || (w.line==nil ? before>=0.24:line[i-1].line != w.line)
                let closes=i+1==line.count || (w.line==nil ? after>=0.24:line[i+1].line != w.line)
                table[key,default:[]].append(Cue(start:w.start,end:w.end,before:before,after:after,
                    confidence:w.confidence,hook:hook,opens:opens,closes:closes))
            }
            for key in table.keys {unique[key,default:0]+=1}
            bank[id]=table
        }
        let cap=max(2,Int(Double(bank.count)*0.09))
        index=bank.mapValues{$0.filter{unique[$0.key,default:0]<=cap}}
    }
    func best(_ a:Track,_ b:Track,gridA:Double,gridB:Double,match:DeckMatch,
              after:Double,before:Double,limit:Double,hints:EntryHints)->Connection? {
        guard match.synced,match.compatible,abs(match.rate-1)<=0.05,a.bpm>0,b.bpm>0,
              let left=index[a.index],let right=index[b.index],a.index != b.index else{return nil}
        var winner:Connection?
        let stepA=60/a.bpm,stepB=60/b.bpm
        for (key,calls) in left {
            guard let replies=right[key] else{continue}
            for call in calls where (call.closes || call.hook) && call.after>=0.09 && call.end>=after && call.end<before {
                for reply in replies where (reply.opens || reply.hook) && reply.before>=0.11 && reply.start>1 && reply.start<=limit {
                    // Preserve consonants on each side. Spend the available
                    // breathing room on phase alignment instead of trimming a word.
                    let phase=(call.end-gridA)/stepA-(reply.start-gridB)/stepB
                    let gap=ceil(phase)-phase
                    let tail=min(call.after-0.025,0.135)/stepA
                    let lead=min(reply.before-0.025,0.135)/stepB
                    let minTail=0.016/stepA,minLead=0.024/stepB
                    guard gap>=minTail+minLead,gap<=min(0.42,tail+lead) else{continue}
                    let extra=clamp(gap*0.43,max(minTail,gap-lead),min(tail,gap-minLead))
                    let exit=call.end+extra*stepA,hit=reply.start-(gap-extra)*stepB
                    guard exit<=before,hit>=0 else{continue}
                    let hook=call.hook || reply.hook
                    let cue=hints.pads.contains{abs($0-hit)<2*stepB}
                    let space=min(1,min(call.after,reply.before)/0.28)
                    let score=min(call.confidence,reply.confidence)+0.09*space+(hook ? 0.14:0)
                        + (cue ? 0.09:0)+min(0.08,Double(key.count-5)*0.025)-abs(gap-0.22)*0.25
                    guard score>=1.035,score>(winner?.quality ?? 0) else{continue}
                    winner=Connection(word:key,outTime:exit,inTime:hit,quality:score)
                }
            }
        }
        return winner
    }
}

extension Booth {
    func strictBridge(_ a:Deck,_ b:Track)->Connection? {
        guard let (track,grid)=CueLibrary.shared.measured(b),
              let length=lengths[b.index],a.loopStart==nil else{return nil}
        let fit=DeckMatch(a.track,speed:Double(a.speed.rate),shift:a.speed.shift,locked:a.keyLock,to:track)
        let now=a.position
        return wordplay.best(a.track,track,gridA:a.grid,gridB:grid,match:fit,
            after:now+4*a.beat+1.1,before:min(a.duration-0.2,now+24),
            limit:min(length*0.60,length-32),hints:CueLibrary.shared.hints(b))
    }
    func verifiedBridge(_ a:Deck,_ b:Deck)->Connection? {
        guard !b.manualCue,abs(b.position-b.cue)<0.02,
              let link=strictBridge(a,b.track),let left=a.phrases,let right=b.phrases else{return nil}
        return Wordplay.balanced(left,right,link,beat:a.beat) ? link:nil
    }
}
