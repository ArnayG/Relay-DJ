import Foundation

struct Word:Decodable {
    let word:String,start:Double,end:Double,confidence:Double
    // An authored line ID is independent of the number of words that fit
    // across a screen. Speech tokens without an authored line keep nil.
    var line:Int? = nil
    private enum CodingKeys:String,CodingKey {case word,start,end,confidence,line}
    var token:String {
        word.lowercased().replacingOccurrences(of:"’",with:"'").trimmingCharacters(in:.punctuationCharacters)
    }
}

// Older speech sidecars omit line or use a free-text field of that name.
// An unsupported line tag must not discard an otherwise valid transcript.
extension Word {
    init(from decoder:Decoder)throws {
        let value=try decoder.container(keyedBy:CodingKeys.self)
        word=try value.decode(String.self,forKey:.word)
        start=try value.decode(Double.self,forKey:.start)
        end=try value.decode(Double.self,forKey:.end)
        confidence=try value.decode(Double.self,forKey:.confidence)
        line=(try? value.decode(Int.self,forKey:.line)) ??
            (try? value.decode(String.self,forKey:.line)).flatMap(Int.init)
    }
}

// Sparse links for overlapping singers. A later, shorter ad-lib can end
// while a previous word is still sounding. Build on the library worker so
// following the playhead, a jog or a loop never scans the whole verse.
struct WordTimeline {
    private var held=[Int:Int]()
    init(_ words:[Word]) {
        var stack=[Int]()
        for j in words.indices {
            while let k=stack.last,words[k].end<=words[j].end {stack.removeLast()}
            if let k=stack.last {held[j]=k}
            stack.append(j)
        }
    }
    func cursor(_ words:[Word],at t:Double,since:Double?=nil)->(next:Int,active:Int?) {
        var lo=0,hi=words.count
        while lo<hi {
            let i=(lo+hi)/2
            if words[i].start<=t {lo=i+1}else{hi=i}
        }
        var i=lo-1
        while i>=0 {
            if words[i].end>(since ?? t) {return (lo,i)}
            guard let k=held[i] else{break}
            i=k
        }
        return (lo,nil)
    }
}

struct ImportedLyrics:Decodable {
    let modified:Double,words:[Word]
}

