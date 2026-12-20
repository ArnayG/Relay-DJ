import AppKit
import AVFoundation

extension Booth {
    func checkControls(){
        // Stars compare moves within a bank. Empty banks stay unmarked.
        let ratings:[(Int,Double)]=[(1,3),(3,4.1),(4,4.0),(18,3),(17,4.7),(25,2.2)]
        let sample=ratings.map{Pick(track:decks[1].track,style:$0.0,why:"test",score:$0.1,link:nil)}
        precondition(BankTips.shortlist(sample).map(\.style)==[3,4,17,25])
        precondition(BankTips.shortlist([]).isEmpty)
        let idleRect=pressRect,pressedAt=pressTime,releasedAt=releaseTime
        for event in [NSMenu.didEndTrackingNotification,NSApplication.didResignActiveNotification] {
            pressRect=R(x:2,y:3,width:20,height:20);pressTime=clock-1;releaseTime=0
            finishPress(Notification(name:event))
            precondition(releaseTime>pressTime && releaseTime>0)
            let released=releaseTime
            releaseFace();precondition(released==releaseTime)
        }
        pressRect=idleRect;pressTime=pressedAt;releaseTime=releasedAt
        let d=decks[0]
        func reset(_ x:Double,_ y:Double){
            clicks=2;down=NSPoint(x:x,y:y)
            guard let hit=hits.last(where:{$0.0.contains(down)}) else {fatalError("No hit at \(down)")}
            hit.1();drag?(down);drag=nil;clicks=1
        }
        d.speed.rate=1.12;reset(193,418);precondition(d.speed.rate==1)
        d.echo.wetDryMix=38;reset(39,350);precondition(d.echo.wetDryMix==0)
        d.volume=0.22;reset(640,360);precondition(d.volume==0.85)
        for j in 0...3 {d.knob(j,0.64);reset(583,259+Double(j)*55);precondition(d.knobs[j]==0)}
        reset(700,499);precondition(cross==0.5);cross=0;levels()
        reset(900,23);precondition(engine.mainMixerNode.outputVolume==0.45)
        engine.mainMixerNode.outputVolume=0
        let pos=d.position
        func send(_ name:String,_ v:Double=0){pad.handle(PadCommand(action:name,deck:0,value:v))}
        for mode in BeatEffect.allCases {
            let info=pad.snapshot(self).decks[0]
            precondition(info.fxLabel==mode.name && info.fxBeat==mode.choices[mode.initial])
            send("fxTime");precondition(d.fx.division==(mode.initial+1)%mode.choices.count)
            send("echo",52);precondition(d.fxAmount==52)
            reset(39,350);precondition(d.fxAmount==0)
            send("fxNext")
        }
        precondition(d.fx.mode == .echo && engine.mainMixerNode.outputVolume==0)
        send("phonesLevel",0.67)
        precondition(abs(audition.phonesLevel-0.67)<0.001 && audition.masterLevel==0)
        precondition(abs((pad.snapshot(self).phonesLevel ?? 0)-0.67)<0.001)
        reset(239,27);precondition(audition.phonesLevel==0.35 && audition.masterLevel==0)
        precondition(pad.snapshot(self).phonesMix==0)
        send("phonesMix",1)
        precondition(audition.phonesMix==0 && audition.masterLevel==0)
        audition.phonesMix=0.5
        precondition(pad.snapshot(self).phonesMix==0.5 && audition.masterLevel==0)
        audition.phonesMix = .nan
        precondition(audition.phonesMix==0)
        send("pfl")
        precondition(!audition.isPlaying && audition.monitoring==nil && audition.masterLevel==0)
        send("jogStart");send("jog",pi/2)
        precondition(abs(d.position-pos-0.45)<0.001)
        send("jog",0);pad.release()
        precondition(abs(d.position-pos)<0.001 && !d.running && jog==nil)
        send("play");send("vinyl");send("jogStart");send("jog",0.2)
        precondition(d.speed.rate>1 && d.running)
        pad.release();precondition(d.speed.rate==1 && d.running)
        send("vinyl");send("play")
        send("mode",3);send("pad",4)
        precondition(manual[0].roll != nil);pad.release()
        precondition(manual[0].roll==nil && !d.running)
        send("mode",0);d.seek(pos,play:false)
        let state=pad.snapshot(self)
        precondition(state.decks.count==2 && state.decks[0].pads.allSatisfy{$0})
        let wire=try! JSONEncoder().encode(state)
        let parsed=try! JSONDecoder().decode(PadState.self,from:wire)
        precondition(parsed.styles==moveNames)
        let plan=DeckMatch(decks[0],decks[1])
        if plan.synced && plan.rate != 1 {
            armMatch(1,rate:plan.rate,shift:plan.shift,locked:true,delay:1)
            RunLoop.current.run(until:Date().addingTimeInterval(0.22))
            driveAlignment()
            let mid=Double(decks[1].speed.rate)
            precondition(mid != 1 && mid != plan.rate)
            finishMatch()
            precondition(Double(decks[1].speed.rate)==plan.rate && decks[1].speed.shift==plan.shift)
            print("Ramp",mid,plan.rate,"keys",d.effectiveKey,decks[1].effectiveKey)
            decks[1].keyLock=false;decks[1].speed.rate=1
        }
        print("Verified double-clicks, jog behavior, controller commands, deck state and disconnect cleanup")
    }
}

