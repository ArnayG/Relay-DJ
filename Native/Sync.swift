import AVFoundation
import AppKit

// Find the nearest matching fraction of a beat, including across beat zero.
func beatCorrection(_ source:Double,_ target:Double)->Double {
    let delta=target-source
    return delta-delta.rounded()
}

extension Booth {
    @discardableResult
    func syncDeck(_ i:Int, assisted:Bool=false)->Bool {
        let deck=decks[i],leader=decks[1-i]
        guard deck.track.bpm>0,leader.track.bpm>0 else {
            if !assisted {message="Sync needs a beat grid on both decks"}
            return false
        }
        let ratio=leader.track.bpm*Double(leader.speed.rate)/deck.track.bpm
        guard (0.8...1.2).contains(ratio),!assisted || (0.94...1.06).contains(ratio) else {
            if !assisted {message="Tempo change exceeds ±20%"}
            return false
        }
        deck.speed.rate=Float(ratio)
        if !assisted && deck.running && leader.running && deck.loopStart==nil {
            let here=deck.position
            let difference=beatCorrection((here-deck.grid)/deck.beat,(leader.position-leader.grid)/leader.beat)
            let target=here+difference*deck.beat
            if abs(difference)>0.01 && target>=0 && target<deck.duration {
                deck.seek(target,play:true)
            }
        }
        if !assisted {message=deck.running && leader.running && deck.loopStart==nil ? "Tempo and beat aligned":"Tempo matched";recommend(reset:false)}
        return true
    }

    func cueDown(_ i:Int){
        guard allowTransportTouch() else{return}
        cancel();active=i
        let d=decks[i]
        d.loopStart=nil
        if d.running {d.seek(d.cue,play:false);return}
        if abs(d.position-d.cue)>0.002 {
            d.cue=d.position;d.manualCue=true;d.seek(d.cue,play:false);recommend(reset:false);return
        }
        guard ready() else{return}
        preview=i
        d.seek(d.cue,play:true)
    }
    func cueUp(){
        if let i=preview {let d=decks[i];d.seek(d.cue,play:false);preview=nil}
    }
}
