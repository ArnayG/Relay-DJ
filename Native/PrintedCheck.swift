import AVFoundation
import Synchronization

// --check --printed-entry runs in a disposable, muted booth before library prep.
// A dry track exists only on the left. An early right-channel marker can
// reach the program tap only through the scheduled print, not a fader update.
private final class PrintedProbe:Sendable {
    let marker=Atomic<Bool>(false)
    func capture(_ pcm:AVAudioPCMBuffer) {
        guard let right=pcm.floatChannelData?[1] else{return}
        for j in 0..<Int(pcm.frameLength) where abs(right[j])>0.02 {
            marker.store(true,ordering:.releasing)
            return
        }
    }
}

extension Booth {
    func checkPrintedEntry() throws {
        func check(_ ok:Bool,_ reason:String)throws {
            if !ok {throw BuildFailure("Printed entry • "+reason)}
        }
        let a=decks[0],b=decks[1],probe=PrintedProbe()
        try check(CommandLine.arguments.contains("--check") && !engine.isRunning &&
                  decks.allSatisfy{$0.track.file==nil && !$0.running},"requires fresh demo decks")
        engine.mainMixerNode.outputVolume=0
        program.safetyTrim.installTap(onBus:0,bufferSize:1024,format:stereo){pcm,_ in probe.capture(pcm)}
        defer {program.safetyTrim.removeTap(onBus:0)}
        for d in decks {
            d.buffer.floatChannelData![1].update(repeating:0,count:Int(d.buffer.frameLength))
            d.keyLock=false;d.speed.rate=1
        }
        cross=0;levels()
        try check(ready(),"audio device unavailable")
        a.seek(a.cue,play:true)
        Thread.sleep(forTimeInterval:0.2)
        let initial=b.position
        b.speed.rate=0.97
        func arm() throws -> Edit {
            let source=SongSide(a)
            var target=SongSide(b)
            target.speed=1
            guard let edit=Edit(prepared:source,next:target,style:18,
                                exit:a.position+0.30+4*a.beat,hit:b.cue) else {
                throw BuildFailure("No room for marker")
            }
            let clip=try edit.render()
            let right=clip.floatChannelData![1]
            for j in Int(0.085*rate)..<Int(0.160*rate) {
                right[j]=0.18*Float(sin(2*pi*750*Double(j)/rate))
            }
            try check(armPrinted(edit,clip,to:1),"unable to schedule")
            return edit
        }
        _=try arm();cancel()
        Thread.sleep(forTimeInterval:0.6)
        try check(a.running && !b.running && b.speed.rate==0.97 && abs(b.position-initial)<0.001 &&
                  b.programGain==0 && !probe.marker.load(ordering:.acquiring),"pre-entry cancellation leaked")
        for fraction in [0.49,0.51] {
            let edit=try arm()
            guard let start=auto?.at else{throw BuildFailure("Missing printed handoff")}
            // Stall the AppKit thread through the complete takeover envelope.
            Thread.sleep(forTimeInterval:max(0,start-clock+0.26))
            try check(a.programGain==0 && b.programGain>0.7 && b.renderPosition>0.10,
                      "audio transfer needs a UI tick")
            let deadline=clock+4
            while b.renderPosition<edit.duration*fraction && clock<deadline {
                Thread.sleep(forTimeInterval:0.002)
            }
            try check(probe.marker.load(ordering:.acquiring),"initial marker missing on program bus")
            probe.marker.store(false,ordering:.releasing)
            let position=b.position,time=b.renderPosition
            try check(abs(time/edit.duration-fraction)<0.01,"missed cancellation window")
            cancel()
            if fraction<0.5 {
                try check(a.running && !b.running && a.programGain>0.7 && b.programGain==0 &&
                          b.speed.rate==0.97 && abs(b.position-initial)<0.001,"lost outgoing handoff")
            } else {
                try check(!a.running && b.running && b.speed.rate==1 && b.programGain>0.7 &&
                          b.renderPosition>=time && abs(b.position-position)<0.03,"incoming restarted")
            }
            try check(auto==nil && b.edit==nil,"stale edit")
            print("Printed marker reached program during 260 ms UI stall • cancel at",time/edit.duration,"active",active)
        }
    }
}
