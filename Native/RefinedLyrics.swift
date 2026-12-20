import Foundation
import CryptoKit

// The public result is never a playback clock. Only accept a separately
// validated fit to this edition, the local stem, and these recognition passes.
struct RefinedLyrics:Decodable {
    struct Timed:Decodable {
        let word:String,start:Double,end:Double,confidence:Double,line:Int,timing:String
    }
    struct Line:Decodable {
        let index,sourceIndex,firstWord,wordCount:Int
        let start,end,confidence:Double
    }
    let version,algorithm,size,sourceSize:Int
    let source,sourceSHA256,key:String
    let approved:Bool,reason:String?
    let modified,duration,sourceModified,stemModified,vocalModified,vdjModified,mixModified,alignmentModified,confidence:Double
    let words:[Timed],lines:[Line]
    struct PassageEvidence:Decodable {
        let anchors,uniqueLines:Int
        let offset,spread:Double
    }
    let stemAudioModified:Double?,evidence:PassageEvidence?
    static func accepted(file:URL,original:LyricFile,key:String,reference:URL,
                         duration:Double,stem:Double,vocals:Double,vdj:Double,mix:Double,alignment:Double,
                         projectionStem:Double?=nil)->Self? {
        let external=LyricFile(reference)
        guard original.size>0,external.size>0,external.size<4_000_000,LyricFile(file).size<8_000_000,
              let r=decodeLocal(Self.self,at:file),r.version==1,r.algorithm>=5,
              r.source=="LRCLIB",r.key==key,r.size==original.size,(0.62...1).contains(r.confidence),
              abs(r.modified-original.date)<0.001,abs(r.duration-duration)<0.06,
              external.size==r.sourceSize,abs(external.date-r.sourceModified)<0.001,
              abs(stem-r.stemModified)<0.001,abs(vocals-r.vocalModified)<0.001,
              abs(mix-r.mixModified)<0.001,abs(vdj-r.vdjModified)<0.001,
              abs(alignment-r.alignmentModified)<0.001,
              let raw=try? Data(contentsOf:reference),
              SHA256.hash(data:raw).map({String(format:"%02x",$0)}).joined()==r.sourceSHA256,
              r.validTimeline else{return nil}
        if let wav=projectionStem {
            // A partial match is never a recording clock. Only the audience
            // screen can opt in, and only for the exact vocal stem checked.
            guard !r.approved,r.reason=="stage-passages",wav>0,let source=r.stemAudioModified,
                  abs(wav-source)<0.001,let proof=r.evidence,proof.anchors>=8,proof.uniqueLines>=5,
                  proof.offset.isFinite,(0...0.22).contains(proof.spread),
                  r.lines.count>=5,r.words.count>=20,r.lines.allSatisfy({$0.sourceIndex>=0}),
                  r.words.allSatisfy({$0.confidence<0.75 && $0.timing != "anchor"}) else{return nil}
        } else if !r.approved || r.reason=="stage-passages" {return nil}
        return r
    }
    private var validTimeline:Bool {
        guard !lines.isEmpty,!words.isEmpty,words.count<=Int(duration*35+20) else{return false}
        var cursor=0,previous=0.0,last = -1
        for (i,line) in lines.enumerated() {
            guard line.index==i,line.firstWord==cursor,line.wordCount>0,line.wordCount<=words.count-cursor,
                  (line.sourceIndex == -1 || line.sourceIndex>last),(0...1).contains(line.confidence),
                  words[cursor].start==line.start,words[cursor+line.wordCount-1].end==line.end else{return false}
            for _ in 0..<line.wordCount {
                let w=words[cursor]
                guard !(reason=="phonetic" && w.confidence>=0.75),w.line==i,!w.word.isEmpty,w.word.count<256,w.start>=previous,w.end>w.start,w.end<=duration+0.00001,
                      (0.4...1).contains(w.confidence),["anchor","estimated","line"].contains(w.timing),
                      (w.confidence>=0.75)==(w.timing=="anchor") else{return false}
                cursor+=1;previous=w.end
            }
            if line.sourceIndex>=0 {last=line.sourceIndex}
        }
        return cursor==words.count
    }
    var unshifted:[Word] {
        words.map {w in
            let quality=lines[w.line].sourceIndex<0 ? min(0.74,w.confidence):w.confidence
            return Word(word:w.word,start:w.start,end:w.end,confidence:quality,line:w.line)
        }
    }
    func captions(offset:Double,duration:Double,clock:[Word]?=nil)->[Caption] {
        let stream=clock ?? unshifted
        guard stream.count==words.count else{return []}
        return lines.flatMap{line -> [Caption] in
            let group=stream[line.firstWord..<(line.firstWord+line.wordCount)].compactMap{w -> Word? in
                let start=max(0,w.start+offset),end=min(duration,w.end+offset)
                guard end>start else{return nil}
                // A reconstructed gap can be displayed, never used to fire Wordplay.
                let quality=line.sourceIndex<0 ? min(0.74,w.confidence):w.confidence
                return Word(word:w.word,start:start,end:end,confidence:quality,line:line.index)
            }
            guard !group.isEmpty else{return []}
            if group.count>11 || group.reduce(0,{$0+$1.word.count})>52 {return Caption.group(group)}
            return [Caption(words:group)]
        }
    }
}
