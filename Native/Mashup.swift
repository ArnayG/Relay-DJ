import AVFoundation

// Remain on two songs, changing the arrangement every few bars. All gain
// changes go through the same isolated channels as the manual stem pads.
final class Mashup {
    struct Layer {
        var a:[Double],b:[Double],x:Double,title:String
    }
    struct Exit {let at:Double,keep:Int,frame:Layer}
    let from:Int,plan:MashupPlan,anchor:Double,pulse:Double
    let start:Layer,baseA:Double,baseB:Double,originalB:[Double]
    var exit:Exit?
    var status="Waiting for the downbeat"
    var to:Int {1-from}
    init(_ plan:MashupPlan,from:Int,anchor:Double,a:Deck,b:Deck,cross:Double){
        self.plan=plan;self.from=from;self.anchor=anchor
        pulse=a.beat/Double(a.speed.rate)
        start=Layer(a:a.stems.values,b:[0,0,0,0],x:abs(cross-Double(from)),title:"Lead")
        originalB=b.stems.values
        baseA=a.volume;baseB=b.volume
    }
    private func target(_ index:Int)->Layer {
        let v=plan.sections[index]
        let weights=[0.28,0.28,0.23,0.21]
        let rate=zip(v.b,weights).reduce(0.0){$0+$1.0*$1.1}
        return Layer(a:v.a,b:v.b,x:0.36+0.28*rate,title:v.title(reversed:from==1))
    }
    private func blend(_ left:Layer,_ right:Layer,_ fraction:Double,wide:Bool)->Layer {
        func ease(_ x:Double)->Double {let u=clamp(x);return u*u*(3-2*u)}
        if fraction<=0 {return left}
        if fraction>=1 {return right}
        let p=ease(fraction)
        var result=right
        result.x=left.x+(right.x-left.x)*p
        for i in 0..<4 {
            let center=wide ? [0.60,0.31,0.48,0.68][i]:[0.39,0.18,0.23,0.51][i]
            let length=wide ? [0.23,0.41,0.21,0.60][i]:[0.36,0.32,0.38,0.89][i]
            let progress=ease((fraction-center)/length+0.5)
            func part(_ a:Double,_ b:Double)->Double {
                if a==b {return a}
                // Do not run two lyric lines over one another. Bass shares
                // only a short equal-power handoff. Drums move on the beat.
                if i==0 {return a>b ? a+(b-a)*ease(progress*2):a+(b-a)*ease(progress*2-1)}
                return a>b ? b+(a-b)*cos(progress*pi/2):a+(b-a)*sin(progress*pi/2)
            }
            result.a[i]=part(left.a[i],right.a[i]);result.b[i]=part(left.b[i],right.b[i])
        }
        return result
    }
    func layer(at beat:Double)->Layer {
        if let exit,beat>=exit.at {
            let lead=exit.keep==from
            let full=StemRack.all,quiet=[Double](repeating:0,count:4)
            let end=Layer(a:lead ? full:quiet,b:lead ? quiet:full,x:lead ? 0:1,
                          title:lead ? "Release the lead":"Release the second song")
            return blend(exit.frame,end,(beat-exit.at)/6,wide:true)
        }
        guard beat>=0 else{return start}
        let index=plan.sections.lastIndex{Double($0.beat)<=beat} ?? 0
        let current=target(index),previous=index==0 ? start:target(index-1)
        return blend(previous,current,(beat-Double(plan.sections[index].beat))/(index==0 ? 8:2),wide:index==0)
    }
    func decide(_ side:Int,beat:Double) {
        guard exit==nil else{return}
        let bar=max(0,ceil((beat+0.18)/4)*4)
        let at=min(Double(plan.beats),bar)
        exit=Exit(at:at,keep:side,frame:layer(at:at))
    }
}

