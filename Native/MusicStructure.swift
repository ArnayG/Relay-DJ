import Foundation
import AVFoundation

// A fitted grid is advisory. Bind it to the exact decoded file and native
// baseline. Never feed our own second-pass estimates into the model fitter.
struct MusicStructure:Decodable {
    struct Change:Codable {
        let at,novelty,salience,period,rise,bass:Double
        var strength:Double {0.33*novelty+0.29*salience+0.23*period+0.15*bass}
    }
    let version,algorithm,size,frames:Int
    let modified,nativeBpm,nativeGrid,bpm,grid,confidence,agreement:Double
    let nativeStamp,beatDigest,pointsDigest:String
    let beats,downbeats:[Double]
    let points:[Change]

    static func location(_ file:URL,_ root:URL)->URL {
        root.appendingPathComponent("phrases").appendingPathComponent(TrackAnalysis.hash(file.path)+".json")
    }
    static func stamp(_ file:URL,_ root:URL)->String? {
        let s=TrackAnalysis.stamp(location(file,root))
        return s.isEmpty ? nil:"v3."+s
    }
    static func read(_ file:URL,_ root:URL,baseline:TrackAnalysis)->Self? {
        let path=location(file,root)
        guard let bytes=try? path.resourceValues(forKeys:[.fileSizeKey]).fileSize,bytes<2_000_000,
              let r=decodeLocal(Self.self,at:path),
              r.version==1,r.algorithm==1,r.frames==baseline.frames,
              r.nativeStamp==baseline.stamp,r.nativeBpm==baseline.bpm,r.nativeGrid==baseline.grid,
              r.nativeStamp==TrackAnalysis.stamp(file),r.size>0,r.beatDigest.count==64,r.pointsDigest.count==64,
              let info=try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              info.fileSize==r.size,let date=info.contentModificationDate,abs(date.timeIntervalSince1970-r.modified)<0.001,
              (0...1).contains(r.agreement),(0...1).contains(r.confidence),
              (r.bpm==0 && r.points.isEmpty && r.grid==0) ||
              ((35...240).contains(r.bpm) && r.grid>=0 && r.grid<min(240/r.bpm,baseline.seconds)) else{return nil}
        for times in [r.beats,r.downbeats] {
            guard times.count<=Int(baseline.seconds*25)+10 else{return nil}
            var previous = -1.0
            for t in times {
                guard t>previous,t>=0,t<baseline.seconds else{return nil}
                previous=t
            }
        }
        var last = -1.0
        for p in r.points {
            guard p.at>last,p.at>=0,p.at<baseline.seconds,
                  [p.salience,p.novelty,p.period,p.bass].allSatisfy({(0...1).contains($0)}),
                  (-1...1).contains(p.rise),abs((p.at-r.grid).remainder(dividingBy:240/r.bpm))<0.00002 else{return nil}
            last=p.at
        }
        return r
    }
}

extension TrackAnalysis {
    static func upgradedPath(_ file:URL,under root:URL)->URL {
        root.appendingPathComponent("analysis-v2").appendingPathComponent(hash(file.path)+".plist")
    }
    init(_ base:TrackAnalysis,_ pcm:AVAudioPCMBuffer,fit:MusicStructure,revision:String) {
        stamp=base.stamp;frames=base.frames;key=base.key
        loudness=base.loudness;gain=base.gain;energy=base.energy
        bpm=fit.bpm;grid=fit.grid
        neuralStamp=revision
        opening=fit.bpm>0 ? entrance(pcm,fit.bpm,fit.grid):base.opening
        var map=PhraseMap(pcm,bpm:fit.bpm,grid:fit.grid)
        map.incorporate(fit);phrases=map
    }
    static func prepare(_ t:Track,pcm:AVAudioPCMBuffer,under root:URL)throws->Self {
        guard let file=t.file else{throw BuildFailure("Missing recording")}
        let base:Self
        if let native=read(file,under:root,baselineOnly:true) {base=native}
        else {
            let tags=t.originalTags
            base=Self(pcm:pcm,stamp:stamp(file),tempoHint:Double(tags?.bpm ?? "") ?? 0,
                      keyHint:tags?.pitch==nil ? "":tags!.key)
            try base.save(file,under:root)
        }
        guard let revision=MusicStructure.stamp(file,root),
              let report=MusicStructure.read(file,root,baseline:base) else{return base}
        let upgraded=Self(base,pcm,fit:report,revision:revision)
        guard MusicStructure.stamp(file,root)==revision,stamp(file)==base.stamp else{return base}
        try upgraded.save(file,under:root)
        return upgraded
    }
}
