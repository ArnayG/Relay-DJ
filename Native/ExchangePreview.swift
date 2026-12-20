import AVFoundation

// Offline audition of a two-deck blend. Render each side through the same
// speed/key and EQ path as its live channel. Clip time is already wall time.
extension Edit {
    func renderExchange(banks:LoopSignal?=nil)throws->AVAudioPCMBuffer {
        let loops=banks ?? LoopSignal(self)
        if isLoopExchange && loops==nil {throw BuildFailure("No clean loop available")}
        return try OfflinePair(sides:[a,b],points:[start,loops?.startB ?? (hit-beats*b.beat)],seconds:seconds,
                               label:label,edit:self,loops:loops).render()
    }
}

extension DeskPreview {
    func render()throws->AVAudioPCMBuffer {
        try OfflinePair(sides:[a,b],points:points,seconds:seconds,label:label,desk:self).render()
    }
}

private struct OfflinePair {
    let sides:[SongSide],points:[Double],seconds:Double,label:String
    var edit:Edit?,loops:LoopSignal?,desk:DeskPreview?
    func render()throws->AVAudioPCMBuffer {
        let engine=AVAudioEngine(),block=224
        let curve=edit.map{ExchangeCurve($0)}
        let graphs=[DeckTempo(),DeckTempo()],players=[AVAudioPlayerNode(),AVAudioPlayerNode()]
        let units=[AVAudioUnitEQ(numberOfBands:4),AVAudioUnitEQ(numberOfBands:4)]
        let echoes=desk==nil ? []:[AVAudioUnitDelay(),AVAudioUnitDelay()]
        let count=Int((seconds*rate).rounded())
        guard points[0] >= -0.0001,(desk != nil || points[1] >= -0.0001),count>0,count<=Int(80*rate),
              let clip=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)),
              let scratch=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(block))
        else{throw BuildFailure("Insufficient audio before "+label)}
        for i in 0...1 {
            engine.attach(players[i]);engine.attach(units[i])
            graphs[i].connect(engine,from:players[i],to:units[i],format:stereo)
            graphs[i].setLock(sides[i].locked);graphs[i].shift=sides[i].shift;graphs[i].rate=Float(sides[i].speed)
            MixerEQ.setup(units[i])
            if desk != nil {
                let echo=echoes[i]
                engine.attach(echo)
                echo.wetDryMix=0;echo.feedback=35
                echo.delayTime=clamp(0.75*sides[i].beat/sides[i].speed,0.006,2)
                engine.connect(units[i],to:echo,format:stereo)
                engine.connect(echo,to:engine.mainMixerNode,format:stereo)
            }else {engine.connect(units[i],to:engine.mainMixerNode,format:stereo)}
        }
        let output=MixerOutput(players[0],units[0],players[1],units[1],
                               glide:(sides[0].knobs.w==0,sides[1].knobs.w==0))
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:AVAudioFrameCount(block))
        try engine.start()
        defer{engine.stop()}
        let warm=block*36
        for i in 0...1 {
            let input=sides[i].pcm
            let offset=Int((points[i]*rate-(Double(warm)-graphs[i].latency*rate)*sides[i].speed).rounded())
            let n=Int(ceil(Double(count+warm)*sides[i].speed))+8192
            let prepared=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(n))!
            prepared.frameLength=prepared.frameCapacity
            let first=max(0,offset),head=max(0,-offset)
            let size=min(Int(input.frameLength)-first,n-head)
            guard size>0 else{throw BuildFailure("Not enough audio on "+label)}
            for c in 0...1 {
                let y=prepared.floatChannelData![c]
                y.update(repeating:0,count:head)
                (y+head).update(from:input.floatChannelData![c]+first,count:size)
                (y+head+size).update(repeating:0,count:n-size-head)
                if let loops,let edit {
                    let source=i==0 ? loops.left:loops.right
                    let head=Int((points[i]*rate).rounded())-offset
                    let amount=min(n-head,Int(source.frameLength))
                    guard head>=0,amount>0 else{throw BuildFailure("Loop start outside preview")}
                    (y+head).update(from:source.floatChannelData![c],count:amount)
                    let tail=head+amount
                    if i==1 && tail<n {
                        let first=Int((edit.hit*rate).rounded())
                        let take=min(n-tail,Int(input.frameLength)-first)
                        if take>0 {(y+tail).update(from:input.floatChannelData![c]+first,count:take)}
                        if tail+take<n {(y+tail+take).update(repeating:0,count:n-tail-take)}
                    }
                }
            }
            if let edit,let curve,splitMove(edit.kind) {
                try edit.printParts(prepared,side:i,first:first,head:head,count:size,startAt:points[i],curve:curve)
            }
            players[i].scheduleBuffer(prepared);players[i].play()
        }
        clip.frameLength=AVAudioFrameCount(count)
        var cursor = -warm,retries=0
        while cursor<count {
            let step=min(block,count-cursor)
            let time=(Double(cursor)+Double(step)*0.5)/rate
            if let edit,let curve {output.apply(curve.frame(time/edit.overlap))}
            else if let desk {
                let (frame,echoA,echoB)=desk.frame(time)
                output.apply(frame)
                echoes[0].wetDryMix=echoA;echoes[1].wetDryMix=echoB
            }
            let status=try engine.renderOffline(AVAudioFrameCount(step),to:scratch)
            if status == .cannotDoInCurrentContext && retries<8 {retries+=1;continue}
            guard status == .success,scratch.frameLength>0,scratch.frameLength<=step else{
                throw BuildFailure("Audio engine could not preview "+label)
            }
            let size=Int(scratch.frameLength),skip=max(0,-cursor)
            if skip<size {
                for c in 0...1 {
                    (clip.floatChannelData![c]+(cursor+skip)).update(from:scratch.floatChannelData![c]+skip,count:size-skip)
                }
            }
            cursor+=size;retries=0
        }
        return clip
    }
}
