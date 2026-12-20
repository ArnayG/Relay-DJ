import Foundation

/// Wall time and consumed source samples are different clocks. The hardware
/// starts each new player on its own render quantum. Measure that offset across
/// the body of the song and pay it back before the next pair is armed.
struct SetTransport {
    private(set) var origin:Double?
    private var last=0.0,filtered=0.0,trim=0.0
    var skipped=false
    mutating func arrive(_ row:SetRow,now:Double,position:Double) {
        if origin==nil || skipped || row.at==0 {
            origin=now-row.at-max(0,(position-row.cue)/row.tempo)
        }
        last=now;filtered=0;trim=0;skipped=false
    }
    func time(_ now:Double)->Double? {origin.map{max(0,now-$0)}}
    mutating func adjust(_ row:SetRow,deck:Deck,now:Double,remaining:Double,overlap:Double) {
        guard let wall=time(now),deck.running else{return}
        let room=remaining-overlap
        // Leave the entire phrase unmodified for phase lock and rehearsed edits.
        if room<=3 || wall-row.at<0.65 {
            trim=0;deck.speed.phaseTrim=1;last=now;return
        }
        let dt=min(0.5,max(0,now-last))
        guard dt>0.10 else{return}
        last=now
        let ahead=row.end-remaining-wall
        guard abs(ahead)<3 else{trim=0;deck.speed.phaseTrim=1;return}
        filtered+=(ahead-filtered)*(1-exp(-dt/0.65))
        // Keep the normal tempo slider and pitch target untouched. A small,
        // slowly varying correction is sufficient even for consecutive cuts.
        let desired=abs(filtered)<0.018 ? 0:clamp(-filtered/max(10,(room-3)*0.54),-0.003,0.003)
        trim+=clamp(desired-trim,-dt*0.001,dt*0.001)
        deck.speed.phaseTrim=Float(1+trim)
    }
}
extension SetRow {
    var overlap:Double {
        if style<0 {return 0}
        return Double((blendBars ?? editBars(style))*4)*(track.bpm>0 ? 60/track.bpm:0.5)/tempo
    }
}

extension Booth {
    var setTime:Double? {performingSet ? setTransport.time(clock):nil}
    var timeToMix:Double? {
        guard let elapsed=setTime,setRows.indices.contains(setIndex) else{return nil}
        return max(0,setRows[setIndex].end-setRows[setIndex].overlap-elapsed)
    }
}
