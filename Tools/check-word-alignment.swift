// swiftc -module-cache-path .build Native/LyricSources.swift Native/WordAlignment.swift Tools/check-word-alignment.swift -o .build/check-word-alignment
import Foundation

@main struct WordAlignmentCheck {
    static func main() throws {
        let path=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".json")
        defer {try? FileManager.default.removeItem(at:path)}
        let raw=[
            Word(word:"a",start:0.2,end:0.3,confidence:0.1),
            Word(word:"one",start:1,end:1.5,confidence:0.94,line:14),
            Word(word:"two",start:1.5,end:2,confidence:0.8),
            Word(word:"three",start:2.1,end:2.5,confidence:0.95)
        ]
        let first:[Double]=[1,1,1.5,1.05,1.63,0.8]
        let next:[Double]=[2,1.5,2,1.63,2,0.8]
        let dates=["VDJ":50.0,"VOCALS":70.0]
        func save(_ changes:[[Double]],count:Int=4) throws {
            let sources:[String:[String:Any]]=[
                "VDJ":["modified":50,"count":count,"changes":changes],
                "VOCALS":["modified":70,"count":count,"changes":changes]
            ]
            let data:[String:Any]=["version":1,"algorithm":2,"modified":12,"size":75,
                                   "frames":132300,"stemModified":24,"sources":sources]
            try JSONSerialization.data(withJSONObject:data).write(to:path)
        }
        func read(_ wav:Double=24,source:Double=12,frames:Int=132300,
                  size:Int=75,voice:Double=70)->WordAlignment? {
            var dates=dates
            dates["VOCALS"]=voice
            return WordAlignment.read(path,modified:source,size:size,frames:frames,stemModified:wav,transcripts:dates)
        }
        try save([first,next])
        let map=read()!
        let kept=LyricSources.valid(raw,duration:3)
        precondition(kept.count==3)
        for key in ["VDJ","VOCALS"] {
            let result=map.apply(key,raw:raw,keeping:kept)
            precondition(result.map(\.start)==[1.05,1.63,2.1] && result.map(\.end)==[1.63,2,2.5])
            precondition(result.first?.line==14)
            precondition(result.map(\.word)==kept.map(\.word) && result.map(\.confidence)==kept.map(\.confidence))
            let twice=map.apply(key,raw:[raw[0]]+result,keeping:result)
            precondition(twice.map(\.start)==result.map(\.start))
        }
        precondition(map.apply("LRC",raw:raw,keeping:kept).map(\.start)==kept.map(\.start))
        precondition(read(42)==nil && read(source:13)==nil && read(frames:1)==nil)
        precondition(read(size:76)==nil && read(voice:71)==nil)
        let invalid:[[[Double]]]=[
            [first], [first,first], [next,first], [first,[2]], [first,[1.5,1.5,2,1.63,2,0.9]],
            [first,[9,1.5,2,1.63,2,0.9]], [first,[2,1.5,2,1.63,2,0.64]],
            [first,[2,1.6,2,1.63,2,0.8]], [first,[2,1.5,2,1.62,2,0.8]],
            [first,[2,1.5,2,1.63,1.63,0.8]], [[1,1,1.5,0.4,1.63,0.8],next]
        ]
        for changes in invalid {
            try save(changes)
            let result=read()!.apply("VDJ",raw:raw,keeping:kept)
            precondition(result.map(\.start)==kept.map(\.start) && result.map(\.end)==kept.map(\.end))
        }
        try save([first,next],count:3)
        precondition(read()!.apply("VDJ",raw:raw,keeping:kept).map(\.start)==kept.map(\.start))
        print("Swift timing map checks passed")
    }
}
