import AVFoundation

// Windowed source levels, before the faders. Keep filtering and allocation
// outside the audio callback. Index with the actual transport, including seeks.
struct Spectrum {
    typealias Bands = SIMD3<Double> // high, mid, low
    private var bins = [Bands]()
    init(_ buffer: AVAudioPCMBuffer) {
        guard let p = buffer.floatChannelData else {return}
        let sr = buffer.format.sampleRate
        let lowCoef = 1-exp(-2*pi*170/sr), midCoef = 1-exp(-2*pi*2800/sr)
        let stride = Int(sr/10)
        var low = 0.0, body = 0.0
        let count = Int(buffer.frameLength)
        let left = p[0], right = p[buffer.format.channelCount == 2 ? 1:0]
        for start in Swift.stride(from:0,to:count,by:stride) {
            var power = Bands.zero
            let end = min(count,start+stride)
            for j in start..<end {
                let x = 0.5*Double(left[j]+right[j])
                low += lowCoef*(x-low)
                body += midCoef*(x-body)
                let signal = Bands(x-body,body-low,low)
                power += signal*signal
            }
            bins.append((power/Double(end-start)).squareRoot())
        }
    }
    func at(_ seconds:Double)->Bands {
        let index = max(0,seconds*10)
        let i = Int(index)
        guard i<bins.count else{return .zero}
        var sample = Bands.zero
        for j in (i-2)...(i+1) {
            let a = bins[max(0,min(j,bins.count-1))]
            let b = bins[max(0,min(j+1,bins.count-1))]
            sample += a+(b-a)*(index-Double(i))
        }
        return sample/4
    }
    func profile(_ start:Double,_ beat:Double)->[[Int]] {
        (0..<4).map { bar in
            var total = Bands.zero
            for n in 0..<16 {total += at(start+(Double(bar*16+n)/4)*beat)}
            return [2,1,0].map {Int(min(999,(total[$0]*1000/16).rounded()))}
        }
    }
}

extension Booth {
    func collision(_ a:Int,_ b:Int)->Spectrum.Bands {
        let left=spectra[a].at(decks[a].position),right=spectra[b].at(decks[b].position)
        return Spectrum.overlap(left,right)
    }
}
extension Spectrum {
    static func overlap(_ left:Bands,_ right:Bands)->Bands {
        let limit=Spectrum.Bands(0.052,0.12,0.14)
        var strength=Spectrum.Bands.zero
        for i in 0...2 {
            strength[i]=clamp((min(left[i],right[i])/limit[i]-0.18)/0.82)
        }
        return strength
    }
}
