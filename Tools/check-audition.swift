import AVFoundation
import CoreAudio

// Synthetic device snapshots only. Never enumerate, start or change a
// hardware output. The unconfigured-preview test must fail before startup.
@main struct CheckAudition {
    static func main() {
        func device(_ id:UInt32,_ uid:String,_ transport:UInt32=kAudioDeviceTransportTypeUSB,
                    source:UInt32?=2,jack:UInt32?=1)->CueRoute {
            CueRoute(id:id,uid:uid,name:"Interface",transport:transport,source:source,jack:jack)
        }
        let phones=device(3,"phones"),room=device(4,"room"),builtIn=device(5,"laptop",kAudioDeviceTransportTypeBuiltIn)
        precondition(phones.permits(phones,system:room,master:room))
        precondition(phones.permits(phones,system:builtIn,master:room))
        let usb=device(8,"USB",source:nil,jack:nil)
        precondition(usb.permits(usb,system:room,master:room))

        let disconnected=device(3,"phones",jack:0)
        precondition(!disconnected.permits(disconnected,system:room,master:room))
        let changes:[CueRoute?]=[nil,room,device(3,"replacement"),device(7,"phones"),
                                 device(3,"phones",source:3),disconnected,device(3,"phones",jack:nil)]
        for changed in changes {
            precondition(!phones.permits(changed,system:room,master:room))
        }
        let unsafe:[CueRoute?]=[nil,phones,device(3,"other"),device(7,"phones"),device(0,"unknown"),
                                device(6,""),device(6,"multi",kAudioDeviceTransportTypeAggregate),
                                device(6,"virtual",kAudioDeviceTransportTypeVirtual),
                                device(6,"unknown",kAudioDeviceTransportTypeUnknown)]
        for blocked in unsafe {
            precondition(!phones.permits(phones,system:room,master:blocked))
            precondition(!phones.permits(phones,system:blocked,master:room))
        }
        var writes=[Float]()
        let gate=CueGate(apply:{writes.append($0)}) { _ in preconditionFailure("Unexpected callback") }
        precondition(gate.level(0.35) && gate.level(.nan) && gate.level(0.35))
        gate.close();gate.close()
        precondition(!gate.level(1) && writes==[0,0.35,0,0.35,0])
        // Race a hardware change against startup and master-level updates.
        // Once a live level has closed, subsequent writes must be rejected.
        var gain=Float(1)
        let raced=CueGate(apply:{gain=$0}) { _ in preconditionFailure("Unexpected callback") }
        DispatchQueue.concurrentPerform(iterations:256) { i in
            if i==64 {raced.close()} else {_=raced.level(0.8)}
        }
        precondition(gain==0 && !raced.level(1))

        let audition=Audition()
        precondition(audition.phonesLevel==0.35 && !audition.privateSetPreview)
        audition.phonesLevel = .infinity
        precondition(audition.phonesLevel==0)
        audition.phonesLevel=1.2
        precondition(audition.phonesLevel==1)
        audition.privateSetPreview=true
        audition.stop()
        precondition(audition.privateSetPreview && audition.deviceName==nil)
        let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:2048)!
        clip.frameLength=clip.frameCapacity
        let samples=clip.floatChannelData!
        for c in 0...1 {samples[c].update(repeating:c==0 ? 0.9:-0.9,count:2048)}
        let preview=Audition.previewClip(clip)!
        precondition(preview.frameLength==clip.frameLength)
        for c in 0...1 {
            let y=preview.floatChannelData![c]
            precondition(y[0]==0 && y[2047]==0 && y[1024]==samples[c][1024])
            precondition(abs(samples[c][0])==0.9 && abs(samples[c][2047])==0.9)
            for n in 1..<2048 {precondition(abs(y[n]-y[n-1])<0.01)}
        }
        let roomMeter=ProgramOutput()
        for channel in 0...1 {
            samples[channel].update(repeating:0,count:2048)
        }
        samples[1][1023] = -1
        samples[0][32] = 0.5
        roomMeter.readPeaks(clip)
        samples[1][1023]=0; samples[0][32]=0
        roomMeter.readPeaks(clip)
        roomMeter.checkLevel(100)
        precondition(abs(roomMeter.levelDB.x+6.0206)<0.001 && roomMeter.levelDB.y==0)
        precondition(roomMeter.warningUntil==101.25)
        roomMeter.checkLevel(100.5)
        precondition(roomMeter.levelDB.y == -12)
        samples[0][14]=0.25
        roomMeter.readPeaks(clip);roomMeter.checkLevel(106)
        precondition(abs(roomMeter.levelDB.x+12.0412)<0.001 && roomMeter.levelDB.y == -96)
        for c in 0...1 {samples[c].update(repeating:c==0 ? 0.9:-0.9,count:2048)}
        samples[1][1024] = .nan
        precondition(Audition.previewClip(clip)==nil)
        samples[1][1024] = -0.9
        do {try audition.play(clip);preconditionFailure("Private playback without an output")}
        catch {precondition((error as NSError).domain=="Audition")}
        precondition(!audition.isPlaying && audition.deviceName==nil && audition.monitoring==nil && audition.privateSetPreview)

        // Stable device latency, even above the old 50 ms seek threshold,
        // must not cause repeated discontinuities. A single late tick is OK.
        var sync=CueSync(20)
        for n in 0...400 {
            let t=Double(n)/40
            let transient=n==120 ? 0.09:0
            precondition(!sync.lost(deck:20+t+0.14,cue:t-transient))
        }
        for n in 1...3 {
            precondition(sync.lost(deck:30.14+Double(n)/40,cue:9.9+Double(n)/40)==(n==3))
        }
        var hotCue=CueSync(2)
        precondition(hotCue.lost(deck:0,cue:0))
        print("Cue routing, disconnects, mute latch, preview edges, invalid samples, independent clocks and hot cue verified")
    }
}
