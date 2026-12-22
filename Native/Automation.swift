import AppKit
import AVFoundation

struct Strip {
    var eq:MixerFrame.Knobs,level:Double
    var echo:Float
    var originalEQ:MixerFrame.Knobs?,originalLevel=1.0,originalEcho:Float=0,reset=0.0
    init(neutral level:Double){eq = .zero;self.level=level;echo=0}
    init(_ d:Deck){eq=MixerFrame.Knobs(d.knobs);level=d.volume;echo=d.echo.wetDryMix}
    mutating func returning(to baseline:Strip,progress:Double) {
        originalEQ=baseline.eq;originalLevel=baseline.level;originalEcho=baseline.echo;reset=progress
    }
    init(_ side:SongSide,echo:Float=0){eq=side.knobs;level=side.level;self.echo=echo}
    mutating func offset(high:Double=0,mid:Double=0,low:Double=0,filter:Double=0,gain:Double=1,delay:Double=0){
        let change=MixerFrame.Knobs(high,mid,low,filter)
        for i in 0..<4 {
            let cut=EnvelopeBands.turn(eq[i],change[i])
            eq[i]=cut*(1-reset)+(originalEQ?[i] ?? cut)*reset
        }
        level=level*gain*(1-reset)+originalLevel*reset
        echo=min(75,echo+Float(delay))*Float(1-reset)+originalEcho*Float(reset)
    }
    func apply(_ d:Deck,minimum:Double=0,sweep:Bool=false){
        for i in 0..<4 where d.knobs[i] != eq[i] {
            if i==3 && sweep {
                d.knobs[i]=eq[i]
                MixerEQ.sweep(d.eq.bands[i],eq[i])
            }else{d.knob(i,eq[i])}
        }
        d.volume=max(minimum,level)
        d.echo.wetDryMix=echo
    }
}

extension Booth {
    var liveBank:Bool {(10...15).contains(style)}
    func restoreDesk(){
        for (s,d) in zip(strips,decks){s.apply(d)}
        masking="";strips=[];deskReadyFrom=nil
        levels()
    }
    // Bring up the first actual automation frame while the destination is
    // silent. Leave two already-playing decks alone until their blend starts.
    func prepareDesk(at now:Double){
        guard let began=deskReadyFrom,let a=auto,strips.count==2,
              a.at>began,exchange==nil,decks[a.to].edit==nil else{return}
        let d=decks[a.to],base=strips[a.to]
        let (_,entry,_,_)=DeskMotion.frame(0,kind:a.kind,out:strips[1-a.to],
                                          into:base,collision:.zero,generated:generated)
        let u=clamp((now-began)/min(0.94,(a.at-began)*0.86)),p=u*u*(3-2*u)
        var staged=base
        staged.eq=base.eq+(entry.eq-base.eq)*p
        staged.level=base.level+(entry.level-base.level)*p
        staged.echo=base.echo+(entry.echo-base.echo)*Float(p)
        staged.apply(d,minimum:min(base.level,d.assistFloor),sweep:base.eq.w==0);levels()
        if u>=1 {deskReadyFrom=nil}
    }
    func runDesk(_ t:Double,kind:Int,to:Int,from:Double){
        guard strips.count==2 else{return}
        let (sa,sb,x,contact)=DeskMotion.frame(t,kind:kind,out:strips[1-to],into:strips[to],
                                            collision:collision(1-to,to),generated:generated)
        sa.apply(decks[1-to],sweep:strips[1-to].eq.w==0)
        sb.apply(decks[to],minimum:min(strips[to].level,decks[to].assistFloor),sweep:strips[to].eq.w==0)
        masking=contact.max()<0.18 ? "" : (contact.z==contact.max() ? " • duck lows":contact.y==contact.max() ? " • duck mids":" • tame highs")
        cross=from+(Double(to)-from)*x
        levels()
    }
    func fxStrip(_ i:Int){
        let d=decks[i],x=Double(i)*1322+39,c=colors[i]
        surface(R(x:x-39,y:227,width:78,height:303),color(0x292b2c),consoleColor)
        let wet=Double(d.fxAmount)
        button(d.fx.mode.name+" ▾",R(x:x-34,y:232,width:68,height:23),c,wet>0,11){[unowned self] in self.showFX(i)}
        button(d.fx.label+" ▾",R(x:x-34,y:258,width:68,height:22),white,false,11){[unowned self] in self.showFX(i,timing:true)}
        text(String(format:"%.0f%%",wet),x-35,464,14,c,70,.center,true)
        line(x,298,x,448,bg,9)
        for n in 0...16 {
            let y=298+Double(n)*150/16
            line(x-16,y,x-9,y,muted);line(x+9,y,x+16,y,muted)
        }
        fader(x,448-wet*2,vertical:true)
        hits.append((R(x:x-30,y:282,width:60,height:181),{[unowned self] in
            let reset=self.clicks==2
            self.drag={ [unowned self] p in self.setMixerFX(i,reset ? 0:(448-Double(p.y))/2)}
        }))
        button("DRY",R(x:x-27,y:486,width:54,height:32),white,false,12){[unowned self] in self.setMixerFX(i,0)}
    }
}


