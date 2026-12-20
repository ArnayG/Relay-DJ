import Foundation

// Estimate the last active musical section, independently of trailing silence,
// a long DJ outro or the nominal file length. Scores are relative to this mix.
struct Ending {
    let beat:Double
    let at:Double,reason:String
    static func find(_ side:SongSide,words:[Word],earliest:Double)->Self? {
        let unit=side.beat,length=side.length
        let first=max(side.position+1.3*side.speed,earliest)
        let last=length-max(1.2,unit*3)
        guard first<last,unit>0 else{return nil}
        guard let map=side.map,side.known else{
            // Free timing can still have an extended silent tail.
            let data=side.pcm.floatChannelData![0]
            var i=Int(side.pcm.frameLength)-1
            let floor=Int(max(first,length*0.44)*rate)
            while i>floor && abs(data[i])<0.012 {i-=31}
            return .init(beat:unit,at:clamp(Double(i)/rate-6,first,last),reason:"Before the fade")
        }

        let count=max(1,Int((length-side.grid)/(4*unit)))
        struct Bar {
            var body=0.0,lead=0.0,low=0.0
            var power:Double {body*0.45+lead*0.21+low*0.34}
        }
        var bars=[Bar](),lastLine=0.0
        for j in 0..<count {
            let t=side.grid+Double(j*4)*unit
            var bass=map.bass(at:t)
            if let graph=side.bassMap {
                var low=0.0,kick=0.0
                for k in 0..<24 {
                    let p=graph.sample(t+(Double(k)+0.5)*unit/6)
                    low+=p.bass;kick+=p.kick
                }
                bass=bass*0.35+clamp(low/12)*0.48+clamp(kick/13)*0.17
            }
            let active=side.stem?.voiced(t,t+4*unit) ?? (words.contains{$0.start<t+4*unit && $0.end>t} ? 0.66:0)
            let body=map.density(at:t)
            bars.append(Bar(body:body,lead:active,low:bass))
            if active>0.28 && body>0.36 {lastLine=t+4*unit}
        }
        let powers=bars.map(\.power).sorted()
        let strong=max(0.1,powers[Int(Double(count-1)*0.84)])
        func mean(_ lo:Int,_ hi:Int)->Bar {
            let lo=max(0,lo),hi=min(count,hi)
            guard lo<hi else{return Bar()}
            var sum=Bar()
            for j in lo..<hi {
                sum.body+=bars[j].body;sum.lead+=bars[j].lead;sum.low+=bars[j].low
            }
            let n=Double(hi-lo)
            return Bar(body:sum.body/n,lead:sum.lead/n,low:sum.low/n)
        }

        // A breakdown isn't the end if another sustained, full-energy
        // passage remains. Ignore single late ad-libs and isolated FX hits.
        let lastStrong=(0..<count).last{j in
            let phrase=mean(j-3,j+1)
            return phrase.power>=strong*0.83 && phrase.body>0.43
        } ?? max(0,count-6)
        let horizon=side.grid+Double(max(0,lastStrong-9)*4)*unit
        let from=max(first,min(horizon,length*0.86),length*0.48)
        let maxAt=max(first,min(last,length-4*unit))
        let target=clamp(side.grid+Double(lastStrong*4)*unit,first,maxAt)
        let start=min(from,maxAt)
        var options=map.boundaries(from:start,through:maxAt)
        for j in 0..<count {
            let t=side.grid+Double(j*4)*unit
            if t>=start && t<=maxAt && !options.contains(where:{abs($0.at-t)<unit/2}) {
                options.append(.init(at:t,weight:0,rise:0))
            }
        }
        var winner:Self?,high = -Double.infinity
        for point in options {
            let t=point.at,i=Int(((t-side.grid)/(4*unit)).rounded())
            let before=mean(i-5,i),after=mean(i,i+4),tail=mean(i+1,count)
            let lastBurst=mean(i-2,i)
            let release=before.power-after.power
            let stillAhead=Double(max(0,lastStrong-i))/5
            let nearLastLine=lastLine>0 && abs(t-lastLine)<6*unit
            let cut=words.contains{$0.confidence>0.48 && $0.start<t-0.08 && $0.end>t+0.08}
            let stemAcross=(side.stem?.voiced(t-0.15,t+0.15) ?? 0)>0.60
            let room=clamp((length-t)/(8*unit))
            let drive=(0.65*before.power+0.35*lastBurst.power)/strong
            let riseCost=max(0,point.rise)*1.25
            var score=min(1.2,drive)*1.45+release*3.18+(before.power-tail.power)*1.05
            score+=0.57*min(1.5,point.weight)+0.45*room+(nearLastLine ? 0.38:0)
            score-=stillAhead*0.84+riseCost+(cut ? 1.9:stemAcross ? 0.64:0)
            score-=abs(t-target)/max(1,40*unit)*0.43
            if i>=count-1 {score-=0.6}
            if score>high {
                high=score
                let reason=nearLastLine ? "After the last vocal":
                    before.low-after.low>0.15 ? "Last bass release":release>0.10 ? "Before the outro":"Last full phrase"
                winner=Self(beat:unit,at:t,reason:reason)
            }
        }
        return winner ?? Self(beat:unit,at:target,reason:"Last full phrase")
    }
}

extension Ending {
    // An open-ended performance uses the set builder's adaptive pace, capped
    // at the last worthwhile phrase. Look either side of the target for a
    // complete lyric, an energy release and room to hear the current hook.
    func livePhrase(_ a:SongSide,words:[Word],window:AutoWindow,drop:Double?)->Self {
        let target=window.target
        guard target+4*a.beat<at else{return self}
        let low=window.low
        let high=min(at,window.high)
        guard low<high else{return self}
        let vocals=VocalPhrases(a,words)
        let release=vocals.release(proposed:target,starts:low...high,after:0,playingFrom:a.position,near:target)
        let bar=max(0.10,4*a.beat)
        var best=release,score = -Double.infinity
        var marks=a.map?.boundaries(from:low,through:high) ?? []
        var t=a.grid+ceil((low-a.grid)/bar)*bar
        while t<=high {
            if !marks.contains(where:{abs($0.at-t)<0.1}) {marks.append(.init(at:t,weight:0,rise:0))}
            t+=bar
        }
        for mark in marks {
            let x=mark.at
            guard !words.contains(where:{$0.start<x-0.05 && $0.end>x+0.06 && $0.confidence>=0.44}) else{continue}
            let before=a.map?.density(at:x-bar) ?? 0.5
            let after=a.map?.density(at:x+bar/2) ?? 0.5
            let singing=a.stem?.voiced(x-0.2,x+0.15) ?? 0
            let protected=drop.map{x >= $0-2*bar && x < $0+4*bar} ?? false
            var value=mark.weight+before*0.7+(before-after)*0.8-mark.rise*0.72
            value-=abs(x-release)*0.068+singing*0.9+(protected ? 2.8:0)
            if value>score {best=x;score=value}
        }
        return Self(beat:beat,at:best,reason:"Full Auto • phrase release")
    }
}
