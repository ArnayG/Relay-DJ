import Foundation

// A compact record of what two loops have in common. This travels with the
// transition so a rehearsal and the live mixer bend the same musical notes.
struct BassMatch:Codable,Equatable {
    let period:Int
    let shift:Double,rhythm:Double,contour:Double,confidence:Double
    let bends:[Float],level:[Float],color:Double
    let outgoing:[Float],incoming:[Float]
    var valid:Bool {
        (period==2 || period==4) && abs(shift)<=4.6 &&
        [rhythm,contour,confidence].allSatisfy{(0...1).contains($0)} && (-1...1).contains(color) &&
        [bends,level,outgoing,incoming].allSatisfy{$0.count==period*8 && $0.allSatisfy{$0.isFinite && abs($0)<=7}}
    }
    var description:String {
        String(format:"%d beats • %.0f%% rhythm • %+.1f st",period,100*rhythm,shift)
    }
    func amount(_ fraction:Double)->Double {
        // Two complete statements at the original pitch in an eight-bar edit.
        let start=Double(period)/16.0
        let u=clamp((fraction-start)/(0.62-start))
        return u*u*(3-2*u)
    }
    func value(_ array:[Float],at beat:Double)->Double {
        let n=array.count
        let cursor=(beat*8-0.5).truncatingRemainder(dividingBy:Double(n))+Double(n)
        let i=Int(cursor)
        return Double(array[i%n])+Double(array[(i+1)%n]-array[i%n])*(cursor-Double(i))
    }
}

// Both a decoded song and a library row can supply this. Searching the library
// for related grooves must never allocate an entire track of silent PCM.
struct BassSource {
    let map:BassMap,beat:Double,grid:Double,cents:Double,voice:VocalStem?
    init?(_ side:SongSide) {
        guard side.known,let graph=side.bassMap,graph.frames==side.pcm.frameLength else{return nil}
        map=graph;beat=side.beat;grid=side.grid;cents=side.cents;voice=side.stem
    }
    init?(_ track:Track,cents:Double,grid:Double?=nil) {
        guard let m=track.bassMap,let detail=track.analysis,track.bpm>0,m.frames==detail.frames else{return nil}
        map=m;beat=60/track.bpm;self.grid=grid ?? detail.grid;self.cents=cents;voice=track.stem
    }
}

// Measure a two-beat motif or a complete bar eight times per beat. Keeping
// the kick and bass envelopes separate prevents a pair of identical 4/4 kick
// patterns being mistaken for a bassline match.
private struct Motif {
    let at:Double,beats:Int
    let bass:[Double],pitch:[Double],certainty:[Double],onset:[Double],kick:[Double]
    let energy:Double,weight:Double,vocal:Double,color:Double,continuation:Double
    init?(_ src:BassSource,at point:Double,beats:Int) {
        guard point>=0,point+Double(beats)*src.beat<=src.map.duration else{return nil}
        let n=beats*8,delta=src.beat/8
        var bass=[Double](),pitch=[Double](),confidence=[Double](),onset=[Double](),kick=[Double]()
        var volume=0.0,quality=0.0,colorSum=0.0,db=0.0,drum=0.0
        for j in 0..<n {
            let t=point+Double(j)*delta
            let x=src.map.sample(t+delta*0.22),y=src.map.sample(t+delta*0.78)
            let p=x.confidence*x.bass>y.confidence*y.bass ? x:y
            let power=(x.bass+y.bass)*0.5
            let tone=clamp((p.confidence-0.19)*1.42)*min(1,p.bass*1.9)
            bass.append(power);pitch.append(p.pitch+src.cents/100)
            confidence.append(tone);onset.append(max(x.onset,y.onset))
            kick.append(max(x.kick,y.kick))
            volume+=power;quality+=tone;db+=max(x.db,y.db)
            colorSum+=p.brightness*tone;drum+=max(x.kick,y.kick)
        }
        let size=Double(n)
        guard volume>size*0.19,quality>size*0.14,db/size > -62,
              (bass.max() ?? 0)>0.43 else{return nil}
        at=point;self.beats=beats;self.bass=bass;self.kick=kick;self.pitch=pitch
        self.onset=onset;certainty=confidence;energy=volume/size;color=colorSum/quality
        vocal=src.voice?.voiced(point,point+Double(beats)*src.beat) ?? 0
        var follows=0.0
        for s in 0..<16 {
            let sample=src.map.sample(point+(Double(beats)+Double(s)/4)*src.beat)
            follows+=0.68*sample.bass+0.32*sample.kick
        }
        continuation=follows/16
        let pulse=Int(((point-src.grid)/src.beat).rounded())
        let downbeat=pulse%4==0 ? 0.10:pulse%2==0 ? 0.055:0
        let seam=abs(bass.first!-bass.last!)
        let accented=max(kick[0],kick[1])+max(onset[0],onset[1])
        weight=0.25*energy+0.22*quality/size+0.21*drum/size+0.10*accented+downbeat-0.11*seam
    }

