import AppKit
import AVFoundation

extension Deck {
    var fxAmount:Float {
        get {fx.mode == .echo ? echo.wetDryMix:fx.amount}
        set {
            let wet=newValue.isFinite ? min(75,max(newValue,0)):0
            fx.amount=wet
            if fx.mode == .echo {echo.wetDryMix=wet}
            publishFX()
        }
    }

    func publishFX() {
        // The stock echo sits after the tempo unit. The source effects are
        // before it, so the same beat length uses a different clock.
        let echoBeat=beat/max(0.1,Double(speed.rate))
        let seconds=(fx.mode == .echo ? fx.seconds(echoBeat):echoBeat*0.75)
        let safe=clamp(seconds,0.006,2)
        if abs(echo.delayTime-safe)>0.0001 {echo.delayTime=safe}
        stems.applyFX(fx.packet(beat:beat,grid:grid))
    }
}

extension Booth {
    func toggleFX(_ side:Int) {
        guard decks.indices.contains(side),!loading.contains(side) else{return}
        let d=decks[side]
        setMixerFX(side,d.fxAmount>0 ? 0:40)
        active=side
    }
    func selectFX(_ side:Int,mode:BeatEffect,division:Int?=nil) {
        guard decks.indices.contains(side),!loading.contains(side) else{return}
        let d=decks[side],idx=division ?? mode.initial
        guard mode.choices.indices.contains(idx) else{return}
        // Changing effect type with a live send would switch which processor
        // the recovery ramp controls halfway through a gesture.
        if mixProtected && (later==nil || d.fxAmount>0 || (mixerReturn?.target.channels[side].wet ?? 0)>0) {
            _=allowTransportTouch();return
        }
        if d.fxAmount>0 && cueMix != nil {stopListen()}
        let old=d.fxAmount
        if d.fx.mode == .echo && mode != .echo {d.echo.wetDryMix=0}
        d.fx=FXSelection(mode:mode,division:idx,amount:old)
        d.fxAmount=old
        var hint=mode.description+"   /   "+d.fx.label
        if mode != .crush && mode != .space {
            if d.track.bpm<=0 {hint+="   •   Free time (120 BPM reference)"}
            else if mode == .echo,d.fx.seconds(d.beat)/Double(d.speed.rate)>2 {hint+="   •   2 sec limit"}
            else {hint+=d.fx.label=="1" ? " beat":" beats"}
        }
        message=(side==0 ? "A   ":"B   ")+hint+(old==0 ? "   •   Press E to engage":"")
        active=side;needsDisplay=true
    }
    func showFX(_ side:Int,timing:Bool=false){
        guard decks.indices.contains(side),!loading.contains(side) else{return}
        let d=decks[side],menu=NSMenu(title:"Beat FX")
        let name=(side==0 ? "A":"B")+"   •   "+(timing ? d.fx.mode.description:"Beat FX")
        menu.addItem(withTitle:name,action:nil,keyEquivalent:"")
        func choice(_ mode:BeatEffect,_ label:String,_ id:Int?=nil){
            let item=menu.addItem(withTitle:label,action:#selector(pickFX(_:)),keyEquivalent:"")
            item.target=self;item.tag=side
            item.representedObject=[mode.rawValue,id ?? -1]
            item.state=d.fx.mode==mode && (id==nil || id==d.fx.division) ? .on:.off
        }
        if timing {
            for (i,v) in d.fx.mode.choices.enumerated() {
                let beats=d.fx.mode != .space && d.fx.mode != .crush
                choice(d.fx.mode,v+(beats ? (v=="1" ? " beat":" beats"):""),i)
            }
        }else{
            for mode in BeatEffect.allCases {choice(mode,mode.name+"   •   "+mode.description)}
        }
        menu.popUp(positioning:nil,at:NSPoint(x:side==0 ? 5:1327,y:timing ? 280:255),in:self)
    }
    @objc private func pickFX(_ sender:NSMenuItem){
        guard let code=sender.representedObject as? [Int],code.count==2,let mode=BeatEffect(rawValue:code[0]) else{return}
        selectFX(sender.tag,mode:mode,division:code[1]<0 ? nil:code[1])
    }
}
