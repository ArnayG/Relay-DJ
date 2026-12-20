import AVFoundation

// A queued phrase has room for temporary gestures. Keep one reference to the
// original settings across repeated drags, including a second drag mid-return.
// Actual handoffs have their own writers (the 5 ms exchange, printed transfer
// or the live desk). Never race those writers or invalidate their host time.
struct MixerReturn {
    struct Channel {
        var eq:MixerFrame.Knobs,level:Double,wet:Float
        init(_ deck:Deck) {
            eq=MixerFrame.Knobs(deck.knobs);level=deck.volume;wet=deck.fxAmount
        }
    }
    struct Position {
        let cross:Double,channels:[Channel]
        init(_ decks:[Deck],_ cross:Double) {
            self.cross=cross;channels=decks.map(Channel.init)
        }
    }
    let target:Position,start:Position,begin:Double,duration:Double
    static let settle=0.16
    static func length(_ q:QueuedMix)->Double {clamp(1.5*q.source.beat/q.source.speed,0.38,0.9)}
}

extension Booth {
    var mixProtected:Bool {hasLater || isBusy || performingSet}
    var transportHeld:Bool {
        preview != nil || jog != nil || manual.contains{$0.roll != nil || $0.bendBase != nil}
    }

    // Seek, key, tempo and stem edits invalidate a prepared timeline. Require
    // an explicit handback before changing it, including during background prep.
    func allowTransportTouch()->Bool {
        guard mixProtected else{return true}
        message=performingSet || mashup != nil ? "Take Over to edit decks":
            hasLater ? "Mix protected • Cancel Later to edit decks":"Mix protected • Cancel Mix to edit decks"
        return false
    }

    private func mixerGesture(_ move:(MixerReturn.Position?)->Void) {
        if !mixProtected {
            if cueMix != nil {stopListen()}
            move(nil)
            return
        }
        guard let q=later,!isBusy,!performingSet else{return}
        let duration=MixerReturn.length(q)
        let left=(q.start-decks[q.from].position)/q.source.speed
        guard left>QueuedMix.scheduleLead+duration+MixerReturn.settle+0.10 else{return}
        let target=mixerReturn?.target ?? MixerReturn.Position(decks,cross)
        move(target)
        mixerReturn=MixerReturn(target:target,start:.init(decks,cross),
                                begin:clock+MixerReturn.settle,duration:duration)
    }

    func setMixerKnob(_ side:Int,_ k:Int,_ value:Double) {
        guard value.isFinite,decks.indices.contains(side),(0...3).contains(k) else{return}
        mixerGesture { target in
            var v=clamp(value,-1,1)
            if let base=target?.channels[side].eq[k] {
                // A full filter swipe or a bass kill can remove the only kick.
                let travel=k==3 ? 0.30:0.42
                v=clamp(v,base-travel,base+travel)
            }
            decks[side].knob(k,v)
        }
    }
    func setMixerFX(_ side:Int,_ value:Double) {
        guard value.isFinite,decks.indices.contains(side) else{return}
        mixerGesture { target in
            let limit=Double(target?.channels[side].wet ?? 75)+40
            decks[side].fxAmount=Float(clamp(value,0,min(75,limit)))
        }
    }
    func setMixerVolume(_ side:Int,_ value:Double) {
        guard value.isFinite,decks.indices.contains(side) else{return}
        mixerGesture { target in
            let deck=decks[side]
            var v=clamp(value)
            if let base=target?.channels[side].level {
                // Keep an accepted destination above the same guard as ARM.
                v=clamp(v,min(base,max(base*0.65,deck.assistFloor)),base*1.2)
            }
            deck.volume=v;levels()
        }
    }
    func setMixerCross(_ value:Double) {
        guard value.isFinite else{return}
        mixerGesture { target in
            var v=clamp(value)
            if let target,let q=later {
                // Limit attenuation of the only playing deck to 3 dB.
                let distance=abs(target.cross-Double(q.from))
                let edge=acos(cos(distance*pi/2)*sqrt(0.5))*2/pi
                v=q.from==0 ? min(v,edge):max(v,1-edge)
            }
            cross=v;levels()
        }
    }
    func setMixerTempo(_ side:Int,_ value:Double,step:Bool=false) {
        guard value.isFinite,decks.indices.contains(side),jog?.i != side,allowTransportTouch() else{return}
        if cueMix != nil {stopListen()}
        let speed=decks[side].speed,base=manual[side].bendBase ?? speed.rate
        manual[side].bendID &+= 1;manual[side].bendBase=nil
        let v=step ? Double(base)+clamp(value,-0.0002,0.0002):value
        speed.rate=Float(clamp(v,0.8,1.2))
    }

    func driveMixerReturn(at now:Double) {
        guard let r=mixerReturn else{return}
        guard later != nil,!isBusy,!performingSet else{mixerReturn=nil;return}
        let t=clamp((now-r.begin)/r.duration)
        guard t>0 else{return}
        let p=t*t*(3-2*t)
        func glide(_ a:Double,_ b:Double)->Double {t>=1 ? b:a+(b-a)*p}
        for i in decks.indices {
            let d=decks[i],a=r.start.channels[i],b=r.target.channels[i]
            for k in 0...3 where a.eq[k] != b.eq[k] {d.knob(k,glide(a.eq[k],b.eq[k]))}
            if a.level != b.level {d.volume=glide(a.level,b.level)}
            if a.wet != b.wet {d.fxAmount=Float(glide(Double(a.wet),Double(b.wet)))}
        }
        if r.start.cross != r.target.cross {cross=glide(r.start.cross,r.target.cross)}
        levels()
        if t>=1 {mixerReturn=nil}
    }
}
