import AVFoundation
import Accelerate
import CryptoKit

// A track identity is local to the recording, never its display title.
// A replaced file cannot silently inherit gain, section cues or a saved show.
struct TrackAnalysis:Codable {
    let stamp:String,frames:Int,bpm:Double,grid:Double,key:String
    let loudness:Double?,gain:Double,opening:Double,energy:Double
    let phrases:PhraseMap
    var neuralStamp:String?
    var seconds:Double {Double(frames)/rate}
    static func stamp(_ url:URL)->String {
        var file=url
        file.removeAllCachedResourceValues()
        guard let a=try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              let size=a.fileSize,let date=a.contentModificationDate else{return ""}
        return "\(size)-\(date.timeIntervalSince1970)"
    }
    static func hash(_ value:String)->String {
        SHA256.hash(data:Data(value.utf8)).map{String(format:"%02x",$0)}.joined()
    }
    static func location(_ file:URL,under root:URL)->URL {
        root.appendingPathComponent("analysis-v1").appendingPathComponent(hash(file.path)+".plist")
    }
    static func read(_ file:URL,under root:URL,baselineOnly:Bool=false)->Self? {
        if !baselineOnly,let revision=MusicStructure.stamp(file,root),
           let item=load(upgradedPath(file,under:root),file:file),item.neuralStamp==revision {return item}
        return load(location(file,under:root),file:file)
    }
    private static func load(_ url:URL,file:URL)->Self? {
        guard let data=try? Data(contentsOf:url),let row=try? PropertyListDecoder().decode(Self.self,from:data),
              row.frames>0,!row.stamp.isEmpty,row.stamp==stamp(file),row.bpm.isFinite,(0...240).contains(row.bpm),
              row.grid.isFinite,row.grid>=0,row.grid<row.seconds,row.gain.isFinite,row.gain<=10 else{return nil}
        return row
    }
    func save(_ file:URL,under root:URL)throws {
        let url=neuralStamp==nil ? Self.location(file,under:root):Self.upgradedPath(file,under:root)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        try encoder.encode(self).write(to:url,options:.atomic)
    }
    init(pcm:AVAudioPCMBuffer,stamp:String,tempoHint:Double,keyHint:String){
        self.stamp=stamp;frames=Int(pcm.frameLength)
        let measured=beatGrid(pcm)
        // Fast hi-hats and syncopation can make a 90 BPM groove test
        // stronger at 135. Trust the tag only if transients also support it.
        if (60...200).contains(tempoHint),abs(measured.0-tempoHint)>0.65 {
            let verified=refinedGrid(pcm,tempoHint,0,strict:true)
            (bpm,grid)=verified.0>0 ? verified:measured
        } else {(bpm,grid)=measured}
        key=keyHint.isEmpty ? TonalEstimate.key(pcm):keyHint
        loudness=pcm.sourceLUFS;gain=pcm.trackGainDB
        opening=entrance(pcm,bpm,grid)
        phrases=PhraseMap(pcm,bpm:bpm,grid:grid)
        energy=Self.drive(pcm)
    }
    // Relative level of the moving bass and attacks, after loudness matching.
    private static func drive(_ pcm:AVAudioPCMBuffer)->Double {
        guard let p=pcm.floatChannelData else{return 0}
        var lows=0.0,air=0.0,total=0.0,lp=0.0,last=0.0
        let length=Int(pcm.frameLength)
        for i in stride(from:0,to:length,by:5) {
            let x=0.5*Double(p[0][i]+p[1][i])
            lp+=0.105*(x-lp);lows+=lp*lp;air+=(x-last)*(x-last);total+=x*x;last=x
        }
        guard total>0 else{return 0}
        return clamp(0.46*sqrt(lows/total)+0.50*sqrt(air/total)+1.65*sqrt(total*5/Double(length)))
    }
}

private enum TonalEstimate {
    // 72 equal-tempered resonators. Average pitch classes across different
    // sections so a track's intro alone cannot decide the key.
    static func key(_ pcm:AVAudioPCMBuffer)->String {
        guard let p=pcm.floatChannelData else{return ""}
        let skip=5,n=4096,span=n*skip,count=Int(pcm.frameLength)
        guard count>=span else{return ""}
        var chroma=[Double](repeating:0,count:12)
        let coefs=(24..<96).map{ note -> Double in
            let hz=440.0*pow(2.0,Double(note-69)/12.0)
            return 2*cos(2*pi*hz*Double(skip)/rate)
        }
        let window=(0..<n).map{0.5-0.5*cos(2*pi*Double($0)/Double(n-1))}
        let samples=min(112,max(1,count/span))
        var x=window
        for k in 0..<samples {
            let first=Int((Double(k)+0.5)/Double(samples)*Double(count-span))
            for j in 0..<n {
                let i=first+j*skip
                x[j]=Double(p[0][i]+p[1][i])*window[j]
            }
            var local=[Double](repeating:0,count:12)
            for (j,c) in coefs.enumerated() {
                var q1=0.0,q2=0.0
                for s in x {let t=c*q1-q2+s;q2=q1;q1=t}
                let amplitude=sqrt(max(0,q1*q1+q2*q2-c*q1*q2))
                local[j%12]+=amplitude*(j>=12 && j<48 ? 1.0:0.48)
            }
            let average=local.reduce(0,+)/12,peak=local.max() ?? 0
            if peak>1 && peak>average*1.35 {
                for j in 0..<12 {chroma[j]+=max(0,local[j]-average*0.65)/peak}
            }
        }
        let mean=chroma.reduce(0,+)/12
        guard mean>0.01 else{return ""}
        let major=[6.35,2.23,3.48,2.33,4.38,4.09,2.52,5.19,2.39,3.66,2.29,2.88]
        let minor=[6.33,2.68,3.52,5.38,2.60,3.53,2.54,4.75,3.98,2.69,3.34,3.17]
        let notes=["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
        var best=0.0,key=""
        for (m,model) in [major,minor].enumerated() {
            let avg=model.reduce(0,+)/12
            let norm=sqrt(model.reduce(0){$0+pow($1-avg,2)}*chroma.reduce(0){$0+pow($1-mean,2)})
            guard norm>0 else{continue}
            for root in 0..<12 {
                var score=0.0
                for i in 0..<12 {score+=(model[i]-avg)*(chroma[(i+root)%12]-mean)}
                if score/norm>best {best=score/norm;key=notes[root]+(m==1 ? "m":"")}
            }
        }
        return best>=0.4 ? key:""
    }
}
