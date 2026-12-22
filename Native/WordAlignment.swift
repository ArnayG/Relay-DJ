import Foundation

/// Timing-only cache produced by Tools/align_words.py. All times are absolute
/// source seconds, including any recording offset applied by the VDJ importer.
struct WordAlignment:Decodable {
    private struct Source:Decodable {
        let modified:Double,count:Int,changes:[[Double]]
    }
    private let version:Int,algorithm:Int,modified:Double,size:Int,frames:Int,stemModified:Double
    private let sources:[String:Source]

    static func read(_ url:URL,modified:Double,size:Int,frames:Int,stemModified:Double,
                     transcripts:[String:Double])->Self? {
        guard frames>0,size>0,modified>0,stemModified>0,
              let data=try? Data(contentsOf:url),
              let map=try? JSONDecoder().decode(Self.self,from:data),
              map.version==1,map.algorithm==2,map.size==size,map.frames==frames,
              abs(map.modified-modified)<0.001,abs(map.stemModified-stemModified)<0.001 else{return nil}
        // Another source can provide anchors. Invalidate stale peers as well.
        for (name,source) in map.sources {
            guard ["VDJ","VOCALS","MIX"].contains(name),let date=transcripts[name],
                  date>0,abs(date-source.modified)<0.001 else{return nil}
        }
        return map
    }

    /// Validate the entire source before returning any corrections. A dropped
    /// word in recognition must never shift the index of every following word.
    func apply(_ name:String,raw:[Word],keeping selected:[Word])->[Word] {
        guard let source=sources[name],name != "LRC",source.count==raw.count,
              !source.changes.isEmpty,!selected.isEmpty else{return selected}
        var corrected=raw,previous = -1
        let duration=Double(frames)/44100
        for row in source.changes {
            guard row.count==6,row.allSatisfy(\.isFinite),row[0]>=0,row[0]<Double(raw.count),
                  let i=Int(exactly:row[0]),i>previous,(0.65...1).contains(row[5]) else{return selected}
            let word=raw[i],start=row[3],end=row[4]
            guard abs(row[1]-word.start)<0.00001,abs(row[2]-word.end)<0.00001,
                  abs(start-word.start)<=0.55001,abs(end-word.end)<=0.55001,
                  start>=0,start<end,end<=duration+0.00001 else{return selected}
            corrected[i]=Word(word:word.word,start:start,end:end,confidence:word.confidence,line:word.line)
            previous=i
        }
        var result=[Word]()
        result.reserveCapacity(selected.count)
        for (i,word) in raw.enumerated() {
            if i>0 {
                let oldGap=word.start-raw[i-1].end
                guard corrected[i].start>=corrected[i-1].start,
                      corrected[i].start-corrected[i-1].end>=min(0,oldGap)-0.00002 else{return selected}
            }
            // Source filtering is performed on the unmodified recognition.
            // Keep the exact original selection, including short linked words.
            if result.count<selected.count {
                let keep=selected[result.count]
                if word.start==keep.start,word.end==keep.end,word.confidence==keep.confidence,word.word==keep.word {
                    result.append(corrected[i])
                }
            }
        }
        return result.count==selected.count ? result:selected
    }
}
