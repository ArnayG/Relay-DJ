// swiftc -O -module-cache-path .build Native/LyricSources.swift Tools/check-lyrics.swift -o .build/check-lyrics
import Foundation

@main struct LyricCheck {
    static func main()throws {
        let input="""
        [ar:Test]
        [offset:+250]
        [00:01.50]<00:01.50>green <00:02.050>light<00:02.55>
        [00:03][00:07]take it slow
        [00:09.00]
        """
        let lines=LyricSources.lrc(input,duration:12)
        precondition(lines.count==8)
        precondition(lines[0].word=="green" && lines[0].start==1.25 && lines[0].confidence==1)
        precondition(abs(lines[0].end-1.8)<1e-5 && abs(lines[1].start-1.8)<1e-5)
        precondition(lines[2].start==2.75 && lines[5].start==6.75)
        precondition(lines.suffix(6).allSatisfy{$0.confidence<0.7})
        let delayed=LyricSources.lrc("[offset:-100]\n[00:00.00]привет",duration:1)
        precondition(delayed.first?.start==0.1)
        let duet=LyricSources.lrc("[00:00.00]here\n[00:00.00]there\n[00:02.00]answer",duration:4)
        precondition(duet.map(\.word)==["here","there","answer"] && duet.map(\.line)==[0,0,1])
        let answers=LyricSources.lrc("""
        [00:01.00][00:06.00]<00:01.00>first<00:01.75> last<00:02.25>
        [00:01.00]<00:01.20>reply<00:01.50>
        [00:01.00]<00:01.20>reply<00:01.50>
        [00:06.00]<00:06.10>again<00:06.30>
        """,duration:9)
        precondition(answers.map(\.word)==["first","reply","last","first","again","last"])
        precondition(answers.map(\.line)==[0,0,0,1,1,1])
        precondition(answers.allSatisfy{$0.confidence==1})
        precondition(answers[1].start==1.2 && answers[3].end==6.75 && answers[5].start==6.75)
        let timeline=WordTimeline(answers)
        precondition(timeline.cursor(answers,at:1.32).active==1)
        precondition(timeline.cursor(answers,at:1.51).active==0)
        precondition(timeline.cursor(answers,at:6.29).active==4)
        precondition(timeline.cursor(answers,at:6.5).active==3)
        let json=#"[{"word":"one","start":0,"end":0.4,"confidence":1,"line":7},{"word":"two","start":0.4,"end":0.6,"confidence":1,"line":"8"},{"word":"three","start":0.6,"end":1,"confidence":1,"line":"test"}]"#
        let decoded=try JSONDecoder().decode([Word].self,from:Data(json.utf8))
        precondition(decoded.map(\.line)==[7,8,nil])
        let stutter=(0..<150).map{Word(word:"stuck",start:Double($0)*0.1,end:Double($0)*0.1+0.1,confidence:1)}
        let good=Word(word:"music",start:16,end:16.5,confidence:1)
        let cleaned=LyricSources.speech(stutter+[good],duration:20)
        precondition(cleaned.count==1 && cleaned[0].word=="music")
        precondition(!LyricSources.preferVocals([],over:cleaned))
        let fallback=["quiet","phrase","is","here"].enumerated().map {
            Word(word:$0.element,start:Double($0.offset),end:Double($0.offset)+0.3,confidence:0.92)
        }
        let combined=LyricSources.fillGaps([good],from:fallback,duration:20)
        precondition(combined.count==5 && combined[0].confidence<0.7 && combined.last?.word=="music")
        precondition(LyricSources.fillGaps([good],from:stutter,duration:20).count==1)
        if CommandLine.arguments.contains("--fixtures-only") {
            print("Lyric timing, import, speech and gap fixtures passed")
            return
        }
        let root=URL(fileURLWithPath:".build/speech")
        let imports=root.appendingPathComponent("virtualdj.json")
        if let data=try? Data(contentsOf:imports) {
            let cached=try JSONDecoder().decode([String:ImportedLyrics].self,from:data)
            var exact=0
            for (path,item) in cached {
                let file=URL(fileURLWithPath:path)
                if let date=try file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                   abs(date.timeIntervalSince1970-item.modified)<0.001 {
                    exact+=1
                }
            }
            print("Imported tracks verified by source path and date:",exact,"of",cached.count)
        }
        let mixes=root.appendingPathComponent("words")
        let cache=(try? FileManager.default.contentsOfDirectory(at:mixes,includingPropertiesForKeys:nil)) ?? []
        var usable=0,reduced=0
        for file in cache where file.pathExtension=="json" {
            let raw=try JSONDecoder().decode([Word].self,from:Data(contentsOf:file))
            let mix=LyricSources.speech(raw,duration:86400)
            if !mix.isEmpty {usable+=1}
            if LyricSources.valid(raw,duration:86400).count-mix.count>100 {reduced+=1}
            let voicePath=root.appendingPathComponent("vocals/"+file.lastPathComponent)
            if let data=try? Data(contentsOf:voicePath) {
                let voice=LyricSources.speech(try JSONDecoder().decode([Word].self,from:data),duration:86400)
                print(file.lastPathComponent,"mix",mix.count,"isolated",voice.count,"with fallback",LyricSources.fillGaps(voice,from:mix,duration:86400).count,"prefer",LyricSources.preferVocals(voice,over:mix))
            }
        }
        print("Usable mix transcripts:",usable,"of",cache.count,"reduced by over 100 words:",reduced)
        print("Lyric timing, offsets, curation and fallback checks passed")
    }
}