    func compare(_ b:Motif)->BassMatch? {
        // Pitch-class offsets wrap around an octave. Use circular voting so
        // octave errors in fundamentals do not jump the bass by 12 semitones.
        func folded(_ x:Double)->Double {x-12*(x/12).rounded()}
        var sw=0.0,sx=0.0,sy=0.0,env=0.0,total=0.0,hits=0.0,attacks=0.0
        var drums=0.0,kickEnergy=0.0
        let n=bass.count
        for j in 0..<n {
            let w=min(certainty[j],b.certainty[j])
            let d=(b.pitch[j]-pitch[j])*pi/6
            sw+=w;sx+=w*cos(d);sy+=w*sin(d)
            env+=min(bass[j],b.bass[j]);total+=max(bass[j],b.bass[j])
            // Permit human onset variation of a fraction of a beat, not
            // arbitrary circular rotation that would invert the downbeats.
            let l=(j+n-1)%n,r=(j+1)%n
            let aa=onset[j]+0.4*(onset[l]+onset[r])
            let ab=b.onset[j]+0.4*(b.onset[l]+b.onset[r])
            hits+=min(aa,ab);attacks+=max(aa,ab)
            drums+=min(kick[j],b.kick[j]);kickEnergy+=max(kick[j],b.kick[j])
        }
        guard sw>=0.092*Double(n) else{return nil}
        let envelope=env/max(0.001,total)
        let accents=attacks<0.15 ? envelope:hits/attacks
        let pulse=kickEnergy<0.10 ? 0.35:drums/kickEnergy
        let rhythm=0.53*envelope+0.24*accents+0.23*pulse
        let offset=atan2(sy,sx)*6/pi,contour=clamp(hypot(sx,sy)/sw)
        guard envelope>=0.37,rhythm>=0.37,abs(offset)<=4.5,contour>=0.59 else{return nil}
        // Recover individual notes around the dominant interval. Smooth
        // adjacent eighth-beat observations and leave unvoiced gaps alone.
        var bends=[Float](),level=[Float]()
        for j in 0..<n {
            var sum=0.0,mass=0.0,shape=0.0,all=0.0
            for k in -2...2 {
                let i=(j+k+n)%n,u=Double(3-abs(k))
                let residual=folded(b.pitch[i]-pitch[i]-offset)
                let w=abs(residual)>2.6 ? 0:u*min(certainty[i],b.certainty[i])
                sum+=w*residual;mass+=w
                shape+=u*log((0.15+b.bass[i])/(0.15+b.energy)*(0.15+energy)/(0.15+bass[i]))
                all+=u
            }
            bends.append(Float(clamp(offset+sum/(mass+0.55),-5,5)))
            level.append(Float(clamp(exp(0.45*shape/all),0.70,1.26)))
        }
        let strength=min(1,sw/(Double(n)*0.36))
        let fit=clamp(0.53*rhythm+0.27*contour+0.20*strength)
        return BassMatch(period:beats,shift:offset,rhythm:rhythm,contour:contour,confidence:fit,
                         bends:bends,level:level,color:clamp(b.color-color,-1,1),
                         outgoing:bass.map(Float.init),incoming:b.bass.map(Float.init))
    }
}

