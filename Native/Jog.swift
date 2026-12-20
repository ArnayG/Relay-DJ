import AppKit
import AVFoundation

struct JogTouch {
    let i:Int,center:NSPoint,start:Double,base:Float,wasPlaying:Bool,vinyl:Bool,slip:Bool,began:Double
    var remote=false
    var previous:NSPoint,lastTime:Double,angularVelocity=0.0
}

extension Booth {
    // Vinyl bypasses the time-stretch path and its channel gain. Follow
    // crossfader and trim changes even while a finger holds the needle still.
    func syncScratchGain(){
        guard let touch=jog,touch.vinyl else{return}
        let deck=decks[touch.i]
        deck.scratch.volume=deck.programGain
    }
    func grabJog(_ i:Int,at center:NSPoint,remotePoint:NSPoint?=nil){
        guard jog==nil else{return}
        let down=remotePoint ?? self.down
        let distance=hypot(down.x-center.x,down.y-center.y)
        guard distance<=111,allowTransportTouch(),ready(),!loading.contains(i) else{return}
        cancel();active=i
        let d=decks[i],playing=d.running
        let start=d.position,base=manual[i].bendBase ?? d.speed.rate
        manual[i].bendID+=1;manual[i].bendBase=nil;d.speed.rate=base
        let vinyl=vinylMode[i] || !playing
        jog=JogTouch(i:i,center:center,start:start,base:base,wasPlaying:playing,vinyl:vinyl,
            slip:slipMode[i],began:clock,remote:remotePoint != nil,previous:down,lastTime:clock)
        if vinyl {
            d.seek(start,play:false)
            syncScratchGain()
            d.scratch.begin(d.buffer,at:start)
        }
        if remotePoint==nil {drag={ [weak self] pt in self?.moveJog(pt) }}
    }
    func moveJog(_ point:NSPoint){
        guard var touch=jog,point != touch.previous else{return}
        let d=decks[touch.i],now=clock
        let ax=touch.previous.x-touch.center.x,ay=touch.previous.y-touch.center.y
        let bx=point.x-touch.center.x,by=point.y-touch.center.y
        // atan2 of cross and dot keeps the motion continuous across 12 o'clock.
        // Across the spindle, use a linear scrub to avoid a half-turn jump.
        let delta:Double
        if min(hypot(ax,ay),hypot(bx,by))<25 || ax*bx+ay*by<0 {
            delta=Double(bx-ax)/72
        }else{delta=atan2(Double(ax*by-ay*bx),Double(ax*bx+ay*by))}
        let seconds=delta*0.9/pi
        if touch.vinyl {
            d.held=clamp(d.held+seconds,0,d.duration-1/rate)
            d.scratch.move(to:d.held)
        }else{
            let velocity=seconds/max(0.008,now-touch.lastTime)
            touch.angularVelocity=0.55*touch.angularVelocity+0.45*clamp(velocity,-2,2)
            d.speed.rate=touch.base*Float(1+0.08*touch.angularVelocity)
        }
        touch.previous=point;touch.lastTime=now;jog=touch
    }
    func releaseJog(){
        guard let j=jog else{return}
        jog=nil;if !j.remote {drag=nil}
        let d=decks[j.i]
        d.speed.rate=j.base
        guard j.vinyl else{return}
        d.scratch.end()
        var destination=j.slip && j.wasPlaying ? j.start+(clock-j.began)*Double(j.base):d.held
        if let s=d.loopStart {
            let length=d.loopLength
            destination=s+((destination-s).truncatingRemainder(dividingBy:length)+length).truncatingRemainder(dividingBy:length)
        }
        d.seek(destination,play:j.wasPlaying && destination<d.duration)
    }
}
