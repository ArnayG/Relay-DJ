import AVFoundation

// Stem files live in the private build cache. Only read an excerpt during
// preflight and never retain whole separated tracks in the set timeline.
struct VocalStem:Decodable {
    let version:Int,path:String,modified:Double,size:Int,frames:Int,sampleRate:Int
    let hop:Double,activity:[Double],voicedSeconds:Double
    let lyricStatus:String?,wordCount:Int?
    // This local measurement is never taken from the stem metadata JSON.
    private(set) var lead:LeadSheet? = nil
    enum CodingKeys:String,CodingKey {
        case version,path,modified,size,frames,sampleRate,hop,activity,voicedSeconds,lyricStatus,wordCount
    }
    private var url:URL?
    private var activeTicks:[Int]?
    func supports(_ word:Word)->Bool {
        if voicedSeconds<2 || lyricStatus=="no sustained vocal" || lyricStatus=="no reliable words" {return false}
        let lo=max(0,Int(floor((word.start-0.12)/hop)))
        let hi=min(activity.count,Int(ceil((min(word.start+0.35,word.end)+0.12)/hop)))
        return lo<hi && activity[lo..<hi].contains{$0>=0.08}
    }
    static func find(_ original:URL,in root:URL)->Self? {
        let dir=root.appendingPathComponent("stems-audio")
        let file=dir.appendingPathComponent(original.lastPathComponent+".json")
        guard let data=try? Data(contentsOf:file),var stem=try? JSONDecoder().decode(Self.self,from:data),
              stem.version==1,original.path==stem.path,stem.sampleRate==Int(rate),stem.frames>0,
              stem.hop>0,stem.hop<=1,stem.voicedSeconds.isFinite,
              let attrs=try? original.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              attrs.fileSize==stem.size,let stamp=attrs.contentModificationDate,abs(stamp.timeIntervalSince1970-stem.modified)<0.001 else{return nil}
        let wav=dir.appendingPathComponent(original.lastPathComponent+".wav")
        guard FileManager.default.fileExists(atPath:wav.path) else{return nil}
        stem.url=wav
        stem.lead=LeadCache.read(original,root,frames:stem.frames)
        var ticks=[0]
        ticks.reserveCapacity(stem.activity.count+1)
        for level in stem.activity {ticks.append(ticks.last!+(level>=0.5 ? 1:0))}
        stem.activeTicks=ticks
        return stem
    }
    func voiced(_ start:Double,_ end:Double)->Double {
        let lo=max(0,Int(floor(start/hop))),hi=min(activity.count,Int(ceil(end/hop)))
        guard lo<hi else{return 0}
        if let ticks=activeTicks {return Double(ticks[hi]-ticks[lo])/Double(hi-lo)}
        return Double(activity[lo..<hi].reduce(0){$0+($1>=0.5 ? 1:0)})/Double(hi-lo)
    }
    func excerpt(_ track:AVAudioPCMBuffer,at first:Int,count:Int)->AVAudioPCMBuffer? {
        guard let url,frames==Int(track.frameLength),first>=0,count>0,first+count<=frames,
              let f=try? AVAudioFile(forReading:url),f.length==frames,f.processingFormat==stereo,
              let b=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)) else{return nil}
        f.framePosition=AVAudioFramePosition(first)
        guard (try? f.read(into:b,frameCount:b.frameCapacity)) != nil,b.frameLength==count,let p=b.floatChannelData else{return nil}
        let factor=Float(pow(10,track.trackGainDB/20))
        for c in 0...1 {for j in 0..<count {p[c][j]*=factor}}
        return b
    }
}
