import AVFoundation
import AudioToolbox

/// Pitch a stereo excerpt without changing the source timeline. Call on a
/// preparation queue only. This engine never starts a hardware output.
func pitchedRegion(_ pcm:AVAudioPCMBuffer, from:Int, count:Int, cents:Double)->AVAudioPCMBuffer? {
    let format=pcm.format
    let frames=Int(pcm.frameLength)
    guard cents.isFinite,abs(cents)<=1200,from>=0,from<frames,
          count>0,count<=frames-from,format.sampleRate==44100,
          !format.isInterleaved,format.channelCount==2,
          let input=pcm.floatChannelData,
          let output=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count)),
          let dest=output.floatChannelData else{return nil}
    output.frameLength=output.frameCapacity
    if abs(cents)<0.01 {
        for ch in 0...1 {dest[ch].update(from:input[ch]+from,count:count)}
        return output
    }

    // Check availability before constructing AVFAudio nodes (e.g. headless test
    // hosts without registered Core Audio components). Let the caller fall back.
    var description=AudioComponentDescription(componentType:kAudioUnitType_FormatConverter,
        componentSubType:kAudioUnitSubType_NewTimePitch,componentManufacturer:kAudioUnitManufacturer_Apple,
        componentFlags:0,componentFlagsMask:0)
    guard AudioComponentFindNext(nil,&description) != nil else{return nil}
    let engine=AVAudioEngine()
    let player=AVAudioPlayerNode(),pitch=AVAudioUnitTimePitch()
    pitch.rate=1
    pitch.pitch=Float(cents)
    pitch.overlap=8
    engine.attach(player);engine.attach(pitch)
    engine.connect(player,to:pitch,format:format)
    engine.connect(pitch,to:engine.mainMixerNode,format:format)
    let block=2048
    guard let chunk=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(block)),
          let rendered=chunk.floatChannelData else{return nil}
    do {
        try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:AVAudioFrameCount(block))
        try engine.start()
        defer {engine.stop()}

        // Seed analysis windows from real neighboring audio and trim off both
        // the warm-up and any latency the AU reports for its offline mode.
        let latency=Int((pitch.auAudioUnit.latency*format.sampleRate).rounded())
        let warm=4*block
        let discard=warm+latency
        let total=discard+count
        let padded=total+warm
        guard padded<Int(UInt32.max),
              let context=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(padded)),
              let temporary=context.floatChannelData else{return nil}
        context.frameLength=context.frameCapacity
        let head=max(0,warm-from),first=max(0,from-warm)
        let available=min(padded-head,frames-first)
        for ch in 0...1 {
            let out=temporary[ch]
            out.update(repeating:0,count:head)
            (out+head).update(from:input[ch]+first,count:available)
            (out+head+available).update(repeating:0,count:padded-head-available)
        }
        player.scheduleBuffer(context)
        player.play()
        var cursor=0,retries=0
        while cursor<total {
            let needed=min(block,total-cursor)
            let status=try engine.renderOffline(AVAudioFrameCount(needed),to:chunk)
            if status == .cannotDoInCurrentContext && retries<3 {retries+=1;continue}
            guard status == .success,chunk.frameLength>0 else{return nil}
            let received=Int(chunk.frameLength)
            guard received<=needed else{return nil}
            let skip=max(0,discard-cursor)
            if skip<received {
                for ch in 0...1 {
                    (dest[ch]+(cursor+skip-discard)).update(from:rendered[ch]+skip,count:received-skip)
                }
            }
            cursor+=received
            retries=0
        }
        return output
    } catch {return nil}
}