extension Booth {
    var canMashup:Bool {
        guard assist,!isBusy,!hasLater,!performingSet,loading.isEmpty,!transportHeld else{return false}
        let i=programSide,a=decks[i],b=decks[1-i]
        return assistIssue(to:1-i,route:.mashup)==nil && !b.running && a.stems.ready && b.stems.ready && a.loopStart==nil && b.loopStart==nil && DeckMatch(a,b).synced
    }
    func startMashup(){
        guard assist,!isBusy,!hasLater,!performingSet,loading.isEmpty,!transportHeld else{return}
        let i=programSide,a=decks[i],b=decks[1-i],match=DeckMatch(a,b)
        guard allowAssist(to:1-i,route:.mashup),ready() else{return}
        guard a.stems.ready,b.stems.ready else{splitDecks(waitingForParts);return}
        guard match.synced else{message="Mashup needs tempos within 6% • load a matched pick";return}
        guard canMashup else{message="Pause the incoming deck and exit both loops";return}
        stopFullAuto();clearLater();stopListen()
        if !a.running {a.toggle();active=i}
        let source=SongSide(a)
        var target=SongSide(b)
        target.speed=match.rate;target.shift=match.shift;target.locked=true
        let incoming=target,hints=CueLibrary.shared.hints(b.track)
        let manual=b.manualCue || abs(b.position-b.cue)>0.02
        job &+= 1
        let ticket=job
        rendering=true;message="Matching the two arrangements…"
        work.async {
            let plan=MashupPlan.choose(source,incoming,hints:hints,manual:manual,compatible:match.compatible)
            DispatchQueue.main.async { [weak self] in
                guard let self,self.job==ticket else{return}
                self.rendering=false
                guard self.allowAssist(to:1-i,route:.mashup) else{return}
                guard let plan,a.running,!b.running,source.pcm===a.buffer,incoming.pcm===b.buffer else{
                    self.message="No safe mashup here • cue earlier or choose a different track";return
                }
                let host=mach_absolute_time()
                let p=a.beatAtHost(host).map{a.grid+$0*a.beat} ?? a.position
                let wait=(plan.start-p)/source.speed
                guard wait>0.08 else{self.message="Phrase passed • try Mashup again";return}
                let when=host+AVAudioTime.hostTime(forSeconds:wait)
                let original=(b.position,b.speed.rate,b.speed.shift,b.keyLock)
                self.mashup=Mashup(plan,from:i,anchor:self.clock+wait,a:a,b:b,cross:self.cross)
                self.phaseLock=LivePhaseLock(to:1-i,host:when,original:original)
                self.armMatch(1-i,rate:match.rate,shift:match.shift,locked:true,delay:wait)
                b.stems.set([0,0,0,0])
                b.seek(plan.entry,play:true,at:AVAudioTime(hostTime:when))
                self.message="Mashup • both decks live • choose A or B to finish"
            }
        }
    }
    func endMashup(_ side:Int){
        guard let mix=mashup,(0...1).contains(side) else{return}
        let z=(clock-mix.anchor)/mix.pulse
        if z<0 && side==mix.from {stopMashup();return}
        mix.decide(side,beat:z)
    }
    func stopMashup(){
        guard let mix=mashup else{return}
        let waiting=clock<mix.anchor
        mashup=nil
        if waiting {abortMatch();decks[mix.to].stems.set(mix.originalB)}
        else {finishMatch()}
        releaseLivePhase(cancelled:waiting)
        active=programSide
        message=waiting ? "Mashup cancelled":"DJ control • stems held"
        levels()
    }
    func driveMashup(){
        guard let mix=mashup else{return}
        let a=decks[mix.from],b=decks[mix.to]
        let z=(clock-mix.anchor)/mix.pulse
        guard z>=0 else{
            mix.status=String(format:"Mashup in %.1f s",max(0,mix.anchor-clock));return
        }
        finishMatch();followLivePhase()
        if z>=Double(mix.plan.beats),mix.exit==nil {
            mix.decide(mix.plan.destination==0 ? mix.from:mix.to,beat:z)
        }
        if !a.running || !b.running || (mix.exit.map{z>=$0.at+6} ?? false) {
            let keep=(!a.running || !b.running) ? (a.running ? mix.from:mix.to):mix.exit!.keep
            let stop=decks[1-keep]
            stop.seek(stop.cue,play:false);releaseLivePhase();mashup=nil
            for d in decks {d.stems.set(StemRack.all)}
            a.volume=mix.baseA;b.volume=mix.baseB
            cross=Double(keep);active=keep;levels()
            message="Mashup finished on "+(keep==0 ? "A":"B")
            recommend();rank();return
        }
        let f=mix.layer(at:z)
        if let exit=mix.exit {
            mix.status="To "+(exit.keep==0 ? "A":"B")+" • "+String(max(1,Int(ceil(exit.at+6-z))))+" beats"
        }else{mix.status=f.title}
        a.stems.set(f.a);b.stems.set(f.b)
        let overlap=sin(pi*f.x)
        a.volume=min(1,mix.baseA*(1+0.17*overlap))
        b.volume=min(1,mix.baseB*(1+0.17*overlap))
        cross=mix.from==0 ? f.x:1-f.x
        levels()
    }
}