extension Booth {
    func renderCheck(_ edit:Edit,_ fileName:String)throws->Float {
        let engine=AVAudioEngine(),node=AVAudioPlayerNode(),tempo=DeckTempo()
        engine.attach(node);tempo.connect(engine,from:node,to:engine.mainMixerNode,format:stereo)
        if !edit.onDeck {tempo.setLock(edit.b.locked);tempo.shift=edit.b.shift;tempo.rate=Float(edit.b.speed)}
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:1024)
        let clip=try edit.render()
        let file=try AVAudioFile(forWriting:URL(fileURLWithPath:"Previews/\(fileName).wav"),
            settings:[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:rate,AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:16])
        try engine.start();defer{engine.stop()}
        node.scheduleBuffer(clip);node.play()
        var left=Int(edit.seconds*rate),peak:Float=0
        let scratch=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:1024)!
        while left>0 {
            let status=try engine.renderOffline(AVAudioFrameCount(min(1024,left)),to:scratch)
            precondition(status == .success && scratch.frameLength>0)
            for c in 0...1 {
                let data=scratch.floatChannelData![c]
                for n in 0..<Int(scratch.frameLength) {precondition(data[n].isFinite);peak=max(peak,abs(data[n]))}
            }
            left-=Int(scratch.frameLength);try file.write(from:scratch)
        }
        return peak
    }

    // Use exactly the same cue caches, rate limits and pitch unit as the booth.
    // Render the complete overlap plus four beats of the incoming song.
    func checkPairs()throws {
        let candidates=crate.filter{$0.file != nil && (122...132).contains($0.bpm)}
        var rows=["out\tin\tstyle\tbars\tA_switch\tB_switch\tclash_seconds\tpitch_st\tB_rate\tpeak"]
        var skips=0
        for (ix,song) in candidates.prefix(14).enumerated(){
            try autoreleasepool {
                let a=decks[0],b=decks[1]
                func prepare(_ d:Deck,_ t:Track)throws{
                    let pcm=try t.decode(),(bpm,phase)=t.analysis.map{($0.bpm,$0.grid)} ?? beatGrid(pcm)
                    d.grid=phase;d.load(t.withBPM(bpm),pcm)
                    d.seek(t.analysis?.opening ?? entrance(pcm,bpm,phase),play:false)
                }
                try prepare(a,song);a.seek(a.duration*0.42,play:false)
                guard let other=candidates.dropFirst(ix+1).first(where:{t in
                    let fit=DeckMatch(a.track,speed:1,shift:0,locked:false,to:t)
                    return fit.synced && fit.compatible
                }) else{skips+=1;return}
                try prepare(b,other)
                let source=SongSide(a),match=DeckMatch(a,b)
                var target=SongSide(b)
                guard match.synced && match.compatible else{skips+=1;return}
                target.speed=match.rate;target.locked=match.locked;target.shift=match.shift
                let linesA=transcripts[song.index] ?? [],linesB=transcripts[other.index] ?? []
                guard let pair=PairPlan.choose(source,target,voiceA:linesA,voiceB:linesB,preferredExit:nil,limit:b.duration,allowLong:true,hints:CueLibrary.shared.hints(other)) else {skips+=1;return}
                let kind=pair.clash>0 ? 17:3
                let edit=Edit(prepared:source,next:target,style:kind,exit:pair.exit,hit:pair.hit,bars:pair.bars)!
                precondition(abs(edit.start+edit.beats*a.beat/2-pair.outgoingSwitch)<0.0001)
                precondition(abs(edit.hit-edit.beats*b.beat/2-pair.incomingSwitch)<0.0001)
                precondition(pair.clash<2 && abs(match.shift)<=1 && abs(a.track.bpm-b.track.bpm*target.speed)<0.001)
                let blocked=Word(word:"test",start:0,end:max(a.duration,b.duration),confidence:1)
                precondition(PairPlan.choose(source,target,voiceA:[blocked],voiceB:[blocked],preferredExit:nil,limit:b.duration,allowLong:true,hints:CueLibrary.shared.hints(other))==nil)
                let peak=try renderCheck(edit,"Pair-\(ix)")
                let columns=[song.title,other.title,edit.label,String(pair.bars),String(pair.outgoingSwitch),String(pair.incomingSwitch),String(pair.clash),String(target.shift),String(target.speed),String(peak)]
                rows.append(columns.joined(separator:"\t"))
                print(ix,columns);fflush(stdout)
            }
        }
        try rows.joined(separator:"\n").write(toFile:"Previews/PairChecks.tsv",atomically:true,encoding:.utf8)
        print("Pairs verified",rows.count-1,"declined",skips)
    }
}

