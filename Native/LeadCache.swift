import AVFoundation
import Accelerate
import CryptoKit
import Darwin

/// Short, time-ordered notes, never PCM. Invalidate the sheet with the
/// master or any of the three separated files used to build it.
enum LeadCache {
    private struct Source:Decodable {
        let path:String,frames:Int,size:Int,modified:Double,sampleRate:Int,version:Int
    }
    private struct File:Codable {
        let revision:Int,frames:Int,sizes:[Int],dates:[Double],parts:Data,check:Data
    }
    static func location(_ original:URL,_ root:URL)->URL {
        let hash=SHA256.hash(data:Data(original.path.utf8)).map{String(format:"%02x",$0)}.joined()
        return root.appendingPathComponent("lead-lines/"+hash+".notes")
    }
    private static let version=2
    private static func parts(_ file:URL,_ root:URL)->[URL] {
        let base=file.lastPathComponent
        return ["stems-audio/"+base+".wav","bass-audio/"+base+".drums.wav","bass-audio/"+base+".bass.wav"].map{root.appendingPathComponent($0)}
    }
    private static func stamp(_ files:[URL])->([Int],[Double])? {
        var sizes=[Int](),dates=[Double]()
        for path in files {
            let file=URL(fileURLWithPath:path.path)
            guard let v=try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
                  let n=v.fileSize,n>0,let date=v.contentModificationDate else{return nil}
            sizes.append(n);dates.append(date.timeIntervalSince1970)
        }
        return (sizes,dates)
    }
    // Each body stores its own duration and pitch trajectory. A single
    // data object per recording keeps scanning hundreds of sidecars cheap.
    private static func pack(_ sheet:LeadSheet)->Data {
        var bytes=Data()
        func put(_ value:Int) {
            var u=Int32(value).littleEndian
            withUnsafeBytes(of:&u){bytes.append(contentsOf:$0)}
        }
        for list in [sheet.voice,sheet.keys,sheet.bass] {
            put(list.count)
            for n in list {
                put(Int((n.start*10000).rounded()));put(Int((n.end*10000).rounded()))
                put(Int((n.midi*10000).rounded()));put(Int((min(8,n.level)*1e6).rounded()))
                put(Int((n.confidence*1e5).rounded()));put(n.curve.count)
                put(n.chord.count)
                for tone in n.chord {put(Int((tone*10000).rounded()))}
                n.curve.withUnsafeBytes{bytes.append(contentsOf:$0)}
            }
        }
        return bytes
    }
    private static func unpack(_ bytes:Data,length:Double)->LeadSheet? {
        bytes.withUnsafeBytes{ (data:UnsafeRawBufferPointer)->LeadSheet? in
            var k=0
            func get()->Int {
                guard k+4<=data.count else{return -1}
                defer{k+=4}
                return Int(Int32(littleEndian:data.loadUnaligned(fromByteOffset:k,as:Int32.self)))
            }
            func read(low:Bool=false)->[LeadNote]? {
                let count=get()
                guard (0...64000).contains(count) else{return nil}
                var list=[LeadNote]()
                for _ in 0..<count {
                    let t=Double(get())/1e4,e=Double(get())/1e4,m=Double(get())/1e4
                    let power=Double(get())/1e6,c=Double(get())/1e5,n=get()
                    guard t>=(list.last?.end ?? 0),t<e,e<=length+0.001,
                          (low ? 21...52:40...85).contains(m),(0...8).contains(power),(0...1).contains(c),
                          (3...120).contains(n),k+n<=data.count else{return nil}
                    let tones=get()
                    guard (0...(low ? 0:2)).contains(tones) else{return nil}
                    var chord=[Double]()
                    for _ in 0..<tones {
                        let value=Double(get())/1e4
                        guard value>(chord.last ?? m),value<=85 else{return nil}
                        chord.append(value)
                    }
                    guard k+n<=data.count else{return nil}
                    let curve=data[k..<k+n].map{Int8(bitPattern:$0)}
                    k+=n
                    list.append(.init(start:t,end:e,midi:m,level:power,confidence:c,curve:curve,chord:chord))
                }
                return list
            }
            guard let a=read(),let b=read(),let c=read(low:true),k==data.count else{return nil}
            return LeadSheet(voice:a,keys:b,bass:c)
        }
    }
    static func read(_ file:URL,_ root:URL,frames:Int)->LeadSheet? {
        let target=location(file,root)
        guard let size=try? target.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<8*1024*1024,
              let raw=try? Data(contentsOf:target),let value=try? PropertyListDecoder().decode(File.self,from:raw),
              value.revision==version,value.frames==frames,
              let current=stamp([file]+parts(file,root)),current.0==value.sizes,current.1==value.dates,
              value.check.elementsEqual(SHA256.hash(data:value.parts)) else{return nil}
        return unpack(value.parts,length:Double(frames)/44100)
    }
    static func busy(_ root:URL)->Bool {
        let marker=root.appendingPathComponent("on-air")
        let tick=try? marker.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        return tick.map{Date().timeIntervalSince($0)<6} ?? false
    }

