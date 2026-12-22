import AppKit
import AVFoundation

/// The destination is fixed at the original click. A private preview can
/// never turn into a public rehearsal if the song ends or the route is lost.
enum TrialOutput:Equatable {
    case main,phones(UInt32),choose
    static func current(id:UInt32?,privateOnly:Bool,playing:Bool)->Self {
        if let id {return .phones(id)}
        return privateOnly || playing ? .choose:.main
    }
    var label:String {
        switch self {
        case .main:return "▶ MAIN"
        case .phones:return "▶ CUE"
        case .choose:return "OUT ›"
        }
    }
}

struct TrialClip {
    let audio:AVAudioPCMBuffer
    let pitch:SongSide?
    let label:String
    let at:Double,hit:Double
}

final class PickTrial {
    // Do not put speculative decodes ahead of a DJ's real mix command.
    let queue=DispatchQueue(label:"local.audition.trials",qos:.userInitiated)
    private(set) var pick:Pick?
    private var pending:DispatchWorkItem?
    private(set) var path:TrialOutput?
    func matches(_ p:Pick)->Bool {pick.map{Shortlist.sameMove($0,p)} ?? false}
    func begin(_ p:Pick?,_ output:TrialOutput)->DispatchWorkItem {
        clear()
        let token=DispatchWorkItem{}
        pick=p;pending=token;path=output
        return token
    }
    func clear(){
        if let pending {pending.cancel();self.pending=nil}
        pick=nil;path=nil
    }
}

/// Immutable snapshots. The library deck is decoded off the main thread and
/// discarded afterwards. This cannot move a cue, monitor or program channel.
struct PickSource {
    let origin:Track,source:SongSide,spectrum:Spectrum
    let target:Track,style:Int,match:DeckMatch,hints:EntryHints
    let wordsA:[Word],wordsB:[Word],intent:Int
    let echoA:Float
    var link:Connection?,routine:PairRoutine?
    var album:AlbumRoute?
    var desk:DeskTiming?
    var timedEdit:EditTiming?
    var named:PickCue.Named?
    var loaded:SongSide?,spectrumB:Spectrum?,echoB:Float=0,manual=false

    func render(cancelled:()->Bool={false})throws->TrialClip {
        guard !cancelled() else{throw CancellationError()}
        var b:SongSide
        if let loaded {b=loaded}
        else {
            guard let file=target.file,let analysis=target.analysis,analysis.stamp==TrackAnalysis.stamp(file) else{
                throw BuildFailure("Prepare this recording first")
            }
            let audio=try target.decode()
            guard Int(audio.frameLength)==analysis.frames,analysis.stamp==TrackAnalysis.stamp(file) else{
                throw BuildFailure("Recording changed • prepare it again")
            }
            b=SongSide(audio,target.bpm,analysis.grid,analysis.opening>0 ? analysis.opening:analysis.grid,analysis.phrases)
            b.stem=target.stem;b.bassMap=target.bassMap;b.musicalKey=target.tags?.key
        }
        guard !cancelled() else{throw CancellationError()}
        if let album {
            guard !manual,album.style==style,AlbumRoute.match(origin,target)==album,
                  let e=album.plan(source,b),named?.matches(e) ?? true else{
                throw BuildFailure("Custom break no longer fits • choose another phrase")
            }
            return try TrialClip(audio:e.render(),pitch:e.b,label:e.label,at:e.start,hit:e.hit)
        }
        if match.synced && ![1,2,25].contains(style) {
            b.speed=match.rate;b.shift=match.shift;b.locked=true
        }
        var request=EditRequest(source:source,incoming:b,style:style,match:match,
            entries:hints,wordsA:wordsA,wordsB:wordsB,manual:manual,connection:link)
        if !renderedMove(style) {
            let levels=spectrumB ?? Spectrum(b.pcm)
            let desk=try DeskPreview(request,spectra:[spectrum,levels],intent:intent,echo:[echoA,echoB],stored:self.desk)
            guard !cancelled() else{throw CancellationError()}
            return try TrialClip(audio:desk.render(),pitch:nil,label:desk.label,at:desk.at,hit:desk.entry)
        }
        let edit:Edit
        if let routine {
            guard routine.style==style,match.compatible,match.synced,
                  let exact=routine.make(source,b,limit:b.length),named?.matches(exact) ?? true else{
                throw BuildFailure("Custom entry has passed • try the next phrase")
            }
            edit=exact
        }else{
            let proposed:Edit?
            if let timedEdit {proposed=timedEdit.resolve(request)}
            else {proposed=request.plan()}
            guard let current=proposed,current.kind==style else{
                throw BuildFailure(request.message.isEmpty ? "That mix window has passed":request.message)
            }
            edit=current
        }
        guard !cancelled() else{throw CancellationError()}
        return try TrialClip(audio:edit.render(),pitch:edit.onDeck ? nil:edit.b,label:edit.label,at:edit.start,hit:edit.hit)
    }
}

