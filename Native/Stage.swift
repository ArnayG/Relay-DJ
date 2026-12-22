// A backing track and its singer can come from different decks. Their source
// times can be unrelated even when the DJ has beat-synced both players.
struct StageRouting {
    struct Cue {
        let i:Int,now:Double
        let vocal:Int?,vocalTime:Double
        var bridge=false,playing=true
        #if !STAGE_CHECK
        // Screen-only material. The standalone routing sweep has no
        // dependency on lyric sheets or the edit planner.
        var reply:WordEcho.Reply?
        #endif

        // Preview and rendered edits already have a single mapped source.
        static func mapped(_ i:Int,_ t:Double,bridge:Bool=false,suppress:Bool=false,playing:Bool=true)->Cue {
            Cue(i:i,now:t,vocal:suppress || !playing ? nil:i,vocalTime:t,bridge:bridge,playing:playing)
        }
    }
    struct Feed {
        let backing:Double,voice:Double
        init(gain:Double,lanes:SIMD4<Double>){
            // Gate on the loudest open lane before weighting. Solo bass or
            // instrumental must still drive the clock at low fader levels.
            voice=gain*lanes.x >= 0.02 ? gain*lanes.x:0
            let open=gain*max(lanes.y,lanes.z,lanes.w) >= 0.02
            backing=open ? gain*(0.50*lanes.y+0.32*lanes.z+0.18*lanes.w):0
        }
    }
    private var clock=0,singer=0

    private func pick(_ a:Double,_ b:Double,_ current:Int,_ preferred:Int?)->Int? {
        guard a>0 || b>0 else{return nil}
        if let i=preferred,(i==0 ? a:b)>0 {return i}
        // A little hysteresis keeps both pictures and text steady at centre.
        if current==0 {return b>a*1.10 ? 1:0}
        return a>b*1.10 ? 0:1
    }

    mutating func select(_ a:Feed,_ b:Feed,
                         exchange:(to:Int,progress:Double,kind:Int)?=nil,
                         heard:(Int)->Double)->Cue {
        var rhythm:Int?,lead:Int?
        if let e=exchange {
            let turn=e.progress<0.5 ? 1-e.to:e.to
            switch e.kind {
            case 32,33:
                // Drum Relay and Hook Reveal move whole parts independently.
                break
            case 34,35:
                // A bass reply or drum fill can briefly overpower the main
                // rhythm on each eighth. Hold the phrase until the real turn.
                rhythm=turn
            default:
                // Conventional EQ moves keep their planned pivot. Stacked
                // Drop holds the old lead after the kick has switched.
                rhythm=turn
                // Keep text on A for a stacked drop until the mid EQ
                // hands over. A filter cut hands over just before halfway.
                if e.kind==20 {lead=e.progress<0.74 ? 1-e.to:e.to}
                else if e.kind==22 {lead=e.progress<0.472 ? 1-e.to:e.to}
                else {lead=turn}
            }
        }
        let backing=pick(a.backing,b.backing,clock,rhythm)
        let vocal=pick(a.voice,b.voice,singer,lead)
        if let vocal {singer=vocal}
        // A cappella is a valid solo. Full silence holds the previous shot.
        clock=backing ?? vocal ?? clock
        let now=heard(clock)
        let at=vocal.map{$0==clock ? now:heard($0)} ?? now
        return Cue(i:clock,now:now,vocal:vocal,vocalTime:at,playing:backing != nil || vocal != nil)
    }
}

#if !STAGE_CHECK
import AppKit
import AVFoundation

/// Audience projection. Visual transport follows the rhythm deck while the
/// caption clock follows whichever vocal is actually on the master bus.
final class Stage:NSView {
    weak var booth: Booth?
    let led=LEDWall()
    var auxiliary=false
    var previewCompanion=false
    private var lensSetting:Double?
    private(set) var ledFrames=0
    func resetProjection(){
        lastPhrase="";shot=nil
        videoCache.removeAll(keepingCapacity:true)
        needsDisplay=true
    }
    var previewTime:Double?
    private(set) var filmProofFrames=0
    private(set) var spliceFrames=0
    var previewWord:String?
    var previewMix:(kind:Int,progress:Double)?
    var previewIncomingTime:Double?
    var previewPair:Edit?
    private(set) var pairFrames=0
    private(set) var diveProofFrames=0
    private(set) var letteredFrames=0
    var videoCache=[String:(String?,Double?,VideoCue)]()
    var filmVersion = -1
    var previousProgram:Int?
    var shot:VJShot?
    private var lastPhrase = "", autoScene=5
    private var lastGroup=SceneGroup.all
    private var themeTrack = -1,themeStart=0
    private var routing=StageRouting()
    private var history=[Double](repeating:0.24,count:40)
    private var sampleTime=0.0
    private var lastTime=0.0, travel=0.0, envelope=0.0
    let moments=LyricMoments()
    let webStage=ThreeStage()
    override var isOpaque:Bool {false}

