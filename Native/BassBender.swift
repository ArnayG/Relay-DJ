import AVFoundation

// Overlap-add in the isolated bass stem, at one quarter of the deck sample
// rate. Moving the read heads inside short windows changes pitch while each
// attack and the end of the loop stay tied to their original source time.
enum BassBender {
    static let sampleRate=11025.0

    static func render(_ dry:[Float],match:BassMatch,beat:Double,
                       note:(Double)->Double)->[Float] {
        let radius=384,step=96,count=dry.count
        guard count>2*radius else{return dry}
        var sum=[Float](repeating:0,count:count)
        var weights=[Float](repeating:0,count:count)
        let window=(0..<(radius*2)).map{Float(0.5-0.5*cos(Double($0)*pi/Double(radius)))}
        var offset=0.0,previousRate=1.0,lastHz=65.0
        @inline(__always) func at(_ index:Double)->Float {
            let x=clamp(index,0,Double(count-2))
            let i=Int(x)
            return dry[i]+(dry[i+1]-dry[i])*Float(x-Double(i))
        }
        func pitchPeriod(_ c:Int,_ estimate:Double)->Int {
            // Match cycles in the actual waveform near a read-head reset.
            // The search is within one musical period of the detected note.
            let low=max(32,Int(estimate*0.88)),high=min(508,Int(estimate*1.12))
            guard c>=high+96,c+96<count,high>=low else{return Int(estimate.rounded())}
            var best=Int(estimate.rounded()),bestCost=Double.infinity
            for distance in low...high {
                var error=0.0,energy=0.0000001
                for i in stride(from:c-96,to:c+96,by:4) {
                    let x=Double(dry[i]),y=Double(dry[i-distance])
                    error+=(x-y)*(x-y);energy+=x*x+y*y
                }
                let cost=error/energy+0.25*abs(Double(distance)-estimate)/estimate
                if cost<bestCost {bestCost=cost;best=distance}
            }
            return best
        }

        for center in stride(from:0,to:count+step,by:step) {
            let time=Double(center)/sampleRate,z=time/beat
            let amount=match.amount(Double(center)/Double(count))
            let semitones=match.value(match.bends,at:z)*amount
            let speed=exp2(semitones/12)
            let measured=note(time)
            if measured>26 && measured<220 {lastHz=measured}
            let period=sampleRate/lastHz
            offset+=Double(step)*((previousRate+speed)*0.5-1)
            if abs(offset)>0.56*period {
                let cycle=Double(pitchPeriod(center,period))
                offset-=cycle*(offset/cycle).rounded()
            }
            previousRate=speed
            let lo=max(0,center-radius),hi=min(count,center+radius)
            for i in lo..<hi {
                let weight=window[i-center+radius]
                let pos=Double(center)+offset+Double(i-center)*speed
                sum[i]+=at(pos)*weight
                weights[i]+=weight
            }
        }
        // Gradually adopt B's pattern of accents and upper harmonics. Avoid
        // driving the bass stem harder merely because B was mastered louder.
        var low=0.0
        let coefficient=1-exp(-2*pi*153/sampleRate)
        for i in 0..<count {
            let y=Double(sum[i])/Double(max(0.001,weights[i]))
            low+=coefficient*(y-low)
            let amount=match.amount(Double(i)/Double(count))
            let gain=match.value(match.level,at:Double(i)/(sampleRate*beat))
            let tone=y+amount*match.color*0.95*(y-low)
            let target=Float(tone*(1+amount*(gain-1)))
            sum[i]=dry[i]+Float(clamp(amount*9))*(target-dry[i])
        }
        return sum
    }

    // Add only the difference from the original bass. The singer, kick and
    // hats stay on the grid and the rest of the stereo recording is untouched.
    static func apply(_ match:BassMatch,to loop:AVAudioPCMBuffer,side:SongSide,at start:Double)->Bool {
        let period=Double(match.period)*side.beat
        let pre=min(80,max(0,Int((start*sampleRate).rounded())))
        guard match.valid,let map=side.bassMap,let channels=loop.floatChannelData,
              let source=map.excerpt(side,at:start-Double(pre)/sampleRate,
                                     count:pre+Int(ceil(period*sampleRate))+2) else{return false}
        let n=Int(loop.frameLength),count=(n+3)/4
        let width=period*sampleRate
        let overlap=Double(min(309,max(88,Int((start*rate).rounded()))))/4
        @inline(__always) func at(_ x:Double)->Float {
            let p=max(0,Double(pre)+x),j=Int(p)
            return source[j]+(source[j+1]-source[j])*Float(p-Double(j))
        }
        var dry=[Float](repeating:0,count:count)
        for i in 0..<count {
            let x=Double(i).truncatingRemainder(dividingBy:width)
            var v=at(x)
            // Match the very same pre-roll used in the stereo loop.
            // Fading the isolated bass to zero here used to reintroduce
            // a step when subtracting it from an already smooth seam.
            let d=clamp(1-(width-x)/overlap)
            if d>0 {v+=(at(x-width)-v)*Float(d*d*(3-2*d))}
            dry[i]=v
        }
        let bent=render(dry,match:match,beat:side.beat){ t in
            let p=map.sample(start+t.truncatingRemainder(dividingBy:period))
            return p.confidence>0.33 ? 440*exp2((p.pitch-69)/12):0
        }
        for i in 0..<n {
            let index=i/4,next=min(count-1,index+1)
            let f=Float(i%4)*0.25
            let delta=(bent[index]-dry[index])*(1-f)+(bent[next]-dry[next])*f
            for c in 0...1 {
                let y=channels[c][i]+delta
                let magnitude=abs(y)
                channels[c][i]=magnitude<0.91 ? y:(y<0 ? -1:1)*(0.91+0.085*tanh((magnitude-0.91)/0.085))
            }
        }
        return true
    }
}
