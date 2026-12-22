import Foundation

/// A desk move has two source clocks. Store the first audible beat on B
/// separately from its musical destination (often 4 or 8 beats later).
/// Everything here uses measurements only. It never opens an audio file.
struct DeskTiming:Equatable {
    let kind:Int
    var start:Double
    let entry,pivot:Double
    let speedA,speedB,beatA,beatB,gridA,gridB:Double
    let synced:Bool
    var duration:Double {DeskMotion.length(kind,pulse:beatA/speedA)}
    var end:Double {start+duration*speedA}
    var until:Double {entry+duration*speedB}
    var release:Double {start+beatA*EnvelopeTiming.voiceOut(kind,beats:duration*speedA/beatA)}
    var entrance:Double {
        let beats=duration*speedA/beatA
        return entry+EnvelopeTiming.voiceIn(kind,beats:beats)*beatA/speedA*speedB
    }
    static func lead(_ kind:Int)->Int {
        switch kind {
        case 1,2:return 0
        case 10,14:return 8
        default:return 4
        }
    }
    static func first(_ kind:Int,_ a:ScoredSide,_ guide:VocalPhrases,near preferred:Double?=nil)->Double {
        let step=a.beat*(lead(kind)==0 ? 1:4)
        let soon=a.position+0.12*a.speed
        let next=a.known ? a.grid+ceil((soon-a.grid)/step)*step:soon
        return guide.desk(kind,from:a.position,speed:a.speed,proposed:preferred ?? next,near:preferred)
    }

    // A deliberate cue is an in-point, even for a blend with a pre-roll.
    // For an automatic pivot snap only once, before testing the two voices.
    init?(_ kind:Int,_ a:ScoredSide,_ b:ScoredSide,start:Double,pivot:Double?,
          synchronized:Bool,manual:Bool=false) {
        guard (0...2).contains(kind) || (10...15).contains(kind),
              a.speed>0,b.speed>0,a.beat>0,b.beat>0,start.isFinite,start>=0 else{return nil}
        self.kind=kind;self.start=start
        speedA=a.speed;speedB=b.speed;beatA=a.beat;beatB=b.beat;gridA=a.grid;gridB=b.grid
        synced=synchronized && Self.lead(kind)>0
        let lead=synced ? Double(Self.lead(kind))*b.beat:0
        let suggested=pivot.map{$0-lead} ?? b.position
        if manual {entry=b.position}
        else if synced {
            let tick=((suggested-b.grid)/b.beat).rounded()
            entry=b.grid+max(ceil(-b.grid/b.beat),tick)*b.beat
        }else{entry=suggested}
        self.pivot=entry+lead
        guard entry.isFinite,entry>=0,end<=a.length,until<=b.length else{return nil}
    }

    /// Reuse a stored suggestion only on the same grids, with the same
    /// playback speeds and enough audio on both sides. Counters are seconds
    /// in the original recordings, not in the wall clock of the app.
    func fits(_ a:ScoredSide,_ b:ScoredSide,style:Int)->Bool {
        kind==style && gridA==a.grid && gridB==b.grid && beatA==a.beat && beatB==b.beat &&
        abs(speedA-a.speed)<0.000001 && abs(speedB-b.speed)<0.000001 &&
        start>=a.position && end<=a.length && entry>=0 && until<=b.length
    }

    /// Evaluate what reaches the master. A word behind a closed channel
    /// cannot compete with the other singer. A loud, muted channel also
    /// cannot cover a gap. Sample half beats using the actual desk curves.
    struct Evidence {
        let clippedA,clippedB:Bool
        let clash,quiet:Double
        var clean:Bool {!clippedA && !clippedB && clash<0.18 && quiet<0.55}
    }
    func inspect(_ a:VocalPhrases,_ b:VocalPhrases)->Evidence {
        let clippedA=a.seam(release).midLine
        let clippedB=b.seam(entrance).midLine
        var clash=0.0,run=0.0,quiet=0.0
        let steps=Self.curves[kind]!
        let dt=duration/Double(steps.count)
        for (j,step) in steps.enumerated() {
            let t=Double(j)*dt
            let left=start+t*speedA,right=entry+t*speedB
            if step.voice>0.08 && a.active(left,left+dt*speedA) && b.active(right,right+dt*speedB) {
                clash+=step.voice*dt
            }
            if let x=a.map,let y=b.map {
                let old=x.density(at:left,beats:1)*step.old
                let new=y.density(at:right,beats:1)*step.new
                run=old*old+new*new<0.0625 ? run+dt:0
                quiet=max(quiet,run)
            }
        }
        return Evidence(clippedA:clippedA,clippedB:clippedB,clash:clash,quiet:quiet)
    }
    private struct Gain {
        let old,new,voice:Double
    }
    // This table is immutable and shared by all records in a crate. The
    // performance can still trim these estimates for live EQ and user gain.
    private static let curves:[Int:[Gain]] = {
        var table=[Int:[Gain]]()
        let neutral=Strip(neutral:1)
        for k in [0,1,2,10,11,12,13,14,15] {
            let n=max(1,Int(DeskMotion.length(k,pulse:1)*2))
            table[k]=(0..<n).map { j in
                let f=(Double(j)+0.5)/Double(n)
                let (a,b,x,_)=DeskMotion.frame(f,kind:k,out:neutral,into:neutral,collision:.zero,generated:nil)
                let left=cos(x*pi/2)*a.level,right=sin(x*pi/2)*b.level
                let old=left*pow(10,MixerEQ.gainDB(a.eq.y)/20)
                let new=right*pow(10,MixerEQ.gainDB(b.eq.y)/20)
                return Gain(old:left,new:right,voice:clamp(2*old*new))
            }
        }
        return table
    }()
}

extension EditRequest {
    /// The same rule supplies Listen, Mix Now, ARM and Mix Later. A saved
    /// handoff is rechecked against current lyrics and grids before use.
    func deskTiming(near preferred:Double?=nil,stored:DeskTiming?=nil)->DeskTiming? {
        guard !renderedMove(style) else{return nil}
        let a=source,b=incoming,guide=VocalPhrases(a,wordsA)
        if let stored {
            guard !manual,stored.fits(a,b,style:style),
                  stored.inspect(guide,VocalPhrases(b,wordsB)).clean else{return nil}
            return stored
        }
        let start=DeskTiming.first(style,a,guide,near:preferred)
        let count=match.synced ? DeskTiming.lead(style):0
        return DeskTiming(style,a,b,start:start,pivot:entry(count),synchronized:match.synced,manual:manual)
    }
}