extension Booth {
    func showcase(_ shot:(NSView,String)->Void)throws {
        let stage=Stage(frame:R(x:0,y:0,width:960,height:540))
        stage.booth=self;stageWords=true
        let d=decks[0],beat=d.beat
        let audio=try AVAudioFile(forWriting:dataRoot.appendingPathComponent("type.caf"),settings:stereo.settings)
        try audio.write(from:d.buffer)
        let lines=["Late train home","Catch me in the blue","I hear it twice","We stayed till morning","Two stops from home","Somewhere west"]
        let scenes=[32,36,34,37,38,35]
        allowStageSpeech=true
        var demo=[Caption]()
        for (i,line) in lines.enumerated() {
            var phrase=[Word]()
            let tokens=line.split(separator:" ")
            for (j,token) in tokens.enumerated() {
                let start=Double(i*8+j)*beat
                let end=j+1==tokens.count ? Double(i*8+8)*beat-0.42:start+beat
                phrase.append(Word(word:String(token),start:start,end:end,confidence:1))
            }
            demo.append(Caption(words:phrase))
        }
        captions[d.track.index]=demo
        let stills=CommandLine.arguments.contains("--stills")
        for i in 0..<576 {
            autoreleasepool {
                let k=i/96
                stageScene=scenes[k];stageTypography=k+1
                stage.previewTime=Double(i)*beat/12
                if !stills {shot(stage,String(format:"frameType%03d",i))}
                if i%96==50 {shot(stage,"Type\(k+1)")}
            }
        }
    }
    func checkWordplay(){
        func word(_ token:String,_ pos:Double,_ confidence:Double=1)->Word {
            Word(word:token,start:pos,end:pos+0.3,confidence:confidence)
        }
        func test(_ token:String="thunder",_ at:Double=7.1,_ confidence:Double=1,_ cover:Bool=false)->Connection? {
            var reply=[word(token,at,confidence)]
            if cover {reply.insert(word("the",at-0.31),at:0)}
            let scan=Wordplay([0:[word(token,9.7)],1:reply])
            let a=Track(title:"A",genre:"",bpm:120,file:nil,index:0)
            let b=Track(title:"B",genre:"",bpm:120,file:nil,index:1)
            return scan.best(a,b,gridA:0,gridB:0,match:DeckMatch(a,speed:1,shift:0,locked:true,to:b,keys:(0,5)),after:4,before:16,limit:10,hints:EntryHints())
        }
        let pair=test()!
        precondition(abs((pair.outTime-pair.inTime)-3)<0.0001)
        precondition(test("gonna")==nil && test("thunder",7.1,0.7)==nil)
        precondition(test("thunder",7.31)==nil && test("thunder",7.1,1,true)==nil)
    }
    func auditWordplay()throws {
        var count=0,accepted=0,rendered=0
        let all=library.compactMap{CueLibrary.shared.measured($0)}
        for (a,ga) in all {
            for (b,gb) in all where a.index != b.index {
                let fit=DeckMatch(a,speed:1,shift:0,locked:true,to:b)
                guard fit.compatible,fit.synced else{continue}
                count+=1
                guard let link=wordplay.best(a,b,gridA:ga,gridB:gb,match:fit,after:4,before:(lengths[a.index] ?? 0)-1,
                    limit:min((lengths[b.index] ?? 0)*0.6,(lengths[b.index] ?? 0)-32),hints:CueLibrary.shared.hints(b)) else{continue}
                accepted+=1
                try autoreleasepool {
                    let x=decks[0],y=decks[1]
                    x.grid=ga;x.load(a,try a.decode());x.seek(max(0,link.outTime-10),play:false)
                    y.grid=gb;y.load(b,try b.decode());y.seek(y.cue,play:false)
                    guard let actual=verifiedBridge(x,y) else{return}
                    let delta=(actual.outTime-ga)/x.beat-(actual.inTime-gb)/y.beat
                    precondition(abs(delta-delta.rounded())<0.0001)
                    chosen=false;recommend()
                    precondition(style==9 && chosenPair != nil)
                    let edit=makeEdit()!
                    precondition(edit.kind==9 && abs(edit.hit-actual.inTime)<0.001)
                    let peak=try renderCheck(edit,"Wordplay-\(rendered)")
                    precondition(peak.isFinite && peak>0 && peak<1)
                    x.seek(actual.outTime-1,play:false)
                    precondition(makeEdit()?.kind != 9)
                    print("Wordplay",rendered,a.title,b.title,actual.word,actual.outTime,actual.inTime,edit.b.speed,edit.b.shift)
                    rendered+=1
                }
            }
        }
        print("Compatible pairs",count,"timed matches",accepted,"verified clips",rendered)
    }
}