    private func glow(_ ctx:CGContext, _ radius:Double, _ tint:C, _ alpha:Double) {
        let colors = [tint.withAlphaComponent(alpha).cgColor,
                      tint.withAlphaComponent(alpha*0.45).cgColor,
                      tint.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient=CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB),
                                      colors:colors,locations:[0,0.46,1]) else {return}
        ctx.drawRadialGradient(gradient,startCenter:.zero,startRadius:0,
                               endCenter:.zero,endRadius:radius,options:[])
    }

    override func draw(_ dirtyRect:R){
        NSGraphicsContext.current?.cgContext.clear(bounds)
        guard let b=booth,let g=NSGraphicsContext.current?.cgContext else{return}
        guard bounds.width>0,bounds.height>0 else{return}
        let clock=previewTime ?? b.clock, dt=clamp(clock-lastTime,0,0.08)
        lastTime=clock
        let cue=source(b),deck=b.decks[cue.i]
        let sheetTime=cue.vocal.map{b.pendingLyricClock(b.decks[$0].track).raw(cue.vocalTime)} ?? cue.vocalTime
        let projected=cue.vocal.flatMap{b.projectorLines(b.decks[$0].track.index)}
        let reply=cue.reply.flatMap{answer in
            let from=answer.onSource ? cue.i:1-cue.i
            return answer.line(b.projectorLines(b.decks[from].track.index),over:projected,at:cue.now,sheetTime:sheetTime)
        }
        let wordsAt=reply==nil ? sheetTime:cue.now
        let bands=b.spectra[cue.i].at(cue.now)
        let low=clamp(bands.z*5.8),mid=clamp(bands.y*6),high=clamp(bands.x*16)
        let playing=cue.playing
        let energy=playing ? clamp(0.48*low+0.32*mid+0.20*high):0
        let count=max(0,(cue.now-deck.grid)/deck.beat)
        let reduced=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let target=Double(b.filmFinish.rawValue)
        if let previous=lensSetting,previewTime==nil,!reduced,abs(previous-target)>0.001 {
            lensSetting=target+(previous-target)*exp(-dt*10)
        } else {lensSetting=target}
        // Fast attack, slower release. Clock the accents from actual playback,
        // keeping phase intact through tempo changes, pauses and hot cues.
        envelope += (energy-envelope)*(1-exp(-dt*(energy>envelope ? 34:6)))
        let kick=playing && !reduced && deck.track.bpm>0 ? exp(-6*(count-floor(count)))*(0.25+0.75*low):0
        if playing && !reduced {travel+=dt*(0.74+envelope*1.32+kick*1.6)}
        let t=travel, pulse=reduced ? 0:envelope*0.09+kick*0.16
        let cross=b.cross
        // Sweep the hue via violet during the handoff to keep the middle saturated.
        let hue=0.534+0.46*cross
        func pigment(_ delta:Double,_ saturation:Double)->C {
            let h=(1+hue+delta).truncatingRemainder(dividingBy:1)
            let tint=C(calibratedHue:h,saturation:saturation,brightness:1,alpha:1)
            return tint.usingColorSpace(.sRGB) ?? tint
        }
        let main=pigment(0,0.95), edge=pigment(0.123-0.215*cross,0.94), ice=pigment(0,0.25)
        let unit=Double(min(bounds.width/1.45,bounds.height))/720
        g.saveGState()
        defer{g.restoreGState()}
        g.translateBy(x:bounds.midX,y:bounds.midY)
        g.scaleBy(x:unit,y:unit)
        let bar=Int(count/4)
        let directed=b.stageScene==0 && VideoCue.supports(b.stageGroup)
        if directed {FilmLibrary.shared.refresh()}
        let currentFilm=directed ? videoCue(deck.track).film:nil
        let custom=currentFilm != nil
        let drop=directed && !reduced ? b.dropPad(cue.i).map{(deck.pads[$0]-deck.grid)/deck.beat}:nil
        let since=drop.map{count-$0} ?? -1
        let landed=since>=0 && since<16
        let phrase="\(deck.track.index)-\(bar/8)-\(landed)-\(currentFilm ?? 0)"
        if lastGroup != b.stageGroup {
            lastGroup=b.stageGroup;lastPhrase="";shot=nil
            if !lastGroup.range.contains(autoScene) {autoScene=lastGroup.range[0]}
        }
        // A mid-song load opens on its lead setting, even if the deck was
        // cued several phrases into the record. A known drop still wins.
        if b.stageGroup == .musicVideo && directed {
            if themeTrack != deck.track.index || bar/8<themeStart || lastPhrase.isEmpty {
                themeTrack=deck.track.index;themeStart=bar/8
            }
        }else{themeTrack = -1;themeStart=0}
        let prior=shot
        let planned=handoff(b,autoScene,reduced)
        // Preparing B's shot is fine. Revealing its video or title while A
        // is playing the riddle gives it away. Use the audible deck clock.
        let hold=planned.map { s in
            s.kind==PitchArrange.style && cue.i != s.to &&
                (previewPair ?? b.decks[s.to].edit)?.pitchPerformance?.singleCue==true
        } ?? false
        let transition=hold ? nil:planned
        previousProgram=b.programSide
        if let prior,planned==nil,abs(Double(prior.to)-cross)<0.04 {
            autoScene=prior.incoming;lastPhrase=phrase
        } else if phrase != lastPhrase && planned==nil {
            lastPhrase=phrase
            let previous=b.spectra[cue.i].at(max(0,cue.now-4*deck.beat))
            let seed=Double(deck.track.index)*0.754877666+Double(bar/8)*0.618033989+Double(cue.i)*0.4123
            let choice=WallScenes.select(bands,previousBass:previous.z,seed:seed,excluding:autoScene,group:b.stageGroup)
            autoScene=directed ? videoCue(deck.track).scene(b.stageGroup,phrase:bar/8-themeStart,excluding:autoScene,ordinary:choice,landed:landed):choice
        }
        if clock-sampleTime>0.052 && !reduced {
            sampleTime=clock;history.removeLast();history.insert(0.2+0.52*mid+0.28*low,at:0)
        }
        let automatic=b.stageScene==0
        let scene=automatic ? autoScene:b.stageScene
        let dive=transition.flatMap { shot -> VJShot? in
            guard directed,!reduced,shot.outgoing == -5,shot.incoming==33,
                  DakitiFootage.installed,b.decks[shot.to].track.song.record=="badshah|players",
                  shot.manual || shot.kind==3 || shot.kind==23 else{return nil}
            return shot
        }
        let pairShot=transition.flatMap { shot -> Edit? in
            guard directed,!reduced,let e=previewPair ?? b.decks[shot.to].edit,
                  (e.tunak && shot.incoming == -6) || (e.holi && shot.incoming == -7) else{return nil}
            return e
        }
        let width=Double(bounds.width)/unit, height=Double(bounds.height)/unit
        let frame=VJFrame(g:g,width:width,height:height,t:t,pulse:pulse,
                          low:low,mid:mid,high:high,cross:cross)
        // A crossfade between two live decks has two local beat clocks.
        // A rendered clip already has the source mapping performed in source().
        let dual=transition.map{b.decks[$0.to].edit==nil && b.decks.allSatisfy{$0.running}} ?? false
        func pictureTime(_ side:Int)->Double {
            if let s=transition,side==s.to,let at=previewIncomingTime {return at}
            if side==cue.i {return cue.now}
            if let s=transition,let e=previewPair ?? b.decks[s.to].edit {
                let z=s.position*e.beats
                if side==s.to {return e.incoming(at:z*e.unit)}
                return e.start+(e.kind==16 ? z.truncatingRemainder(dividingBy:Double(e.bassMatch?.period ?? 2)):z)*e.a.beat
            }
            return b.decks[side].heardPosition
        }
        func lighting()->FilmLamps {
            guard !reduced,b.wallProgram == .score || b.wallProgram == .curtain || b.wallProgram == .glass else{return FilmLamps()}
            if let s=transition {
                return FilmLamps(first:FilmLamp.at(s.outgoing,pictureTime(1-s.to)),
                                 second:FilmLamp.at(s.incoming,pictureTime(s.to)),position:Float(s.position))
            }
            return FilmLamps(first:FilmLamp.at(currentFilm,cue.now))
        }
        func feeds()->(LEDFeed,LEDFeed)? {
            guard let s=transition,!reduced else{return nil}
            func feed(_ side:Int)->LEDFeed {
                let d=b.decks[side],now=pictureTime(side)
                let beat=max(0,(now-d.grid)/max(0.01,d.beat))
                return LEDFeed(bands:b.spectra[side],seconds:now,beat:beat,seed:videoCue(d.track).take)
            }
            return (feed(1-s.to),feed(s.to))
        }
        // Keep uncertain raw recognition on the DJ waveform unless the DJ
        // explicitly elects to send those words to the audience as well.
        let separatelyLit = !auxiliary && b.cleanFilm && b.projectionMode != .led &&
            (previewCompanion || (b.ledWindow?.isVisible==true && b.ledWindow?.isMiniaturized != true))
        // The wall and the footage share one choice of vocalist and clock.
        // The controller can still show speech estimates in the silent gaps.
        let audience=reply.map{[$0]} ?? projected
        let lyricsEnabled=b.stageWords && !separatelyLit && (previewWord != nil || audience?.isEmpty==false)
        // An unmatched recording has no film to follow. Give its audio a
        // dedicated light performance, preserving dual-screen separation.
        let wallOnly=directed && b.stageGroup == .musicVideo && currentFilm==nil &&
            !separatelyLit && transition==nil && b.projectionMode == .follow
        let standalone=auxiliary || (automatic && b.projectionMode == .led) || wallOnly
        // Follow an authored cut all the way through in film-only mode.
        // Directed mode can replace a complete, quiet phrase with light.
        // A third screen is independent and never triggers a deck action.
        let mixLight:Double
        if standalone {mixLight=1}
        else if directed,!reduced,!separatelyLit,b.projectionMode == .directed,transition==nil {
            let windows:[[Double]]
            switch currentFilm {
            case .some(let scene): windows=LibraryFilm.authoredBreaks(scene) ?? FilmLibrary.shared.scene(scene)?.interludes ?? []
            default:
                // Tracks without a usable film get the same short lyric
                // and music interludes, alternating with the scene bank.
                let unit=floor(count/64)*64+32
                windows=[[deck.grid+unit*deck.beat,deck.grid+(unit+16)*deck.beat]]
            }
            var alpha=0.0
            for row in windows where row.count>=2 && row[0]<=cue.now && cue.now<=row[1] {
                // Protect the 450 ms of board at each end of an omitted
                // verse. Else give the rig time to travel across the shot.
                let missing=row.count>2 && row[2]==1
                let duration=missing ? min(0.45,max(0.29,deck.beat)):min(0.98,max(0.5,1.56*deck.beat))
                let f=clamp(min(cue.now-row[0],row[1]-cue.now)/duration)
                alpha=max(alpha,f*f*(3-2*f))
            }
            mixLight=alpha
        } else {mixLight=0}
        // The pictures dissolve together. Give the current word to one
        // renderer at a time so two type treatments never fight for it.
        let showLyrics=lyricsEnabled && mixLight<0.48
        func paintLight(_ alpha:Double)->Bool {
            let voice=cue.vocal
            let printed=alpha<1 && currentFilm.flatMap{FilmLibrary.shared.scene($0)}?.printedWords==true
            let words=lyricsEnabled && alpha >= (printed ? 0.96:0.48) && playing && previewWord==nil
                ? audience:nil
            let tunak=voice.map{b.decks[$0].track.song.record==TunakPivot.record} ?? false
            var title=words.flatMap{LEDPhrase.read($0,at:wordsAt,tunak:tunak)}
            if reply != nil,let answer=cue.reply,!reduced {
                title?.opacity *= Float(0.81+answer.accent*0.4)
            }
            if let shot=transition,let e=pairShot,title != nil {
                // These two cuts hand over the vocal before the fader
                // midpoint. Finish the word in the outgoing light.
                let beat=shot.position*e.beats
                let out=e.tunak ? TunakPivot.vocalOut(e):4
                let first=e.holi ? 8.55:6.72
                let x=clamp((voice==shot.to ? beat-first:out-beat)/0.53)
                title?.opacity *= Float(x*x*(3-2*x))
            }
            let ok=led.draw(frame,track:deck.track.index,seed:videoCue(deck.track).take,clock:cue.now,beat:count,
                phrase:title,bands:b.spectra[cue.i],beatLength:deck.beat,program:b.wallProgram,
                transition:transition,lamps:lighting(),feeds:feeds(),reduced:reduced,offline:previewTime != nil,
                pressure:b.audioWatch.pressure(clock),opacity:alpha)
            if ok && previewTime != nil {ledFrames+=1;if title != nil {letteredFrames+=1}}
            return ok
        }
        if mixLight>=1 && paintLight(1) {return}
        if standalone {
            // Low-power fallback when the GPU or a frame is unavailable.
            box(R(x:-width/2,y:-height/2,width:width,height:height),color(0x04040a))
            if lyricsEnabled,let lines=audience {
                frame.captions(lines,at:wordsAt,reduced:reduced,accent:false,style:b.stageTypography,beat:count,scene:17)
            }
            return
        }
        func hasCaption() -> Bool {
            guard showLyrics else{return false}
            if previewWord != nil {return true}
            guard playing,let lines=audience else{return false}
            return Caption.current(lines,at:wordsAt,hold:0.42) != nil
        }
        var filmOwnsLyrics=false
        var gotFilm=false
        var bilingualProof:StageFilm.InkProof?
        var secondPlate:StageFilm.Splice?
        var gather:VJShot?
        func project(_ layer:VJFrame,_ id:Int,_ m:Double,_ hit:Double,_ original:StageFilm.Look)->Bool {
            var look=original
            look.softness=Float(lensSetting ?? target)
            if let shot=gather,id==shot.incoming {
                secondPlate=StageFilm.Splice(layer,scene:id,beat:m,hit:hit,shot:shot,look:look)
                return true
            }
            let ok=StageFilm.draw(layer,id,m,hit,offline:previewTime != nil,
                pressure:b.audioWatch.pressure(clock),look:look,splice:secondPlate)
            if previewTime != nil,secondPlate != nil {
                if ok {spliceFrames+=1} else {gotFilm=false}
            }
            return ok
        }
        defer {
            if previewTime != nil && gotFilm {
                filmProofFrames+=1
                if bilingualProof?.visible==true {letteredFrames+=1}
                if let s=transition,s.outgoing == -5,b.decks[s.to].track.song.record=="badshah|players",
                   s.incoming==33 || s.incoming <= -100 {diveProofFrames+=1}
            }
        }
        func paint(_ g:CGContext,_ requested:Int,_ offset:Double){
            let selected=automatic ? requested:b.stageScene
            let chosen=WallScenes.nativeScene(selected)
            let side=transition.map{ shot in
                if shot.incoming==shot.outgoing {return shot.position<0.5 ? 1-shot.to:shot.to}
                return requested==shot.incoming ? shot.to:1-shot.to
            } ?? cue.i
            let live=b.decks[side]
            // Keep the film's type treatment through the *gaps* in a vocal.
            // The stage captioner holds lines slightly longer and would
            // otherwise draw the fading line again in a different typeface.
            let ownsVoice=showLyrics && previewWord==nil && playing && cue.vocal==side
            let handwritten=ownsVoice && b.stageTypography==0 && !reduced
            let alternate=side != cue.i && (dual || transition != nil)
            let now=pictureTime(side)
            let local=alternate ? b.spectra[side].at(now):bands
            let beat=reduced ? 0:(alternate ? max(0,(now-live.grid)/live.beat):count)
            let bass=reduced ? 0.25:clamp(local.z*5.8)
            let hit=alternate && !reduced && live.track.bpm>0 ? exp(-6*(beat-floor(beat)))*(0.25+0.75*bass):kick
            g.saveGState();defer{g.restoreGState()}
            g.setBlendMode(.normal)
            let wall=chosen < 0 || WallScenes.wall.contains(chosen)
            if !wall {box(R(x:-width/2,y:-height/2,width:width,height:height),color(0x03040c))}
            let turn=reduced || wall ? 0:0.055*sin(beat*pi/8+Double(chosen))*sin(t*0.81)
            // Leave the camera steady on ordinary kicks. Reserve a small
            // push for the downbeat of a four-bar phrase with real bass.
            let push=playing && !reduced && bass>0.58 ? exp(-3.4*beat.truncatingRemainder(dividingBy:16))*bass:0
            let zoom=chosen <= -5 ? 1.0:1+abs(offset)+abs(turn)*1.9+push*0.012
            g.rotate(by:turn)
            g.scaleBy(x:zoom,y:zoom)
            let phase=t+offset*1.6
            let layer=VJFrame(g:g,width:width,height:height,t:phase,pulse:pulse,
                              low:bass,mid:reduced ? 0.25:clamp(local.y*6),
                              high:reduced ? 0.25:clamp(local.x*16),cross:cross)
            switch chosen {
            case ...(-100):
                let score=videoCue(live.track)
                let printed=FilmLibrary.shared.scene(chosen)?.printedWords==true
                let m=reduced ? 0:max(0,(now-live.grid)/live.beat)
                let pulse=playing && !reduced && m>0 ? exp(-2.2*m.truncatingRemainder(dividingBy:16))*bass:0
                let step=transition?.position ?? 0
                let opening=transition?.to==side
                var look=StageFilm.Look(lens:.init(Float(score.rig),reduced ? 1:0,Float(score.take),0),
                    key:.init(Float(step),opening ? 1:0,Float(transition?.kind ?? 0),Float(transition?.seed ?? 0)),
                    fill:.init(Float(score.printStock ?? 0),Float(score.air),Float(score.seed & 255)/255,0),
                    air:.init(Float(pulse),Float(m),Float(now),0))
                if !printed,handwritten,let rows=audience {
                    look.lettering=DakitiLettering.film(rows,at:wordsAt,tunak:false,seed:score.seed)
                }
                if project(layer,chosen,m,0,look) {
                    if handwritten || (printed && ownsVoice) {filmOwnsLyrics=true}
                    if previewTime != nil {gotFilm=true;if look.lettering != nil {letteredFrames+=1}}
                } else {
                    // A missing file, an offline drive or the first frame of
                    // a seek must leave a live show, never an unrelated cut.
                    if !StageFilm.draw(layer,-3-side,m,hit,offline:previewTime != nil,pressure:true,
                                       look:score.atmosphere(beat:m,reduced:reduced)) {
                        layer.wall(17,m,hit,headline:"",caption:false)
                    }
                }
            case -7,-6:
                let p=pairShot == nil ? 1:(transition?.position ?? 1)
                let at:Double
                if let e=pairShot {
                    at=previewIncomingTime ?? (p>=1 ? cue.now:e.incoming(at:p*e.beats*e.unit))
                } else {at=now}
                let old=pairShot.map{$0.start+p*$0.beats*$0.a.beat} ?? 0
                let m=max(0,(at-live.grid)/live.beat)
                let words=handwritten && (chosen != -7 || reply==nil)
                // Bilingual lettering reads an independent, unshifted sheet.
                let timing=chosen == -7 ? b.lyricClock(live.track):b.pendingLyricClock(live.track)
                let delay=at-timing.raw(at)
                var look=StageFilm.Look(lens:.init(Float(delay),reduced ? 1:0,0,0),
                    air:.init(Float(p),Float(old),Float(at),words ? 1:0),
                    lyricReference:chosen == -7 ? live.track.file.map{TrackAnalysis.hash($0.path)}:nil)
                if words,chosen == -6,let rows=audience {
                    look.lettering=DakitiLettering.film(rows,at:wordsAt,tunak:true,seed:0)
                }
                if words,chosen == -7,previewTime != nil {
                    let proof=StageFilm.InkProof()
                    bilingualProof=proof
                    look.bilingualProof=proof
                }
                if project(layer,chosen,reduced ? 0:m,0,look) {
                    if words {filmOwnsLyrics=true}
                    if previewTime != nil {
                        gotFilm=true;pairFrames+=1
                        if look.lettering != nil {letteredFrames+=1}
                    }
                } else {
                    box(R(x:-width/2,y:-height/2,width:width,height:height),color(0x0f0b09))
                }
            case -5:
                // A cut has its own camera, timed to the audible source.
                // Keep its first frame dark while the GPU primes on a seek.
                var cut=StageFilm.Look(air:.init(0,0,Float(now),0))
                if handwritten,DakitiFootage.installed,let rows=audience {
                    filmOwnsLyrics=true
                    if (dive?.position ?? 0)<0.49 && (pairShot==nil || (transition?.position ?? 0)<0.212) {
                        DakitiLettering.cue(rows,at:wordsAt,look:&cut)
                    }
                }
                if let dive {
                    let incoming=b.decks[dive.to]
                    let at=previewIncomingTime ?? incoming.heardPosition
                    let levels=b.spectra[dive.to].at(at)
                    let m=max(0,(at-incoming.grid)/incoming.beat)
                    let low=clamp(levels.z*5.8)
                    let attack=exp(-3*(m-8*floor(m/8)))*low
                    cut.key = .init(Float(low),Float(clamp(levels.y*6)),Float(clamp(levels.x*16)),0)
                    cut.fill = .init(Float(t),Float(m),Float(attack),Float(cross))
                    cut.air.x=Float(dive.position)
                }
                if !project(layer,chosen,beat,hit,cut) {
                    box(R(x:-width/2,y:-height/2,width:width,height:height),color(0x04111b))
                } else if previewTime != nil {
                    gotFilm=true
                    if cut.lettering != nil {letteredFrames+=1}
                }
            case 25...28,32...39,42,44...46:
                let score=directed ? videoCue(live.track):nil
                if b.stageGroup == .musicVideo,let score,score.scenes.isEmpty {
                    if !StageFilm.draw(layer,-3-side,beat,hit,offline:previewTime != nil,
                        pressure:b.audioWatch.pressure(clock),look:score.atmosphere(beat:beat,reduced:reduced)) {
                        layer.wall(17,beat,hit,headline:"",caption:false)
                    }
                    break
                }
                let mark=side==cue.i && landed ? exp(-since*0.36):0
                let look=score?.look(selected,beat:beat,impact:mark,reduced:reduced) ?? StageFilm.Look()
                if !StageFilm.draw(layer,chosen,beat,hit,offline:previewTime != nil,pressure:b.audioWatch.pressure(clock),
                                   ride:score?.ride(selected) ?? .zero,look:look) {
                    layer.wall(17,beat,hit,headline:"",caption:false)
                }
            case 22...24:
                let rhythm=alternate ? live:deck
                let singer=cue.vocal.map{b.decks[$0]}
                let parts=reduced || !playing ? nil:StagePrintLevels(
                    rhythm:rhythm,at:now,singer:singer,vocalTime:cue.vocalTime,frame:layer,hit:hit)
                layer.prints(chosen,beat,hit,parts:parts)
            case 13...21:layer.wall(chosen,beat,hit,headline:live.track.title,caption:chosen==13 && hasCaption())
            case 5...8:layer.plot(chosen,beat,hit)
            case 9...12:layer.field(chosen,beat,hit)
            case 2:layer.cathedral()
            case 3:layer.tidal(history)
            case 4:layer.solar()
            default:eclipse(g,phase,pulse,hit,cross,main,edge,ice)
            }
        }
        let visual=automatic ? (transition.map{$0.position<0.5 ? $0.outgoing:$0.incoming} ?? scene):scene
        let three=WallScenes.three.contains(visual)
        let webSide=transition.map{visual==$0.incoming ? $0.to:1-$0.to} ?? cue.i
        let webDeck=b.decks[webSide]
        let webTime=dual && webSide != cue.i ? webDeck.heardPosition:cue.now
        let webBeat=dual && webSide != cue.i ? max(0,(webTime-webDeck.grid)/webDeck.beat):count
        let webScore=three && directed ? videoCue(webDeck.track):nil
        let voice=cue.vocal
        let lines=showLyrics && playing && previewWord==nil ? audience:nil
        let tone=directed && showLyrics ? voice.map{videoCue(b.decks[$0].track).colors[1]}:nil
        // Let the phrase own the screen, including on WebGPU. Don't render
        // the outgoing camera under an opaque shot. A mix has priority and
        // takes back the entire picture through its own transition.
        var exposure:CGImage?
        var dissolve=0.0
        if reply==nil,b.stageMoments && !reduced && !custom && dive==nil,let voice,let lines,
           b.allowStageSpeech || b.stagePassages[b.decks[voice].track.index]==nil,
           let feature=moments.cue(lines:lines,at:wordsAt,track:b.decks[voice].track.key) {
            let room=transition.map{clamp(1-10*min($0.position,1-$0.position))} ?? 1
            dissolve=feature.opacity(at:wordsAt)*room*room*(3-2*room)
            if dissolve>0 {
                exposure=StageFilm.image(frame,StageFilm.lyricID,count,kick,offline:previewTime != nil,
                    pressure:b.audioWatch.pressure(clock),look:feature.exposure(at:wordsAt,tint:tone))
            }
        }
        if exposure==nil || dissolve<1 {
            let web=three && webStage.frame(self,id:visual,at:webTime,beat:webBeat,hit:kick,
                levels:SIMD3(low,mid,high),cross:cross,shot:transition,clock:clock,
                pressure:b.audioWatch.pressure(clock),reduced:reduced,score:webScore)
            if web {
                // The WebKit view behind this surface supplies the base exposure.
            } else if three {
                // Keep a moving frame during initial shader compilation or GPU loss.
                paint(g,visual,0)
            } else if pairShot != nil,let s=transition {
                paint(g,s.position<0.25 ? -5:s.incoming,0)
            } else if let dive {
                // Only one render of the two views. The exposure pass reflects
                // the incoming lights in the source and owns the bass handoff.
                paint(g,dive.outgoing,0)
            } else if let s=transition,directed,!reduced,
                      s.position>0,s.position<1,s.outgoing != s.incoming,
                      s.outgoing <= -5,s.incoming <= -5,
                      s.outgoing <= -100 || s.incoming <= -100 {
                // Gather the incoming shot without submitting it independently.
                // One GPU request now owns both clocks and a shared exposure.
                gather=s
                paint(g,s.incoming,0)
                paint(g,s.outgoing,0)
            } else if let s=transition {
                let a=b.spectra[1-s.to].at(b.decks[1-s.to].position)
                let incoming=b.spectra[s.to].at(b.decks[s.to].position)
                let mix=previewMix==nil ? abs(cross-Double(1-s.to)):s.position
                frame.composite(s,reduced,a*(1-mix)+incoming*mix,mix,pinned:automatic ? nil:scene,paint)
            } else {frame.single(scene,paint)}
            let wallMix=automatic && transition.map{WallScenes.wall.contains($0.incoming) || WallScenes.wall.contains($0.outgoing)}==true
            if !three && !reduced && !custom && scene>=0 && playing && !WallScenes.wall.contains(scene) && !wallMix {
                frame.lighting(scene:scene,count:count,kick:kick)
            }
        }
        if let exposure {StageFilm.present(exposure,in:frame,opacity:dissolve)}
        if mixLight>0 && mixLight<1,paintLight(mixLight) {return}
        guard showLyrics && !filmOwnsLyrics else{return}
        if let previewWord {
            let token=Word(word:previewWord,start:0,end:1,confidence:1)
            frame.captions([Caption(words:[token])],at:0.27,reduced:reduced,accent:true,style:b.stageTypography,beat:count,scene:visual)
            return
        }
        guard let lines else{return}
        g.saveGState();defer{g.restoreGState()}
        if exposure != nil {
            let scale=1-0.14*dissolve
            g.scaleBy(x:scale,y:scale)
        }
        frame.captions(lines,at:wordsAt,reduced:reduced,accent:cue.bridge || low>0.65,style:b.stageTypography,beat:count,scene:visual,tint:tone)
    }

    private func source(_ b:Booth)->StageRouting.Cue {
        func landing(_ e:Edit,_ side:Int,_ now:Double,_ playing:Bool)->StageRouting.Cue {
            var out=StageRouting.Cue.mapped(side,now,bridge:e.kind==9 && now-e.hit<e.b.beat*1.5,playing:playing)
            if playing {out.reply=e.wordEcho?.reply(at:now,beat:e.b.beat,rateA:e.a.speed,rateB:e.b.speed)}
            return out
        }
        func pitch(_ e:Edit,_ z:Double,_ to:Int,_ playing:Bool)->StageRouting.Cue? {
            guard e.kind==PitchArrange.style,z>=0,let part=e.pitchPerformance,part.span != nil else{return nil}
            let incoming=e.incoming(at:z*e.unit)
            if z>=e.beats {return .mapped(to,incoming,playing:playing)}
            if part.singleCue {
                return .mapped(1-to,e.start+z*e.a.beat,suppress:z>=4,playing:playing)
            }
            if let call=part.call,z>=call,z<e.beats-Double(part.span ?? 0) {
                return .mapped(to,incoming,bridge:true,suppress:part.lead != "voice",playing:playing)
            }
            // During the solo the recording is silent. The pad gates take
            // over the light, so never print the next verse over them.
            let answer=z>=e.beats-Double(part.span ?? 0)
            if answer {return .mapped(to,incoming,suppress:true,playing:playing)}
            return .mapped(1-to,e.start+z*e.a.beat,suppress:z>=4,playing:playing)
        }
        if let previewTime {
            if let echo=previewPair?.wordEcho,let tap=echo.pickup(at:previewTime) {
                var shot=StageRouting.Cue.mapped(0,previewTime)
                shot.reply=tap
                return shot
            }
            if let e=previewPair,e.wordEcho != nil,let at=previewIncomingTime,at>=e.hit,
               previewTime>=e.start+e.overlap {return landing(e,1,at,true)}
            if let e=previewPair,let cue=pitch(e,(previewTime-e.start)*e.beats/e.overlap,1,true) {return cue}
            if let e=previewPair,let at=previewIncomingTime,e.isLoopExchange {
                let z=(previewTime-e.start)*e.beats/e.overlap
                let turn=z>=e.beats*0.5
                let position=e.start+z.truncatingRemainder(dividingBy:Double(e.bassMatch?.period ?? 2))*e.a.beat
                let vocals=e.loopVocalSeconds(atBeat:z,incoming:turn)
                return .mapped(turn ? 1:0,turn ? at:position,suppress:vocals==nil)
            }
            if let e=previewPair,let at=previewIncomingTime,e.tunak || e.holi {
                let z=(previewTime-e.start)/e.unit
                if z>=4 {return .mapped(1,at,suppress:z<(e.holi ? 8.55:6.72))}
                if e.tunak {return .mapped(0,previewTime,suppress:z>=TunakPivot.vocalOut(e))}
            }
            if let m=previewMix,let at=previewIncomingTime,m.progress>=0.5 {return .mapped(1,at)}
            return .mapped(0,previewTime)
        }
        if let plan=b.auto,b.exchange==nil,let edit=b.decks[plan.to].edit {
            let player=b.decks[plan.to]
            let t=player.heardElapsed
            let hit=edit.unit*edit.beats
            if t>0 && t<hit {
                let z=t/edit.unit
                if player.running,let echo=edit.wordEcho {
                    let at=edit.start+z*edit.a.beat
                    if let tap=echo.pickup(at:at) {
                        var shot=StageRouting.Cue.mapped(1-plan.to,at)
                        shot.reply=tap
                        return shot
                    }
                }
                if let cue=pitch(edit,z,plan.to,player.running) {return cue}
                if edit.kind==29 && ((2..<4).contains(z) || (5..<6).contains(z)) {
                    return .mapped(plan.to,edit.incoming(at:t),bridge:true,playing:player.running)
                }
                if (edit.kind==31 && z>=1.08) || (edit.kind==16 && z>=4) ||
                    (edit.kind==4 && Int(z/4)%2==1) {
                    return .mapped(plan.to,edit.incoming(at:t),playing:player.running)
                }
                if edit.tunak || edit.holi {
                    if z<4 {return .mapped(1-plan.to,edit.start+t,suppress:edit.tunak && z>=TunakPivot.vocalOut(edit),playing:player.running)}
                    return .mapped(plan.to,edit.incoming(at:t),suppress:z<(edit.holi ? 8.55:6.72),playing:player.running)
                }
                if edit.drumSource != nil,let meter=edit.pivot {
                    if z<meter.swap {
                        let at=edit.start+meter.oldPosition(z)*edit.a.beat
                        return .mapped(1-plan.to,at,suppress:z>=meter.start-0.5,playing:player.running)
                    }
                    return .mapped(plan.to,edit.incoming(at:t),suppress:true,playing:player.running)
                }
                if edit.drumSource != nil,z>=TempoArc.pickup,let arc=TempoArc(edit.unit/edit.b.beat) {
                    let phase=arc.phase(z)
                    if phase<arc.cycles*0.5 {
                        return .mapped(1-plan.to,edit.start+(TempoArc.pickup+phase)*edit.a.beat,suppress:true,playing:player.running)
                    }
                    return .mapped(plan.to,edit.incoming(at:t),suppress:true,playing:player.running)
                }
                let unit=edit.kind==16 ? z.truncatingRemainder(dividingBy:Double(edit.bassMatch?.period ?? 2)):z
                let p=edit.start+unit*edit.a.beat
                let effects=(edit.kind==36 && z>=4) || (edit.kind==25 && z>=(edit.drumSource == nil ? EnvelopeTiming.voiceOut(edit):3.5)) || (edit.kind==19 && z>=EnvelopeTiming.voiceOut(edit)) || ([7,24,26].contains(edit.kind) && z>=2) || (edit.kind==5 && z>=3) || (edit.kind==29 && z>=1.92) || (edit.kind==28 && z>=edit.beats-0.21) || (edit.kind==27 && z>=4) || (edit.kind==6 && z>=(edit.a.stem==nil ? 4:2)) || (edit.kind==8 && z>=5)
                return .mapped(1-plan.to,p,bridge:edit.kind==9 && t>hit-edit.unit*1.5,suppress:effects,playing:player.running)
            }
            if t>=hit {return landing(edit,plan.to,edit.incoming(at:t),player.running)}
        }
        var exchange:(to:Int,progress:Double,kind:Int)?
        if let plan=b.auto,let live=b.exchange,plan.len>0 {
            let delay=clamp(b.decks[plan.to].player.outputPresentationLatency,0,1.5)
            exchange=(plan.to,(b.clock-plan.at-delay)/plan.len,live.edit.kind)
        }
        // Split moves and mashups publish the current stem masks to the UI.
        // Use those snapshots, without touching the automation timer or PCM.
        func feed(_ i:Int)->StageRouting.Feed {
            let deck=b.decks[i]
            let waiting=b.auto.map{$0.to==i && b.clock<$0.at} ?? false
            let gain=deck.running && !waiting ? Double(deck.programGain+deck.insert.volume):0
            return .init(gain:gain,lanes:SIMD4(deck.stems.values))
        }
        let selected=routing.select(feed(0),feed(1),exchange:exchange){b.decks[$0].heardPosition}
        if let live=b.exchange,let plan=b.auto,live.edit.isLoopExchange,
           let singer=selected.vocal {
            let delay=clamp(b.decks[singer].player.outputPresentationLatency,0,1.5)
            let z=(b.clock-plan.at-delay)*live.edit.beats/live.edit.overlap
            // The instrumental loop keeps turning after its first sung
            // phrase. The incoming singer is printed only on the last pass.
            let at=live.edit.loopVocalSeconds(atBeat:z,incoming:singer==plan.to)
            return .init(i:selected.i,now:selected.now,vocal:at==nil ? nil:singer,
                         vocalTime:at ?? selected.now,bridge:selected.bridge,playing:selected.playing)
        }
        return selected
    }

    private func eclipse(_ g:CGContext,_ t:Double,_ pulse:Double,_ kick:Double,
                         _ cross:Double,_ main:C,_ edge:C,_ ice:C){
        g.setBlendMode(.plusLighter)
        glow(g,570,edge,0.24)
        glow(g,309+90*pulse,main,0.62)
        g.saveGState()
        g.rotate(by:0.25+0.12*sin(t*0.48)-0.49*cross)
        g.setLineCap(.round)

        // Fixed seeds give deterministic star paths instead of frame-to-frame noise.
        for layer in 0..<4 {
            let path=CGMutablePath()
            for j in 0..<140 {
                let id=Double(4*j+layer)
                let phase=(id*0.61803399+0.09*t).truncatingRemainder(dividingBy:1)
                let radius=147+phase*phase*1110
                let angle=id*2.71828+0.02*t
                let p=CGPoint(x:radius*cos(angle),y:radius*sin(angle))
                let length=1+phase*phase*(0.002+0.02*pulse)
                path.move(to:p);path.addLine(to:CGPoint(x:p.x*length,y:p.y*length))
            }
            g.addPath(path);g.setLineWidth(0.65+Double(layer)*0.21)
            g.setStrokeColor((layer==3 ? ice:main).withAlphaComponent(0.2+Double(layer)*0.11).cgColor)
            g.strokePath()
        }

        let core=137*(1+pulse)
        let tilt=0.208+0.07*sin(t*0.65)
        func ring(front:Bool){
            for band in 0..<78 {
                let q=Double(band)/77, radius=core*(1.14+q*3.18)
                let phase=t*(1.8-q)+Double(band)*0.058
                let path=CGMutablePath()
                for k in 0...122 {
                    let a=pi*Double(k)/122+(front ? pi:0)
                    let local=radius+sin(3*a+phase)*17+cos(4*a-phase)*6
                    let scale=1170/(1170+local*sin(a)*0.77)
                    let y=local*tilt*sin(a)+sin(a*2+phase)*17
                    let p=CGPoint(x:local*cos(a)*scale,y:y*scale)
                    if k==0 {path.move(to:p)}else{path.addLine(to:p)}
                }
                let tint=(band%11==0 ? ice:(band%5<2 ? edge:main))
                let alpha=(0.25+0.36*abs(sin(q*17+t*1.7)))*(1-0.83*q)
                g.addPath(path);g.setStrokeColor(tint.withAlphaComponent(alpha).cgColor)
                g.setLineWidth(band%11==0 ? 1.7:0.86);g.strokePath()
            }
        }
        ring(front:false)
        g.setBlendMode(.normal)
        g.setFillColor(color(0x02030b).cgColor)
        g.fillEllipse(in:R(x:-core,y:-core,width:core*2,height:core*2))
        g.setBlendMode(.plusLighter)
        for j in 0..<13 {
            let radius=core+Double(j*j)*0.19
            g.setStrokeColor((j<3 ? ice:main).withAlphaComponent(0.82/(1+Double(j)*0.55)).cgColor)
            g.setLineWidth(j==0 ? 3:1.4)
            g.strokeEllipse(in:R(x:-radius,y:-radius,width:radius*2,height:radius*2))
        }
        for side in [-1.0,1.0] {
            g.saveGState()
            g.translateBy(x:side*core,y:0)
            glow(g,84+kick*22,main,0.8)
            g.scaleBy(x:1,y:0.045)
            glow(g,240,ice,0.93)
            g.restoreGState()
        }
        ring(front:true)
        g.restoreGState()
    }
}
#endif