struct BassPlan {
    let start:Double,hit:Double,match:BassMatch,score:Double
    // A two- or four-beat groove needs time to become recognizable before
    // we bend it. Saved four-bar mixes retain their original landing clock.
    static let bars=8
    static func supports(_ count:Int?) -> Bool { count==4 || count==bars }

    // A repeat must sound musical at both the seam and the point where B
    // continues. A saved cue may pin the exact first incoming beat.
    static func choose(_ a:BassSource,_ b:BassSource,start:ClosedRange<Double>,
                       preferred:Double,entry:Double,limit:Double,hints:EntryHints,
                       manual:Double?=nil,fixedHit:Double?=nil,automatic:Bool=false)->Self? {
        var best:Self?
        func anchors(_ source:BassSource,_ first:Double,_ last:Double,step:Int)->[Double] {
            guard last>=first else{return []}
            if last-first<0.0001 {return [first]}
            let unit=Double(step)*source.beat
            let origin=source.grid+ceil((first-source.grid)/unit)*unit
            guard origin<=last else{return []}
            return Array(stride(from:origin,through:last,by:unit))
        }
        for beats in [4,2] {
            let width=Double(beats)*b.beat
            let maxB=min(limit-width,b.map.duration-width-4*b.beat-0.40,b.map.duration*0.65)
            let left=anchors(a,start.lowerBound,start.upperBound,step:2).compactMap{Motif(a,at:$0,beats:beats)}
            guard !left.isEmpty else{continue}
            var marks=[Double]()
            if let fixedHit {marks=[fixedHit-width]}
            else if let manual {marks=[manual]}
            else {
                marks=anchors(b,max(0,b.grid),maxB,step:2)
                for t in hints.pads where t>=0 && t<=maxB && !marks.contains(where:{abs($0-t)<0.025}) {marks.append(t)}
            }
            let right=marks.compactMap{Motif(b,at:$0,beats:beats)}
            for first in left {
                for next in right {
                    if automatic && (first.vocal>0.30 || next.vocal>0.35 || next.continuation<0.20){continue}
                    guard next.continuation>=0.13,next.at+width<=limit+0.0001,next.at+width+4*b.beat<b.map.duration-0.1,
                          let match=first.compare(next),match.rhythm>=(automatic ? 0.55:0.50),match.confidence>=(automatic ? 0.70:0.65) else{continue}
                    let travel=abs(first.at-preferred)*(automatic ? 0.023:0.026)+abs(next.at-entry)*0.003
                    // Eight repeats magnify a stray syllable. Prefer a cleaner loop
                    // over a slightly closer spectral match with an exposed voice.
                    let voiceCost=first.vocal*1.32+next.vocal*0.91
                    let timing=0.26*hints.bonus(next.at,b.beat)+next.continuation*0.47
                    let color=abs(match.color)*0.16+abs(match.shift)*0.032
                    let shape=match.confidence*2.4+match.rhythm*0.85+match.contour*0.45
                    let bar=4*a.beat
                    let aligned=abs((first.at-a.grid).remainder(dividingBy:bar))<a.beat*0.18
                    let answer=abs((next.at+width-b.grid).remainder(dividingBy:4*b.beat)) < b.beat*0.18
                    let score=shape+timing+first.weight+next.weight-travel-voiceCost-color
                        + (beats==4 ? 0.36:0) + (aligned ? 0.15:0) + (answer ? 0.22:0)
                    if score>(best?.score ?? -Double.infinity) {
                        best=Self(start:first.at,hit:next.at+width,match:match,score:score)
                    }
                }
            }
        }
        return best
    }
}
