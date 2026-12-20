// Match Track.decodeSource() exactly, before the deck applies track gain.
// Independent MP3 decoders can disagree about leading priming samples.
import AVFoundation
import Foundation

private func decode(_ url: URL) throws -> AVAudioPCMBuffer {
    let rate=44100.0, stereo=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
    let file=try AVAudioFile(forReading:url),format=file.processingFormat
    let frames=Double(file.length)*rate/format.sampleRate
    let budget=Double(512*1024*1024)
    guard file.length>0,format.channelCount>0,frames.isFinite,frames>0,
          frames*8<=budget,Double(file.length)*Double(format.channelCount)*4<=budget,
          let source=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(file.length))
        else { throw CocoaError(.fileReadTooLarge) }
    try file.read(into:source)
    guard source.frameLength>0 else { throw CocoaError(.fileReadCorruptFile) }
    if format==stereo { return source }
    guard let converter=AVAudioConverter(from:format,to:stereo),
          let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(frames.rounded(.up))+64)
        else { throw CocoaError(.fileReadCorruptFile) }
    var sent=false,error:NSError?
    converter.convert(to:out,error:&error) { _,status in
        if sent { status.pointee = .endOfStream;return nil }
        sent=true;status.pointee = .haveData;return source
    }
    guard error==nil,out.frameLength>0 else { throw CocoaError(.fileReadCorruptFile) }
    return out
}

do {
    guard CommandLine.arguments.count==2 else { throw CocoaError(.fileReadUnknown) }
    let pcm=try decode(URL(fileURLWithPath:CommandLine.arguments[1]))
    guard let samples=pcm.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
    for side in 0...1 {
        let data=Data(bytesNoCopy:samples[side],count:Int(pcm.frameLength)*4,deallocator:.none)
        try withExtendedLifetime(pcm) { try FileHandle.standardOutput.write(contentsOf:data) }
    }
} catch {
    FileHandle.standardError.write(Data("Deck decode failed: \(error)\n".utf8))
    exit(1)
}