extension Booth {
    var trialOutput:TrialOutput {
        .current(id:audition.outputID,privateOnly:audition.privateSetPreview,playing:decks.contains{$0.running})
    }

    func snapshotForTrial(_ p:Pick?)->PickSource {
        let lead=programSide,a=decks[lead],b=decks[1-lead]
        let target=p?.track ?? b.track!
        var side=SongSide(a)
        let forecast=p?.cue ?? (p==nil ? upcoming:nil)
        if let cue=forecast,cue.from==a.track.key,cue.deadline>side.position {side.position=cue.at}
        let match=DeckMatch(a.track,speed:side.speed,shift:side.shift,locked:side.locked,to:target)
        var inputs=PickSource(origin:a.track,source:side,spectrum:spectra[lead],target:target,style:p?.style ?? style,
                              match:match,hints:CueLibrary.shared.hints(target),
                              wordsA:transcripts[a.track.index] ?? [],wordsB:transcripts[target.index] ?? [],
                              intent:direction,echoA:a.echo.wetDryMix,link:p?.link,routine:p?.routine,
                              album:forecast?.album,desk:forecast?.desk,timedEdit:forecast?.edit,named:forecast?.named)
        if p==nil {
            inputs.loaded=SongSide(b);inputs.spectrumB=spectra[1-lead]
            inputs.routine=pairRoutine;inputs.link=chosenPair
            inputs.manual=b.manualCue || abs(b.position-b.cue)>0.02
            inputs.echoB=b.echo.wetDryMix
            if let route=AlbumRoute.match(a.track,b.track),route.style==style,route.plan(a,b) != nil {
                inputs.album=route
            }
        }
        return inputs
    }

    func auditionSuggestion(_ p:Pick,version:Int,row:Int?,to:Int,route:TrialOutput){
        if trials.matches(p) {stopListen();message="Preview stopped";return}
        guard assist,!showSet,pickLock==nil,
              let match=resolvePick(p.track.index,style:p.style,version:version,row:row,target:to),
              Shortlist.sameMove(match.pick,p) else{message="Suggestion changed • choose again";return}
        startTrial(match.pick,route)
    }

    func startTrial(_ p:Pick?,_ route:TrialOutput){
        guard assist,pickLock==nil,!showSet else{return}
        guard route != .choose else{
            stopListen();audition.selectOutput()
            message=audition.deviceName==nil ? "Connect a second output for cueing":"Choose a preview to hear it in your headphones"
            return
        }
        guard route==trialOutput || (p==nil && route == .main && !decks.contains(where:{$0.running})) else{
            message="Preview output changed • check OUT";return
        }
        let lead=programSide,a=decks[lead]
        guard a.loopStart==nil,!a.stems.changed,(p != nil || !customStems) else{
            message="Exit loops and restore ALL on the source before previewing";return
        }
        guard p != nil || (!decks[1-lead].running && decks[1-lead].loopStart==nil) else{
            message="Pause the other deck and exit loops first";return
        }
        guard !audioWatch.pressure(clock) else{message="Audio under load • try again shortly";return}
        stopListen()
        let command=snapshotForTrial(p),ticket=previewJob,token=trials.begin(p,route)
        listening=true
        message="Preparing "+(p?.arrangementTitle ?? command.album?.title ?? moveNames[command.style])+" → "+command.target.title
        trials.queue.async {
            let result=Result {try command.render(cancelled:{token.isCancelled})}
            DispatchQueue.main.async { [weak self] in
                guard let self,self.previewJob==ticket,!token.isCancelled else{return}
                self.listening=false
                guard self.trialStillValid(command,p,lead,route) else{
                    self.trials.clear()
                    self.message="Preview cancelled • mix or output changed";return
                }
                do {
                    let clip=try result.get()
                    try self.audition.play(clip.audio,rehearsalOnMain:route == .main,side:clip.pitch)
                    self.message=(route == .main ? "Main":"Headphones")+" • "+clip.label+" → " +
                        command.target.title+"  "+timeString(clip.hit)
                }catch {self.trials.clear();self.message=error.localizedDescription}
            }
        }
    }

    private func trialStillValid(_ command:PickSource,_ p:Pick?,_ lead:Int,_ route:TrialOutput)->Bool {
        guard assist,!showSet,lead==programSide,pickLock==nil,direction==command.intent,
              decks[lead].buffer===command.source.pcm,decks[lead].loopStart==nil,!decks[lead].stems.changed,
              decks[lead].keyLock==command.source.locked,decks[lead].speed.shift==command.source.shift,
              Double(decks[lead].speed.rate)==command.source.speed else{return false}
        if route == .main {
            guard !decks.contains(where:{$0.running}),p==nil || trialOutput == .main else{return false}
        }else if trialOutput != route {return false}
        if let p {
            guard let live=resolvePick(p.track.index,style:p.style,version:nil,row:nil,target:1-lead) else{return false}
            return Shortlist.sameMove(live.pick,p)
        }
        return decks[1-lead].buffer===command.loaded?.pcm && style==command.style && !customStems
    }
}
