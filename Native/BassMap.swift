import AVFoundation
import CryptoKit

// The analysis is in source seconds. Sampling at the deck's own beat offsets
// keeps edits to a grid and tempo changes independent of this cache.
struct BassMap {
    struct Point {
        var bass:Double,onset:Double,kick:Double,pitch:Double,confidence:Double
        var brightness:Double,hats:Double,db:Double
    }
    private struct Source:Decodable {
        let path:String,modified:Double,frames:Int,sampleRate:Int,size:Int,version:Int
    }
    private let file:URL
    let frames:Int,hop:Double,stereoReady:Bool
    private let points:[UInt8]
    private static let head=48
    var duration:Double {Double(frames)/rate}

    static func read(_ original:URL,in root:URL)->Self? {
        let prefix=root.appendingPathComponent("bass-audio").appendingPathComponent(original.lastPathComponent)
        let wav=prefix.appendingPathExtension("wav")
        let map=prefix.appendingPathExtension("bass")
        guard let data=try? Data(contentsOf:map),data.count>=head+40,
              data.prefix(8).elementsEqual("RLBASS01".utf8),
              let source=decodeLocal(Source.self,at:prefix.appendingPathExtension("json")),
              source.version==1,source.sampleRate==11025,source.frames>0,source.frames<Int(UInt32.max),
              source.path==original.path,
              let attrs=try? original.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              attrs.fileSize==source.size,let date=attrs.contentModificationDate,
              abs(source.modified-date.timeIntervalSince1970)<0.001,
              let wavSize=try? wav.resourceValues(forKeys:[.fileSizeKey]).fileSize else{return nil}
        func number(_ i:Int)->UInt64 {
            data.withUnsafeBytes {UInt64(littleEndian:$0.loadUnaligned(fromByteOffset:i,as:UInt64.self))}
        }
        let step=Double(bitPattern:number(32))
        guard number(8)==source.frames,number(16)==source.size,
              abs(Double(bitPattern:number(24))-source.modified)<0.001,number(40)==wavSize,
              abs(step-55.0/2205)<1e-8,
              data.count==head+8*((source.frames+1099)/1100)+32,
              data.suffix(32).elementsEqual(SHA256.hash(data:data.dropLast(32))) else{return nil}
        let stereoReady=["bass.wav","drums.wav"].allSatisfy { ext in
            let path=prefix.appendingPathExtension(ext)
            let count=(try? path.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
            return count>=source.frames*4
        }
        return BassMap(file:wav,frames:source.frames,hop:step,stereoReady:stereoReady,points:Array(data[head..<(data.count-32)]))
    }

    @inline(__always) func sample(_ seconds:Double)->Point {
        let n=min(points.count-8,max(0,Int((seconds/hop).rounded())*8))
        func value(_ j:Int)->Double {Double(points[n+j])/255}
        let code=points[n+3]
        return Point(bass:value(0),onset:value(1),kick:value(2),
                     pitch:code==0 ? 0:16+(Double(code)-1)*0.25,
                     confidence:code==0 ? 0:value(4),
                     brightness:value(5),hats:value(6),db:90*value(7)-90)
    }

    // For synthesis only. No file access on the audio or mixer timer threads.
    // The output is at 11025 Hz and shares the deck's fixed normalization.
    func excerpt(_ side:SongSide,at seconds:Double,count:Int)->[Float]? {
        let start=Int((seconds*11025).rounded())
        guard start>=0,count>0,Int(side.pcm.frameLength)==frames,
              let f=try? AVAudioFile(forReading:file),f.processingFormat.sampleRate==11025,
              f.processingFormat.channelCount==2,start+count<=f.length,
              let b=AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(count))
        else{return nil}
        f.framePosition=AVAudioFramePosition(start)
        guard (try? f.read(into:b)) != nil,b.frameLength==count,let channels=b.floatChannelData else{return nil}
        let gain=Float(pow(10,side.pcm.trackGainDB/20))
        return (0..<count).map{channels[0][$0]*gain}
    }
}
