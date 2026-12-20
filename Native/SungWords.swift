import Foundation
import CryptoKit

/// Optional local acoustic pass. The recording, isolated vocal, exact order
/// of the chosen text and every old timestamp must still match. The DJ's
/// manual nudge happens later, once, on either the new or the old clock.
struct SungWords: Decodable {
    private let version,size:Int
    private let key,source,model,wordsSHA256,reference:String
    private let modified,vocalModified,duration:Double
    private let times:[[Double]]

    private static func digest(_ data:Data)->String {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
    private static func textDigest(_ words:[Word])->String {
        var all=Data()
        for i in words.indices {
            if i>0 {all.append(0)}
            all.append(contentsOf:words[i].word.precomposedStringWithCanonicalMapping.utf8)
        }
        return digest(all)
    }
    static func applied(_ file:URL,key:String,original:LyricFile,stem:Double,source:String,
                        reference:URL,duration:Double,words:[Word])->[Word]? {
        guard !words.isEmpty,stem>0,original.size>0,["VOCALS","MIX","SYNC"].contains(source),
              (1..<4_000_000).contains(LyricFile(file).size),
              let s=decodeLocal(Self.self,at:file),s.version==1,["english","multilingual"].contains(s.model),
              s.key==key,s.size==original.size,abs(s.modified-original.date)<0.001,
              abs(s.vocalModified-stem)<0.001,abs(s.duration-duration)<0.06,
              s.source==source,s.times.count==words.count,textDigest(words)==s.wordsSHA256 else{return nil}
        if source=="SYNC" {
            guard (1..<8_000_000).contains(LyricFile(reference).size),
                  let data=try? Data(contentsOf:reference),digest(data)==s.reference else{return nil}
        } else if !s.reference.isEmpty {return nil}
        var output=[Word](),changed=false,last=0.0
        output.reserveCapacity(words.count)
        for (row,word) in zip(s.times,words) {
            guard row.count==4,row.allSatisfy(\.isFinite),
                  abs(row[0]-word.start)<0.00001,abs(row[1]-word.end)<0.00001,
                  abs(row[0]-row[2])<=0.30001,abs(row[1]-row[3])<=0.36001,
                  row[2]>=last,row[3]>row[2],row[3]<=min(s.duration,duration)+0.00001,
                  row[3]-row[2]>=min(0.004,word.end-word.start)-0.00001 else{return nil}
            if abs(row[0]-row[2])>0.001 {changed=true}
            output.append(Word(word:word.word,start:row[2],end:row[3],confidence:word.confidence,line:word.line))
            last=row[3]
        }
        return changed ? output:nil
    }
}