/// Apply exactly the same control curves in the booth and the headphone
/// audition. The live source supplies current levels, the rehearsal walks
/// the recorded band envelopes without touching either channel.
enum DeskMotion {
    static func fader(_ fraction:Double,kind:Int)->Double {
        let t=clamp(fraction)
        // The live delay is after the deck's gain. Leave it time to return,
        // then close the send smoothly. Keep a manual Cut short and direct.
        if kind==1 {return 1-(1-t)*(1-t)}
        return kind==2 ? t:t*t*(3-2*t)
    }
    static func echo(_ fraction:Double,base:Float)->Float {
        let u=clamp(fraction/0.33),v=clamp((fraction-0.61)/0.39)
        let throwLevel=u*u*(3-2*u)*(1-v*v*(3-2*v))
        return base+min(40,max(0,75-base))*Float(throwLevel)
    }
    static func length(_ kind:Int,pulse:Double)->Double {
        switch kind {
        case 2:return 0.045
        case 1:return pulse*2
        case 10,14:return pulse*16
        default:return pulse*8
        }
    }
    static func frame(_ t:Double,kind:Int,out:Strip,into:Strip,collision:Spectrum.Bands,
                      generated:DeskPlan?)->(Strip,Strip,Double,Spectrum.Bands){
        var sa=out,sb=into
        if kind<10 {
            if kind==1 {sa.echo=echo(t,base:out.echo)}
            return (sa,sb,fader(t,kind:kind),.zero)
        }
        func sweep(_ start:Double,_ end:Double)->Double{
            let x=clamp((t-start)/(end-start))
            return x*x*(3-2*x)
        }
        let arc=sweep(0.10,0.46)*(1-sweep(0.60,0.87))
        let contact=collision*arc
        // Let the measured spectra change how early we clear space. Keep
        // the actual exchange close to the downbeat, even at maximum bias.
        let bias=clamp((generated?.bassSwap ?? 0.5)-0.5,-0.19,0.19)
        var lows=sweep(0.38+bias*0.24,0.535+bias*0.06)
        var x=sweep(0,0.97),mids=sweep(0.37,0.63),highs=sweep(0.04,0.70)
        var filterA=0.0,filterB=0.0,send=0.0
        switch kind {
        case 10: // Top end first. Leave the old lead present until bar three.
            highs=0.62*sweep(0,0.44)+0.38*sweep(0.46,0.78)
            mids=sweep(0.29,0.71)
            filterA=0.40*sweep(0.55,0.85)
            filterB=0.39*(1-sweep(0.09,0.365))
        case 11: // Dub. One send, then let the already recorded repeats decay.
            x=sweep(0.08,0.84)
            highs=sweep(0.12,0.70)
            mids=sweep(0.26,0.63)
            lows=sweep(0.32,0.51)
            filterA=0.53*sweep(0.39,0.72)
            filterB = -0.43*(1-sweep(0.05,0.44))
            send=37*sweep(0.20,0.41)*(1-sweep(0.60,0.86))
        case 12: // A two-beat call and response. Keep the kick underneath it.
            let pulse=sin(t*8*pi)*sweep(0.13,0.40)*(1-sweep(0.59,0.81))
            x=clamp(x+0.155*pulse)
            highs=clamp(sweep(0.08,0.80)+0.30*pulse)
            mids=clamp(sweep(0.24,0.68)+0.11*pulse)
            filterB=0.28*(1-sweep(0.12,0.36))
        case 13: // Two-beat tease, return to A, then a complete second take.
            let tease=sweep(0.09,0.285)*(1-sweep(0.34,0.575))
            let enter=sweep(0.61,0.79)
            x=0.54*tease+enter
            mids=0.69*tease+enter
            highs=0.78*tease+sweep(0.58,0.78)
            lows=sweep(0.65,0.749)
            filterA = -0.28*tease-0.53*enter
            filterB=0.43*(1-sweep(0.49,0.63))
            send=21*sweep(0.49,0.67)*(1-sweep(0.70,0.86))
        case 14: // A brief handoff of the midrange, then a bar of B over A.
            x=0.50*sweep(0.04,0.40)+0.50*sweep(0.49,0.86)
            highs=sweep(0.18,0.72)
            mids=sweep(0.305,0.445)
            filterA=0.46*sweep(0.53,0.82)
            filterB=0.26*(1-sweep(0.04,0.28))
            send=9*sweep(0.21,0.33)*(1-sweep(0.41,0.67))
        default: // A's lows survive the tunnel until B is open to receive them.
            x=sweep(0.19,0.83)
            mids=sweep(0.39,0.67)
            highs=sweep(0.19,0.67)
            lows=sweep(0.43,0.58)
            filterA = -0.61*sweep(0.16,0.74)
            filterB=0.69*(1-sweep(0.10,0.423))
            send=26*arc
        }
        if let plan=generated {
            // Apply a nudge, never a second fader which could fill an
            // intentional break or open a channel that should be closed.
            x=clamp(x+0.32*(plan.position(t)-sweep(0,1))*4*x*(1-x))
            send+=12*plan.echo*arc
        }
        x+=(1-x)*sweep(0.76,0.87)
        let shape=EnvelopeBands(position:x)
        let top=shape.pair(highs,limit:0.53,lift:0.6)
        let body=shape.pair(mids,limit:0.76,lift:0.85)
        let bass=shape.pair(lows,lift:1.50)
        // Collision ducking acts mainly on the departing band. Its depth is
        // measured in fractions of a dB near the join, never a second kill.
        let air=0.042*contact.x
        let carve=0.06*contact.y+0.025*(generated?.midCut ?? 0)*arc
        let sub=0.047*contact.z
        // Close A *before* returning its dials. The final frame exactly
        // equals the user's starting trims, including their delay level.
        sa.returning(to:out,progress:sweep(0.87,1))
        sb.returning(to:into,progress:sweep(0.80,1))
        sa.offset(high:top.a-air*highs,mid:body.a-carve*mids,low:bass.a-sub*lows,
                  filter:filterA,gain:1-0.16*sweep(0.58,0.86),delay:send)
        sb.offset(high:top.b-air*(1-highs),mid:body.b-carve*(1-mids),low:bass.b-sub*(1-lows),
                  filter:filterB,gain:0.82+0.18*sweep(0,0.28))
        return (sa,sb,x,contact)
    }
}
