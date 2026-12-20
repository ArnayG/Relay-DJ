import AVFoundation

/// Short, private rehearsal for the nine live fader moves. Include a lead-in
/// and another four beats after the fader closes, even for a 45 ms cut.
struct DeskPreview {
    let a:SongSide,b:SongSide
    let kind:Int,at:Double,entry:Double,lead:Double,duration:Double
    let spectra:[Spectrum],baseA:Strip,baseB:Strip,plan:DeskPlan?
    var seconds:Double {lead+duration+4*b.beat/b.speed}
    var points:[Double] {[at-a.speed*lead,entry-b.speed*lead]}
    var label:String {moveNames[kind]}
    init(_ request:EditRequest,spectra:[Spectrum],intent:Int,echo:[Float])throws {
        let source=request.source,incoming=request.incoming,k=request.style
        guard k>=0,k<moveNames.count,!renderedMove(k),spectra.count==2,echo.count==2 else{
            throw BuildFailure("Choose a live fader move")
        }
        let pulse=source.beat/source.speed
        let start=request.deskStart()
        let length=DeskMotion.length(k,pulse:pulse)
        let pre=min(4*pulse,start/source.speed)
        let synchronized=request.match.synced && (k==0 || k>=10)
        var cue=incoming.position
        if synchronized {
            let lead=k==10 || k==14 ? 8:4
            let desired=request.entry(lead).map{$0-Double(lead)*incoming.beat} ?? cue
            cue=incoming.grid+max(0,((desired-incoming.grid)/incoming.beat).rounded())*incoming.beat
        }else if let desired=request.entry(0) {cue=desired}
        guard start+length*source.speed<source.length,
              cue>=0,cue+length*incoming.speed+4*incoming.beat<=incoming.length else{
            throw BuildFailure("Not enough music left at this cue")
        }
        a=source;b=incoming;kind=k;at=start;entry=cue;lead=pre;duration=length
        self.spectra=spectra
        baseA=Strip(source,echo:echo[0]);baseB=Strip(incoming,echo:echo[1])
        plan=k<10 ? nil:DeskPlan.profile(spectra[0].profile(source.position,source.beat),
            spectra[1].profile(incoming.position,incoming.beat),direction:intent)
    }

    func frame(_ time:Double)->(MixerFrame,Float,Float) {
        let t=clamp((time-lead)/duration)
        let left=spectra[0].at(at+(time-lead)*a.speed)
        let right=spectra[1].at(entry+(time-lead)*b.speed)
        let (out,into,x,_)=DeskMotion.frame(t,kind:kind,out:baseA,into:baseB,
            collision:Spectrum.overlap(left,right),generated:plan)
        let frame=MixerFrame(x:x,out:out.eq,into:into.eq,outLevel:out.level,inLevel:into.level)
        return (frame,out.echo,into.echo)
    }
}
