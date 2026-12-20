import AVFoundation
import AppKit

enum BeatFXCheck {
    static func run(){
        let unit=BeatFX()
        typealias LR=SIMD2<Float>
        precondition(!unit.begin(1))
        var combos=0,seconds=0.0,worst=0.0
        for mode in BeatEffect.allCases where mode != .echo {
            for division in mode.choices.indices {
                let config=FXSelection(mode:mode,division:division,amount:75)
                let word=config.packet(beat:0.5,grid:0.1)
                unit.publish(word)
                combos+=1
                precondition(unit.begin(UInt64(combos+1)))
                var delta:Float=0
                let start=ProcessInfo.processInfo.systemUptime
                for j in 0..<50000 {
                    let input=LR(Float(j%250)/700-0.1,Float(j%113)/551-0.1)
                    let out=unit.process(input,at:j)
                    precondition(out.x.isFinite && out.y.isFinite && abs(out.x)<2 && abs(out.y)<2)
                    delta+=abs(out.x-input.x)+abs(out.y-input.y)
                }
                let time=ProcessInfo.processInfo.systemUptime-start
                seconds+=time;worst=max(worst,time)
                precondition(delta>2)
                unit.publish(0)
                precondition(unit.begin(UInt64(combos+1)))
                for j in 0..<180 {let sample=unit.process(.zero,at:j);if j>=127 {precondition(sample == .zero)}}
                precondition(!unit.begin(UInt64(combos+1)))
            }
        }
        let x=LR(0.5,0)
        unit.publish(FXSelection(mode:.dub,division:1,amount:75).packet(beat:0.5,grid:0))
        precondition(unit.begin(100))
        var first = -1,second = -1
        for j in 0...23000 {
            let v=unit.process(j==0 ? x:.zero,at:j)
            if j>0 && first<0 && abs(v.x)>0.01 {first=j}
            if second<0 && abs(v.y)>0.01 {second=j}
        }
        precondition(first==11025 && second==22050)
        precondition(unit.begin(101))
        for j in 0...23000 {precondition(unit.process(.zero,at:j) == .zero)}
        unit.publish(FXSelection(mode:.gate,division:3,amount:75).packet(beat:0.5,grid:0.1))
        precondition(unit.begin(102))
        for origin in [4410,4410+22050,4410+22050*128] {
            precondition(unit.process(x,at:origin)==x)
            precondition(unit.process(x,at:origin+16000) == .zero)
        }
        unit.publish(FXSelection(mode:.space,division:2,amount:60).packet(beat:0.5,grid:0))
        precondition(unit.begin(102))
        var previous=x
        for i in 0..<1024 {
            let next=unit.process(x,at:4410+i)
            precondition(abs(next.x-previous.x)<0.01)
            previous=next
        }
        print("FX checks •",combos,"settings, no stale returns, gate at 128 beats, changes and exact repeats",first,second)
        print("FX cost including input and checks • aggregate",seconds,"s for",Double(combos)*50000/rate,"s, slowest 50k frames",worst)
    }
}

extension Booth {
    // A single unbroken offline render. The same strip gestures used by
    // the Mac and iPad operate on the real playing source between blocks.
    func checkFXAudio(_ shot:(NSView,String)->Void)throws {
        let deck=decks[0]
        guard !engine.isRunning,deck.duration>50 else{throw BuildFailure("Load a longer source for the FX comparison")}
        let buffer=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:512)!
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:512)
        engine.mainMixerNode.outputVolume=0.82
        try engine.start()
        defer{engine.stop()}
        cross=0;levels()
        var settings=stereo.settings;settings[AVLinearPCMIsNonInterleaved]=false
        let file=try AVAudioFile(forWriting:URL(fileURLWithPath:"Previews/Beat FX.wav"),settings:settings)
        let unit=deck.beat
        let length=Int((unit*8*rate).rounded())
        deck.seek(min(deck.cue,deck.duration-unit*72),play:true)
        var peak:Float=0
        for i in -1..<BeatEffect.allCases.count {
            if i>=0 {
                let fx=BeatEffect(rawValue:i)!
                selectFX(0,mode:fx)
                deck.fxAmount=fx == .gate ? 75:fx == .crush ? 55:47
            }
            if i==3 {shot(self,"BeatFX")}
            print(i<0 ? "DRY":deck.fx.mode.name,"from",Double(file.length)/rate)
            var remaining=length,energy=0.0
            while remaining>0 {
                let count=min(remaining,512)
                if i>=0,remaining<length/10 {deck.fxAmount=0}
                let status=try engine.renderOffline(AVAudioFrameCount(count),to:buffer)
                guard status == .success,buffer.frameLength==count else{throw BuildFailure("Offline beat FX render failed")}
                let high=stereoPeak(buffer)
                guard high.isFinite,high<1 else{throw BuildFailure("FX level")}
                peak=max(peak,high)
                energy+=Double(high)
                try file.write(from:buffer)
                remaining-=count
            }
            guard energy>2 else{throw BuildFailure("Silent FX block")}
        }
        print("FX master",Double(file.length)/rate,"seconds, peak",peak,"missed",deck.stems.missed)
    }
}