enum LyricSources {
    // LRC positive offsets make lyrics appear earlier. Line-only interpolation
    // drives the display, never a word-triggered transition.
    static func lrc(_ text:String,duration:Double)->[Word] {
        let tag=try! NSRegularExpression(pattern:#"\[(\d{1,3}):([0-5]?\d(?:[.:]\d{1,3})?)\]"#)
        let mark=try! NSRegularExpression(pattern:#"<(\d{1,3}):([0-5]?\d(?:[.:]\d{1,3})?)>"#)
        let adjust=try! NSRegularExpression(pattern:#"(?i)\[offset:\s*([+-]?\d+)\s*\]"#)
        let whole=text as NSString
        var offset=0.0
        if let m=adjust.firstMatch(in:text,range:NSRange(location:0,length:whole.length)) {
            offset=(Double(whole.substring(with:m.range(at:1))) ?? 0)/1000
        }
        func seconds(_ m:NSTextCheckingResult,_ s:NSString)->Double {
            let minutes=Double(s.substring(with:m.range(at:1))) ?? 0
            let seconds=Double(s.substring(with:m.range(at:2)).replacingOccurrences(of:":",with:".")) ?? 0
            return 60*minutes+seconds-offset
        }
        var lines=[(at:Double,body:String,delta:Double)]()
        for line in text.components(separatedBy:.newlines) {
            let s=line as NSString
            let tags=tag.matches(in:line,range:NSRange(location:0,length:s.length))
            guard let first=tags.first,let last=tags.last else{continue}
            let body=s.substring(from:NSMaxRange(last.range))
            for m in tags {lines.append((seconds(m,s),body,seconds(m,s)-seconds(first,s)))}
        }
        lines.sort{$0.at<$1.at}
        // Parse simultaneous call and response rows independently. Each
        // has its own absolute word tags and repeated-line time offset.
        // Use the next distinct timestamp as their shared upper bound.
        var result=[Word](),index = -1,limit=duration
        var seen=Set<String>()
        for (i,line) in lines.enumerated() {
            if i==0 || lines[i-1].at != line.at {
                index+=1
                seen.removeAll(keepingCapacity:true)
                var j=i+1
                while j<lines.count && lines[j].at==line.at {j+=1}
                limit=j<lines.count ? min(duration,lines[j].at):duration
            }
            let body=line.body.trimmingCharacters(in:.whitespaces)
            guard !body.isEmpty,seen.insert(body).inserted else{continue}
            var start=line.at,left=0
            let s=line.body as NSString
            let marks=mark.matches(in:line.body,range:NSRange(location:0,length:s.length))
            func phrase(_ text:String,_ end:Double,_ explicit:Bool) {
                let parts=text.split(whereSeparator:{$0.isWhitespace})
                guard !parts.isEmpty else{return}
                let exact = !marks.isEmpty && parts.count==1
                let span=min(end,limit)-start
                let length=exact && explicit ? span:min(span,max(0.48,0.43*Double(parts.count)))
                guard length>0 else{return}
                let step=length/Double(parts.count)
                for (j,part) in parts.enumerated() {
                    let at=start+step*Double(j)
                    if at+step>0 {result.append(Word(word:String(part),start:max(0,at),end:at+step,confidence:exact && explicit ? 1:0.6,line:index))}
                }
            }
            for m in marks {
                let finish=seconds(m,s)+line.delta
                phrase(s.substring(with:NSRange(location:left,length:m.range.location-left)),finish,true)
                left=NSMaxRange(m.range)
                start=max(start,finish)
            }
            phrase(s.substring(from:left),limit,false)
        }
        // Stable order preserves the file's call before its response at a tie.
        return result.sorted{$0.start<$1.start}
    }

    static func valid(_ words:[Word],duration:Double)->[Word] {
        words.filter {
            $0.end>$0.start && $0.start>=0 && $0.end<=duration+0.1 &&
            !$0.token.isEmpty && $0.word.count<=64 && $0.confidence>=0.4
        }.sorted{$0.start<$1.start}
    }

    static func speech(_ raw:[Word],duration:Double)->[Word] {
        // A short article or pronoun between two clear words can have
        // lower token confidence. Retain it in captions only.
        let usable=raw.filter{$0.end>$0.start && $0.start>=0 && $0.end<=duration+0.1 && !$0.token.isEmpty && $0.word.count<=64 && $0.confidence>=0.22}.sorted{$0.start<$1.start}
        let tokens=usable.map(\.token)
        // Some high-confidence outputs contain 100+ repetitions of a short
        // phrase over a music break. Suppress the run, not the whole song.
        var output=[Word](),i=0
        while i<usable.count {
            var next=i
            for period in 1...6 {
                let needed=max(5,12/period)
                guard i+period*needed<=usable.count else{continue}
                var j=i+period
                while j<usable.count && tokens[j]==tokens[j-period] && usable[j].start-usable[j-1].end<0.8 {j+=1}
                if j-i>=period*needed {next=j;break}
            }
            if next>i {i=next;continue}
            let w=usable[i]
            let linked=w.word.count<=4 && i>0 && i+1<usable.count &&
                usable[i-1].confidence>=0.55 && usable[i+1].confidence>=0.55 &&
                w.start-usable[i-1].end<0.35 && usable[i+1].start-w.end<0.35
            if w.end-w.start>=0.018 && w.end-w.start<=2 && (w.confidence>=0.45 || linked) {output.append(w)}
            i+=1
        }
        return output
    }
    // Separation can drop quiet verses. Restore only complete, varied phrases
    // from the mix that fit entirely in a hole. These are display-only because
    // blind spots can include introductions or speech over a music video.
    static func fillGaps(_ voice:[Word],from mix:[Word],duration:Double)->[Word] {
        guard !voice.isEmpty && !mix.isEmpty else{return voice}
        var cursor=0,result=[Word](),left=0.0
        func fill(until right:Double) {
            guard right-left>=2 else{return}
            var phrase=[Word]()
            func emit(){
                defer {phrase.removeAll(keepingCapacity:true)}
                guard phrase.count>=4,Set(phrase.map(\.token)).count>=3,
                    phrase.reduce(0,{$0+$1.confidence})>=0.85*Double(phrase.count) else{return}
                for w in phrase {
                    result.append(Word(word:w.word,start:w.start,end:w.end,confidence:min(0.69,w.confidence)))
                }
            }
            while cursor<mix.count && mix[cursor].start<right {
                let w=mix[cursor]
                cursor+=1
                guard w.start>=left && w.end<=right && w.confidence>=0.65 else{continue}
                if let prev=phrase.last,w.start-prev.end>1 {emit()}
                phrase.append(w)
            }
            emit()
        }
        for w in voice {
            fill(until:w.start-0.35)
            result.append(w)
            left=max(left,w.end+0.35)
        }
        fill(until:duration)
        return result
    }

    static func preferVocals(_ vocals:[Word],over mix:[Word])->Bool {
        func quality(_ words:[Word])->Double {
            let trusted=words.filter{$0.confidence>=0.65}
            let bins=Set(trusted.map{Int($0.start/5)})
            let distinct=Set(trusted.map(\.token))
            return Double(bins.count*2+distinct.count)
        }
        return !vocals.isEmpty && (mix.isEmpty || quality(vocals)>=max(8,quality(mix)*0.65))
    }
}
