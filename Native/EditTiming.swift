import Foundation

/// A reproducible handoff that contains no deck objects or sample buffers.
/// 'start' and 'exit' belong to A. 'hit' is the end of the lead-in on B.
/// Store the expensive details only on the techniques that need them.
struct EditTiming:Equatable {
    indirect enum Part:Equatable {
        case singer(Double)
        case groove(BassMatch)
        case pads(PitchFingering)
        case echo(WordEcho)
    }
    let kind,bars:Int
    let start,hit:Double
    let beatA,beatB,originA,originB,rateA,rateB:Double
    let shift:Int
    let part:Part?
    var beats:Double {Double(bars*4)}
    var exit:Double {start+beats*beatA}
    var entry:Double {
        if case .groove(let bass)=part {return max(0,hit-Double(bass.period)*beatB)}
        return longOverlap(kind) ? hit-beats*beatB:hit
    }
    var turn:Double? {
        if case .singer(let t)=part {return t}
        return nil
    }
    var release:Double {
        if case .echo(let echo)=part {return echo.tail.release}
        let period:Int?
        if case .groove(let bass)=part {period=bass.period}else{period=nil}
        let meter=kind==19 ? MetricPivot(beatB*rateA/(beatA*rateB)):nil
        return start+beatA*EnvelopeTiming.voiceOut(kind,beats:beats,turn:turn,period:period,pivotStart:meter?.start)
    }
    var entrance:Double {hit+beatB*EnvelopeTiming.voiceIn(kind,beats:beats,turn:turn)}
    var pivot:Double {liveExchange(kind) ? hit-beats*0.5*beatB:hit}

    init?(_ kind:Int,_ a:ScoredSide,_ b:ScoredSide,start:Double,hit:Double,bars:Int,
          shift:Int,part:Part?=nil) {
        guard renderedMove(kind),(1...16).contains(bars),start.isFinite,hit.isFinite,
              a.known,b.known,a.speed>0,b.speed>0,a.beat>0,b.beat>0 else{return nil}
        self.kind=kind;self.bars=bars;self.start=start;self.hit=hit;self.shift=shift;self.part=part
        beatA=a.beat;beatB=b.beat;rateA=a.speed;rateB=b.speed;originA=a.grid;originB=b.grid
        guard fits(a,b,style:kind,shift:shift) else{return nil}
    }

    func fits(_ a:ScoredSide,_ b:ScoredSide,style:Int,shift:Int)->Bool {
        guard style==kind,shift==self.shift,a.grid==originA,b.grid==originB,
              a.beat==beatA,b.beat==beatB,abs(a.speed-rateA)<0.000001,abs(b.speed-rateB)<0.000001,
              start>=a.position+0.5*rateA,exit<a.length-0.01,entry>=(-0.00001),
              hit+4*b.beat+0.02<b.length else{return false}
        if longOverlap(kind) && abs(beatA/rateA-beatB/rateB)>0.002 {return false}
        if stemMove(kind) && (a.stem==nil || (kind != 30 && b.stem==nil)) {return false}
        if [19,25].contains(kind),bars==4,
           a.bassMap?.stereoReady != true || b.bassMap?.stereoReady != true || a.stem==nil || b.stem==nil {return false}
        switch part {
        case .echo(let echo):
            return kind==30 && bars==2 && abs(echo.tail.exit-exit)<0.00001 && hit==echo.hit &&
                echo.tail.attack>=start && echo.tail.stop<exit && b.stem != nil
        case .pads(let plan):
            return kind==PitchArrange.style && plan.hit==hit && b.pitchPart==plan.phrase.part &&
                plan.cue.start>=a.heardFrom && plan.cue.end<=start+4*beatA+0.00001 && a.stem?.lead != nil && b.stem?.lead != nil
        case .groove(let match):
            return kind==16 && match.valid && a.bassMap != nil && b.bassMap != nil
        case .singer(let at):
            return splitMove(kind) && abs(at)<=6 && a.bassMap?.stereoReady==true &&
                b.bassMap?.stereoReady==true && a.stem != nil && b.stem != nil
        case nil:
            return kind != 16 && kind != PitchArrange.style && !splitMove(kind)
        }
    }

    /// Allow an onset on the downbeat. Reject an unfinished lyric on
    /// either side even if a short ad-lib hides the sustained vowel.
    func clear(_ left:VocalPhrases,_ right:VocalPhrases)->Bool {
        if case .echo(let echo)=part {
            return WordEcho.Tail.read(left,at:echo.tail.exit)==echo.tail &&
                WordEcho.pattern(echo.tail,rateA:rateA,guide:right,hit:hit,rateB:rateB)==echo.taps
        }
        if splitMove(kind) {
            return !left.lyricEdge(release).breaksLine && !right.lyricEdge(entrance).breaksLine
        }
        return !left.seam(release).midLine && right.canEnter(entrance)
    }

    func resolve(_ request:EditRequest)->Edit? {
        let a=request.source,b=request.incoming
        guard !request.manual,fits(a,b,style:request.style,shift:b.shift),
              clear(VocalPhrases(a,request.wordsA),VocalPhrases(b,request.wordsB)),
              var e=Edit(prepared:a,next:b,style:kind,exit:exit,hit:hit,bars:bars) else{return nil}
        switch part {
        case .echo(let echo):e.wordEcho=echo
        case .singer(let t):e.singerTurn=t
        case .groove(let match):e.bassMatch=match
        case .pads(let plan):
            // A new grid, a new RIFF/BASS selector or a different sample
            // must never play an unpreviewed pad phrase in its place.
            guard let verified=PitchArrange.confirmed(e,automatic:true),
                  verified.cue==plan.cue,verified.taps==plan.taps,verified.page==plan.page,
                  verified.ratios==plan.ratios,verified.notes==plan.notes else{return nil}
            e.pitchPlan=plan
        case nil:break
        }
        return e
    }
}