    /// The decoder is the deck's own raw recording, before normalisation.
    /// Never subtract stems decoded on a different sample clock.
    static func measure(_ file:URL,_ root:URL,decode:(URL)throws->AVAudioPCMBuffer)throws->LeadSheet? {
        let metadata=root.appendingPathComponent("stems-audio/"+file.lastPathComponent+".json")
        let files=parts(file,root)
        guard let json=try? Data(contentsOf:metadata),let source=try? JSONDecoder().decode(Source.self,from:json),
              source.version==1,source.path==file.path,source.frames>0,source.sampleRate==44100,
              let id=stamp([file]+files),id.0.first==source.size,abs(id.1[0]-source.modified)<0.001 else{return nil}
        if let ready=read(file,root,frames:source.frames) {return ready}
        let full=try decode(file),n=Int(full.frameLength)
        guard n==source.frames,let p=full.floatChannelData,full.format.channelCount==2,
              full.format.sampleRate==44100,!full.format.isInterleaved else{return nil}
        let tracks=try files.map{try AVAudioFile(forReading:$0)}
        guard tracks.allSatisfy({$0.length==n && $0.processingFormat==full.format}) else{return nil}
        var voice=[LeadNote](),lead=[LeadNote](),bass=[LeadNote]()
        let chunk=44100*24
        for first in stride(from:0,to:n,by:chunk) {
            if busy(root) {throw CancellationError()}
            try autoreleasepool {
                // Give the detector 1.5 s on both sides of a chunk seam.
                // Assign each note by its onset so no pickup is repeated.
                let start=max(0,first-66150)
                let length=min(n,first+chunk+66150)-start
                guard let tmp=AVAudioPCMBuffer(pcmFormat:full.format,frameCapacity:AVAudioFrameCount(length)),
                      let keys=AVAudioPCMBuffer(pcmFormat:full.format,frameCapacity:AVAudioFrameCount(length))
                else{throw CocoaError(.fileReadTooLarge)}
                keys.frameLength=keys.frameCapacity
                let a=keys.floatChannelData!,b=tmp.floatChannelData!
                func keep(_ notes:[LeadNote],in bank:inout [LeadNote]) {
                    for note in notes where note.start*44100>=Double(first)-0.01 &&
                        note.start*44100<Double(first+chunk)-0.01 && note.start+0.00001>=(bank.last?.end ?? 0) {
                        bank.append(note)
                    }
                }
                for c in 0...1 {a[c].update(from:p[c]+start,count:length)}
                for (j,input) in tracks.enumerated() {
                    input.framePosition=AVAudioFramePosition(start)
                    try input.read(into:tmp,frameCount:tmp.frameCapacity)
                    guard tmp.frameLength==tmp.frameCapacity else {throw CocoaError(.fileReadCorruptFile)}
                    if j==0 {keep(LeadTracker.follow(tmp,origin:Double(start)/44100),in:&voice)}
                    for c in 0...1 {vDSP_vsub(b[c],1,a[c],1,a[c],1,vDSP_Length(length))}
                }
                keep(BackingRiff.follow(tmp,origin:Double(start)/44100,bass:true),in:&bass)
                keep(BackingRiff.follow(keys,origin:Double(start)/44100),in:&lead)
            }
        }
        guard let check=stamp([file]+files),check==id else{return nil}
        let data=pack(.init(voice:voice,keys:lead,bass:bass))
        guard let sheet=unpack(data,length:Double(n)/44100) else{throw CocoaError(.fileReadCorruptFile)}
        let payload=File(revision:version,frames:n,sizes:id.0,dates:id.1,parts:data,check:Data(SHA256.hash(data:data)))
        let path=location(file,root)
        try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
        try PropertyListEncoder().encode(payload).write(to:path,options:.atomic)
        return sheet
    }
    static func run(_ inputs:[String],root:URL,decode:(URL)throws->AVAudioPCMBuffer)->Int32 {
        let dir=root.appendingPathComponent("lead-lines")
        guard !inputs.isEmpty,(try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)) != nil else{return 1}
        let fd=open(dir.appendingPathComponent(".worker").path,O_CREAT|O_RDWR,0o600)
        guard fd>=0 else{return 1}
        defer{close(fd)}
        guard flock(fd,LOCK_EX|LOCK_NB)==0 else{return 2}
        var ok=0,skips=0,failed=0
        for path in inputs {
            if busy(root) {print("Lead analysis paused for playback");return 2}
            do {
                try autoreleasepool {
                    let url=URL(fileURLWithPath:path).standardizedFileURL
                    if let line=try measure(url,root,decode:decode) {
                        ok+=1
                        if inputs.count<30 || ok%20==0 {
                            print("\(ok+skips+failed)/\(inputs.count) measured","source notes",line.voice.count,"riff attacks",line.keys.count,"bass notes",line.bass.count)
                        }
                    } else {skips+=1}
                }
            } catch is CancellationError {print("Lead analysis paused for playback");return 2}
              catch {print("Could not measure",URL(fileURLWithPath:path).lastPathComponent,error.localizedDescription);failed+=1}
            fflush(stdout)
        }
        print("Lead lines",ok,"unprepared",skips,"errors",failed)
        return failed==0 ? 0:1
    }
}
