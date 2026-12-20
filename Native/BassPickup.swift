import Foundation

/// A sung break can have a high RMS even when the kick has vanished.
/// Use the isolated kick graph and the full mix's low band together.
/// The same test runs at planning and playback from cached features.
struct BassPickup {
    let start:Int,end:Int

    private static func kick(_ graph:BassMap,_ at:Double,_ beat:Double)->Double {
        var peak=0.0
        for i in 0..<8 {peak=max(peak,graph.sample(at+Double(i)*beat/8).kick)}
        return peak
    }

    init?(_ a:ScoredSide,start origin:Double,beats:Int) {
        guard beats>=16,let map=a.map,let graph=a.bassMap else{return nil}
        let middle=beats/2
        func missing(_ i:Int)->Bool {
            let at=origin+Double(i)*a.beat
            return map.bass(at:at,beats:1)<0.34 && Self.kick(graph,at,a.beat)<0.28
        }
        // Leave single-beat rests and deliberately sparse openings alone.
        // Require an established groove before an empty downbeat.
        for i in stride(from:4,through:middle-4,by:4) {
            guard missing(i),missing(i-1) || missing(i+1),
                  map.bass(at:origin+Double(i-4)*a.beat,beats:3)>0.62 else{continue}
            var stop=i+1
            while stop<middle && missing(stop) {stop+=1}
            start=i;end=stop;return
        }
        return nil
    }

    /// Require an audible attack after a quiet pickup. A sustained synth
    /// or a single kick followed by silence cannot carry the lead.
    func hasDownbeat(_ b:ScoredSide,at t:Double)->Bool {
        guard let map=b.map,let graph=b.bassMap else{return false}
        return map.bass(at:t-2*b.beat,beats:2)<0.52 && map.bass(at:t,beats:1)>0.65 &&
               map.bass(at:t,beats:max(4,end-start))>0.63 && Self.kick(graph,t,b.beat)>0.55
    }

    /// Keep A's release and the overlap length fixed. If B would also
    /// lose its kick here, bring its downbeat forward by whole bars and
    /// let its voice join on a later, independently verified phrase.
    func landing(_ b:ScoredSide,hit:Double,beats:Int,voice:VocalPhrases,limit:Double)->Double? {
        let old=hit-Double(beats/2)*b.beat
        let advance=Double(beats/2-start)*b.beat
        let gap=old-advance,entry=old+advance
        guard voice.available,hit+advance<=limit,entry<=b.length*0.60,
              let map=b.map,let graph=b.bassMap,
              map.bass(at:gap,beats:1)<0.40,Self.kick(graph,gap,b.beat)<0.28,
              hasDownbeat(b,at:old),map.bass(at:entry,beats:8)>0.62,
              map.density(at:entry,beats:8)>0.66,!voice.seam(entry).midLine else{return nil}
        return hit+advance
    }
}
