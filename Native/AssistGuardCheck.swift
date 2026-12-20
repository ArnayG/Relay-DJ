import AVFoundation

extension Booth {
    // --check --assist-guard runs on the two initial demos, before preparing
    // the library. Simulate the transport flags without opening an output.
    func checkAssistGuard() throws {
        func expect(_ ok:Bool,_ label:String)throws {
            guard ok else{throw BuildFailure("Assist guard • "+label)}
        }
        try expect(CommandLine.arguments.contains("--check") && !engine.isRunning &&
                   decks.allSatisfy{$0.track.file==nil && !$0.running},"needs fresh demo decks")
        engine.mainMixerNode.outputVolume=0
        // Only the right channel of the drum stem plays. The underlying
        // original contains identical audio so the residual must cancel.
        func zero()->AVAudioPCMBuffer {
            let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:88200)!
            pcm.frameLength=pcm.frameCapacity
            for c in 0...1 {pcm.floatChannelData![c].update(repeating:0,count:88200)}
            return pcm
        }
        let dry=zero(),kit=zero(),voice=zero(),low=zero()
        for n in 44100..<88200 {
            let x=Float(0.16*sin(Double(n)*0.051))
            kit.floatChannelData![1][n]=x;dry.floatChannelData![1][n]=x
        }
        voice.floatChannelData![0][0]=1
        func audible(_ mask:[Double],_ t:Double=1)->Bool {
            ReceivingLevel.audible(dry,voice:voice,drums:kit,bass:low,mask:mask,at:t,seconds:0.95)
        }
        try expect(!audible([0,1,0,0],0) && audible([0,1,0,0]),"silent entry or right-only kit")
        try expect(!audible([0,0,0,1]) && !audible([1,0,0,0],0),"residual or isolated click")
        try expect(audible([1,1,1,1]) && !audible([0,1,0,0],2.2),"full mix or missing tail")
        let preview=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:44100*6)!
        preview.frameLength=preview.frameCapacity
        let p=preview.floatChannelData!
        for c in 0...1 {p[c].update(repeating:0.125,count:44100*6)}
        func inspect(_ style:Int=3)->MixInspection? {MixInspection(preview,style:style,beats:8,tail:2)}
        try expect(inspect()?.label==nil && inspect()?.profile.count==20,"level review of steady signal")
        for c in 0...1 {(p[c]+44100).update(repeating:0,count:44100)}
        try expect((inspect()?.penalty ?? 0)>5 && inspect()?.label=="Brief silence","missed internal silence")
        for c in 0...1 {(p[c]+44100).update(repeating:0.125,count:44100)}
        for c in 0...1 {(p[c]+44100*2).update(repeating:0.8,count:44100)}
        try expect(inspect()?.label=="Level rise","missed surge")
        for c in 0...1 {(p[c]+44100*2).update(repeating:0.125,count:44100)}
        for c in 0...1 {(p[c]+44100*4-18000).update(repeating:0,count:18000)}
        try expect(inspect(26)?.label==nil,"artistic break penalized")
        p[1][4000] = .nan
        try expect(inspect()==nil,"nonfinite kit accepted")
        let noVoice:[Double]=[0,1,1,1]
        let live:Set<Int>=[0,1,2,3,10,11,12,13,14,15,17,20,21,22,23]
        for to in 0...1 {
            let i=1-to,a=decks[i],b=decks[to]
            cross=Double(i);active=i;a.running=true;b.running=false
            a.volume=0.86;b.volume=0.65;levels()
            let origin=b.position
            let source=SongSide(a),target=SongSide(b)
            func edit(_ style:Int)throws->Edit {
                guard let e=Edit(prepared:source,next:target,style:style,exit:40,hit:24) else{
                    throw BuildFailure("Missing guard fixture")
                }
                return e
            }
            let printMove=try edit(18),loopMove=try edit(16),blend=try edit(3)
            let clip=try printMove.render()
            try expect(b.programGain==0 && assistIssue(to:to,route:.move(3))==nil,
                       "quiet side of crossfader wrongly blocked")
            b.volume=0.002;levels()
            try expect(!allowAssist(to:to,route:.move(3)) && message.contains("fader"),"near silent channel")
            try expect(assistIssue(to:to,route:.preview)==nil,"near silent private preview")
            b.volume=0.10;levels()
            try expect(allowAssist(to:to,route:.move(3)),"intentional low channel")
            b.volume=0;levels()
            for kind in moveNames.indices {
                style=kind;chosen=true
                try expect(!canQueue,"closed channel queued \(kind)")
                launch()
                try expect(message.contains("fader") && !isBusy && !b.running,"closed channel started \(kind)")
            }
            try expect(assistIssue(to:to,route:.preview)==nil,"pre-fader preview blocked")
            startMashup()
            try expect(!canMashup && message.contains("fader"),"closed destination in Mashup")
            try expect(!armExchange(blend,to:to) && !armPrinted(printMove,clip,to:to),"late fader closure")
            b.volume=0.65
            for masked in [a,b] {
                masked.stems.set(noVoice)
                for kind in moveNames.indices {
                    let allowed=assistIssue(to:to,route:.move(kind))==nil
                    try expect(allowed==live.contains(kind),"stem route \(kind)")
                }
                try expect(assistIssue(to:to,route:.preview) != nil,"preview reopened full mix")
                try expect(assistIssue(to:to,route:.mashup) != nil,"Mashup reopened full mix")
                for kind in [5,9,16,18,28,32] {
                    style=kind
                    try expect(!canQueue && makeEdit()==nil,"edited a masked deck")
                    launch()
                    try expect(!isBusy && message.contains("ALL"),"explicit move \(kind) ignored NO VOX")
                }
                try expect(!armPrinted(printMove,clip,to:to) && !armExchange(loopMove,to:to),"late stem change")
                try expect(masked.stems.values==noVoice,"changed the manual stem bank")
                masked.stems.set(StemRack.all)
            }
            style=0;chosen=true
            try expect(canQueue,"valid queue blocked")
            let ending=Ending(beat:a.beat,at:40,reason:"test")
            let original=QueuedMix(from:i,choice:0,kind:0,source:source,target:target,
                                   start:40-8*a.beat,ending:ending,edit:nil,loop:nil,clip:nil)
            try expect(original.moveLength=="2 bars","blend timing")
            try checkMixerTouches(original)
            var pending=original
            pending.hold=pending.phraseHold(words:[])
            guard case .ready(8,let extensionPlan)=pending.hold else{throw BuildFailure("Expected eight more bars")}
            let proposed=original.start+32*a.beat
            try expect(abs(extensionPlan.start-proposed)<0.0001,"extension time")
            let token=laterToken,first=a.position
            later=pending
            holdQueuedPhrase(token &+ 1)
            try expect(later?.start==original.start,"stale press deferred a new mix")
            a.held=original.start-1
            holdQueuedPhrase(token)
            try expect(later?.start==original.start,"deferred inside scheduling window")
            a.held=first
            holdQueuedPhrase(token);holdQueuedPhrase(token)
            try expect(later?.start==extensionPlan.start && later?.kind==0 && style==0 && chosen &&
                       a.running && !b.running && a.position==first && b.position==origin &&
                       cross==Double(i) && auto==nil && !isBusy,"hold changed playback or DJ choice")
            clearLater()
            let pinned=QueuedMix(from:i,choice:16,kind:16,source:source,target:target,
                                 start:loopMove.start,ending:ending,edit:loopMove,loop:nil,clip:nil)
            guard case .blocked=pinned.phraseHold(words:[]) else{throw BuildFailure("Loop cue moved")}
            let printed=QueuedMix(from:i,choice:18,kind:18,source:source,target:target,
                                  start:printMove.start,ending:ending,edit:printMove,loop:nil,clip:clip)
            let word=Word(word:"test",start:40+32*a.beat-0.2,end:40+32*a.beat+0.2,confidence:1)
            guard case .ready(4,let deferred)=printed.phraseHold(words:[word]) else {
                throw BuildFailure("Expected a shorter phrase before a vocal")
            }
            try expect(deferred.edit?.hit==printMove.hit && deferred.clip != nil && deferred.clip !== clip &&
                       abs(deferred.start-printMove.start-16*a.beat)<0.0001,"stale print or changed entry")
            let tail=QueuedMix(from:i,choice:2,kind:2,source:source,target:target,
                               start:a.duration-1,ending:Ending(beat:a.beat,at:a.duration-1,reason:"tail"),
                               edit:nil,loop:nil,clip:nil)
            guard case .blocked=tail.phraseHold(words:[]) else{throw BuildFailure("Held beyond EOF")}
            try expect(AssistTiming.phase("B bass · A lead",from:i)==(i==0 ? "B bass · A lead":"A bass · B lead"),
                       "reversed deck labels")
            later=QueuedMix(from:i,choice:0,kind:18,source:source,target:target,
                            start:printMove.start,ending:Ending(beat:a.beat,at:40,reason:"test"),
                            edit:printMove,loop:nil,clip:clip)
            a.stems.set(noVoice);driveLater()
            try expect(!hasLater && message.contains("ALL") && a.stems.values==noVoice,"printed fallback")
            a.stems.set(StemRack.all)
            b.stems.set([0,0,0,0])
            toggleLater()
            try expect(!hasLater && message.contains("muted"),"queued silence")
            launch()
            try expect(!isBusy && !b.running && a.running && b.position==origin &&
                       b.volume==0.65 && b.stems.values==[0,0,0,0] && cross==Double(i),"unsafe handoff")
            b.stems.set(StemRack.all);a.running=false
        }
        try expect(!engine.isRunning,"unexpected audio output")
        print("Assist guard passed • both directions, mixer recovery, armed controls, closed faders, mute masks, live routes, queued fallback, phrase hold, loop and printed rechecks")
    }

    // Send real iPad commands and exercise the shared Mac setters. Use a
    // synthetic clock for the ramp so this needs no output, sleep or timer.
    private func checkMixerTouches(_ q:QueuedMix)throws {
        func check(_ ok:Bool,_ label:String)throws {
            guard ok else{throw BuildFailure("Mixer recovery • "+label)}
        }
        let i=q.from,to=1-i,a=decks[i],b=decks[to]
        let token=laterToken,origin=a.position,cue=b.position
        let base=a.volume,receive=b.volume,oldFX=a.fx
        func send(_ name:String,_ side:Int,_ v:Double=0){
            pad.handle(PadCommand(action:name,deck:side,value:v))
        }
        searchingLater=true
        send("volume",to,0);send("cross",i,Double(to));send("tempo",i,1.19)
        try check(searchingLater && laterToken==token && b.volume==receive &&
                  cross==Double(i) && a.speed.rate==1,"preparation interrupted")
        searchingLater=false
        a.fx=FXSelection(mode:.gate,division:2,amount:0);a.fxAmount=12
        later=q
        setMixerKnob(i,2,-0.34);send("filter",to,1);send("volume",to,0)
        send("volume",i,0);send("cross",i,Double(to));send("echo",i,75);toggleFX(to)
        for action in ["sync","keySync","keyLock","cue","jogStart","loop","pad","stem","style"] {
            send(action,to,1)
        }
        send("tempoStep",to,0.0002);send("tempo",i,1.2)
        driveLater()
        try check(laterToken==token && later?.start==q.start && stillQueued(q) && !b.running &&
                  a.running && a.position==origin && b.position==cue && jog==nil && preview==nil,
                  "queued transport changed")
        try check(a.volume<base && b.volume<receive && b.volume>0.032 && a.programGain>0.25 &&
                  b.knobs[3]>0 && a.fxAmount>12 && b.fxAmount>0,"gesture silenced or ignored")
        guard let ramp=mixerReturn else{throw BuildFailure("Missing return ramp")}
        let x=cross
        driveMixerReturn(at:ramp.begin+ramp.duration/2)
        try check(abs(a.knobs[2]+0.17)<0.0001 && abs(cross-(x+Double(i))/2)<0.0001 &&
                  a.fxAmount>12 && a.fxAmount<ramp.start.channels[i].wet,"abrupt control return")
        setMixerKnob(to,1,0.2)
        driveMixerReturn(at:clock+2)
        try check(mixerReturn==nil && b.volume==receive && a.volume==base && cross==Double(i) &&
                  a.knobs==[0,0,0,0] && b.knobs==[0,0,0,0] && a.fxAmount==12 && b.fxAmount==0,
                  "second touch moved the original target")
        a.fx=oldFX;a.fxAmount=0
        a.held=q.start-1.8
        send("cross",i,Double(to));send("volume",to,0)
        try check(cross==Double(i) && b.volume==receive && mixerReturn==nil,"last-second touch")
        a.held=origin
        setMixerKnob(i,0,0.20);send("takeover",i)
        driveMixerReturn(at:clock+3)
        try check(!hasLater && mixerReturn==nil && a.knobs[0]==0.20,"return continued after takeover")
        setMixerKnob(i,0,0)
        let begin=clock
        strips=decks.map(Strip.init);deskReadyFrom=begin
        auto=(begin+1.25,8,cross,to,10)
        prepareDesk(at:begin+0.35)
        let mid=b.knobs[3],level=b.volume
        send("filter",to,-1);send("volume",to,0);send("cross",i,Double(to));send("echo",i,55)
        try check(auto?.kind==10 && mid>0 && b.knobs[3]==mid && b.volume==level &&
                  cross==Double(i) && a.fxAmount==0,"scheduled desk overridden")
        prepareDesk(at:begin+1)
        try check(b.knobs[3]>mid && b.volume<level && b.programGain==0,"incoming desk setup")
        cancel()
        try check(!isBusy && b.knobs==[0,0,0,0] && b.volume==receive && strips.isEmpty,
                  "cancel left a staged strip")
        b.volume=AssistRoute.minimumLevel
        strips=decks.map(Strip.init);deskReadyFrom=begin
        auto=(begin+1.25,8,cross,to,10)
        prepareDesk(at:begin+1)
        try check(assistIssue(to:to,route:.move(10))==nil,"desk setup muted a valid trim")
        cancel();b.volume=receive
        manual[i].bendBase=1
        try check(!canQueue,"accepted a temporary tempo bend")
        manual[i].bendBase=nil
        manual[i].roll=(0,origin,true,nil,0)
        try check(!canQueue,"accepted a held roll")
        manual[i].roll=nil
        assist=false
        send("volume",to,0);send("filter",to,-1);send("echo",i,75);send("cross",i,Double(to))
        try check(b.volume==0 && b.knobs[3]==(-1) && a.fxAmount==75 && cross==Double(to),
                  "manual controls limited")
        setMixerVolume(to,receive);setMixerKnob(to,3,0);setMixerFX(i,0);setMixerCross(Double(i))
        assist=true;active=i
    }
}
