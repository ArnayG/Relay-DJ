import AVFoundation

enum CueReturnCheck {
    static func run() throws {
        let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:8192)!
        let a=pcm.floatChannelData![0],b=pcm.floatChannelData![1]
        let copy=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:8192)!
        let left=copy.floatChannelData![0],right=copy.floatChannelData![1]
        a.update(repeating:0.26,count:8192);b.update(repeating:-0.41,count:8192)
        do {
            let input=CueReturn()
            precondition(!input.pull(left,right,256) && !input.active)
            input.send(a,b,512);input.send(a,b,512);input.send(a,b,512)
            precondition(input.pull(left,right,512) && input.active)
            precondition(left[300]==a[0] && right[300]==b[0] && left[0]<0.01)
            precondition(input.pull(left,right,512))
            precondition(input.pull(left,right,512) && !input.active)
            precondition(abs(left[0]-a[0])<0.005 && abs(right[0]-b[0])<0.005 &&
                         right[127]==0 && left[511]==0 && input.recoveries==1)
            for _ in 0..<72 {input.send(a,b,512)}
            precondition(!input.pull(left,right,512) && !input.active)
            for _ in 0..<3 {input.send(nil,nil,512)}
            precondition(input.pull(left,right,512) && left[411]==0 && right[411]==0)
        }
        // Stereo antiphase and independent sample clocks, with a partial
        // block at each wrap. Every feed should stay primed after startup.
        var runs=0
        for offset in [-0.0003,0.0,0.0003] {
            for (produce,consume) in [(256,256),(512,256),(128,470),(470,512),(512,1024)] {
                let input=CueReturn()
                var pos=0,trim=0.0,last:Float=0,active=0
                for _ in 0..<2000 {
                    trim+=Double(consume)*(1+offset)
                    while trim>=Double(produce) {
                        for j in 0..<produce {
                            a[j]=0.5*sin(Float((pos+j)%128)*Float.pi/64)
                            b[j] = -a[j]
                        }
                        pos+=produce;input.send(a,b,produce);trim-=Double(produce)
                    }
                    if input.pull(left,right,consume) {
                        active+=1
                        for j in 0..<consume {
                            precondition(abs(left[j]+right[j])<0.00001 && abs(left[j]-last)<0.032)
                            last=left[j]
                        }
                    }
                }
                precondition(input.active && input.recoveries==0 && active>1950 && input.delay<0.09)
                runs+=1
            }
        }
        print("Cue return •",runs,"clock pairs, ±300 ppm, stereo integrity, wrap, starvation and overrun passed")

        // Real Apple limiter + mixer, offline rendering only. No speakers
        // and no physical headphone device participate in this check.
        let engine=AVAudioEngine(),main=ProgramOutput()
        let player=AVAudioPlayerNode()
        main.connect(engine,allowCueReturn:true)
        guard let feed=main.roomFeed else{throw NSError(domain:"Main return unavailable",code:1)}
        engine.attach(player);engine.connect(player,to:main.mix,format:stereo)
        pcm.frameLength=8192
        a.update(repeating:0.17,count:8192);b.update(repeating:-0.28,count:8192)
        let pipe=CueReturn()
        feed.listen(pipe)
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:512)
        try engine.start()
        defer{engine.stop();feed.listen(nil)}
        engine.mainMixerNode.outputVolume=0.20
        player.scheduleBuffer(pcm,at:nil,options:.loops);player.play()
        for _ in 0..<16 {
            let status=try engine.renderOffline(512,to:copy)
            precondition(status == .success)
            _=pipe.pull(left,right,512)
        }
        print("Offline limiter •",pipe.active,pipe.recoveries,left[310],right[310])
        precondition(pipe.active && pipe.recoveries==0 &&
                     abs(left[310]-0.17)<0.002 && abs(right[310]+0.28)<0.002)
        feed.listen(nil)
        for _ in 0..<6 {
            _=try engine.renderOffline(512,to:copy)
            _=pipe.pull(left,right,512)
        }
        precondition(!pipe.active && left[400]==0 && right[400]==0)
        print("Cue return • separate from master level and disconnected when released")
        try checkBlend()
    }

    static func checkBlend() throws {
        let engine=AVAudioEngine()
        let dest=AVAudioMixerNode(),player=AVAudioPlayerNode()
        engine.attach(dest);engine.connect(dest,to:engine.mainMixerNode,format:stereo)
        let blend=HeadphoneBlend(engine,dest,0)
        engine.attach(player);engine.connect(player,to:blend.cueBus,format:stereo)
        let cue=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:2048)!
        let room=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:512)!
        let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:512)!
        cue.frameLength=2048;room.frameLength=512
        let main=room.floatChannelData!,phones=out.floatChannelData!
        main[0].update(repeating:0,count:512);main[1].update(repeating:0.4,count:512)
        cue.floatChannelData![0].update(repeating:0.4,count:2048)
        cue.floatChannelData![1].update(repeating:0,count:2048)
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:512)
        try engine.start();defer{engine.stop()}
        player.scheduleBuffer(cue,at:nil,options:.loops);player.play()
        for amount:Float in [0,0.2,0.5,0.85,1,0] {
            blend.set(amount)
            for _ in 0..<10 {
                blend.pipe.send(main[0],main[1],512)
                let status=try engine.renderOffline(512,to:out)
                precondition(status == .success)
            }
            let gains=HeadphoneBlend.gains(amount)
            let a=phones[0][400],b=phones[1][400]
            precondition(abs(a-0.4*gains.cue)<0.001 && abs(b-0.4*gains.room)<0.001)
            precondition(abs(a*a+b*b-0.16)<0.001)
        }
        precondition(HeadphoneBlend.gains(.nan).cue==1)
        print("PFL • six private mix positions including pure cue, pure room and reset passed")
    }
}
