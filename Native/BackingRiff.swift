import AVFoundation
import Accelerate

/// Measure chords from the accompaniment and low notes from the separated
/// bass. A strong singer cannot win a pitch vote here. Every stroke starts
/// on a measured attack, even when successive strokes share the same key.
enum BackingRiff {
    private static let sampleRate = 44100
    private static let hop = 441

    // One reusable FFT for a whole window of the song. Onset detection
    // needs short windows. Resolving a voicing needs much longer windows.
    private final class Spectrum {
        let setup:FFTSetup
        var real=[Float](repeating:0,count:2048)
        var imag=[Float](repeating:0,count:2048)
        var power=[Float](repeating:0,count:2048)
        var work=[Float](repeating:0,count:4096)
        private var windows=[[Float]](repeating:[],count:17)
        init?() {
            guard let fft=vDSP_create_fftsetup(12,FFTRadix(kFFTRadix2)) else{return nil}
            setup=fft
        }
        deinit {vDSP_destroy_fftsetup(setup)}
        func read(_ samples:UnsafePointer<Float>,count:Int,log2n:vDSP_Length) {
            let n=1<<Int(log2n),w=count/128
            if windows[w].isEmpty {
                windows[w]=[Float](repeating:0,count:count)
                vDSP_hann_window(&windows[w],vDSP_Length(count),Int32(vDSP_HANN_NORM))
            }
            vDSP_vmul(samples,1,windows[w],1,&work,1,vDSP_Length(count))
            work.withUnsafeMutableBufferPointer { x in
                let head=x.baseAddress!
                (head+count).update(repeating:0,count:n-count)
                real.withUnsafeMutableBufferPointer { r in
                    imag.withUnsafeMutableBufferPointer { i in
                        var z=DSPSplitComplex(realp:r.baseAddress!,imagp:i.baseAddress!)
                        head.withMemoryRebound(to:DSPComplex.self,capacity:n/2) {
                            vDSP_ctoz($0,2,&z,1,vDSP_Length(n/2))
                        }
                        vDSP_fft_zrip(setup,&z,1,log2n,FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&z,1,&power,1,vDSP_Length(n/2))
                    }
                }
            }
        }
    }
    private struct Pulse {
        var level=0.0,flux=0.0
    }
    private struct Peak {
        let pitch:Double,power:Double
        var key:Int {Int(pitch.rounded())}
    }

    /// A real attack must lift pitched energy above its immediate
    /// surroundings. Use a local threshold so a soft verse is still usable
    /// when a loud drop occurs much later in the song.
    private static func attacks(_ line:[Pulse],bass:Bool)->[Int] {
        var result=[Int]()
        let last=line.count-1
        var loud=0.0,accent=0.0
        let gap=bass ? 10:8
        for i in 0...last {
            if i%50==0 {
                loud=0;accent=0
                for j in max(0,i-85)...min(last,i+135) {
                    loud=max(loud,line[j].level)
                    accent=max(accent,line[j].flux)
                }
            }
            let v=line[i].flux
            guard v>max(bass ? 0.0012:0.0010,accent*(bass ? 0.15:0.18)),
                  v>=line[max(0,i-1)].flux,v>line[min(last,i+1)].flux else{continue}
            var before=Double.greatestFiniteMagnitude,after=0.0,noise=0.0
            for j in max(0,i-7)...max(0,i-2) {before=min(before,line[j].level)}
            for j in i...min(last,i+6) {after=max(after,line[j].level)}
            for j in max(0,i-10)...max(0,i-3) {noise+=line[j].flux}
            guard after>=max(loud*0.14,0.004),
                  i<4 || after>before*1.36 || (v>noise*0.31 && v>after*0.43) else{continue}
            // Anchor the new stroke to the rise, not its loudest point.
            var at=i
            while at>0 && at>i-5 && line[at-1].level>max(before*1.09,after*0.26) {at-=1}
            if at>0 && at<last && line[at].level<after*0.20 && line[at+1].level<after*0.20 {at+=1}
            if let end=result.last,at-end<gap {
                if at>end+3 && v>line[end].flux*1.58 && line[end].level<after*0.55 {
                    result[result.count-1]=at
                }
            }else{result.append(at)}
        }
        return result
    }

    /// Keep real spectral peaks, discard octave copies and the obvious
    /// harmonics of a lower tone. Never fill in a third or fifth from a key.
    private static func voicing(_ spectrum:Spectrum,rate:Double,bass:Bool,width:Int)->([Double],Double) {
        let hz=rate/4096,low=Int((bass ? 28:84)/hz),high=Int((bass ? 166:1090)/hz)
        var peaks=[Peak](),maximum:Float=0
        var energy=0.0
        let s=spectrum.power
        for k in low...high {
            energy+=Double(s[k])
            guard s[k]>s[k-1],s[k]>=s[k+1] else{continue}
            maximum=max(maximum,s[k])
        }
        guard maximum>0.001,energy>0 else{return ([],0)}
        for k in low...high where s[k]>=maximum*(bass ? 0.048:0.063) && s[k]>s[k-1] && s[k]>=s[k+1] {
            let a=Double(s[k-1]),b=Double(s[k]),c=Double(s[k+1])
            let f=hz*(Double(k)+0.5*(c-a)/max(1e-14,2*b-a-c))
            let p=69+12*log2(f/440)
            if p.isFinite && (bass ? 21.0...52:40.0...85).contains(p) {
                peaks.append(Peak(pitch:p,power:b/Double(maximum)))
            }
        }
        guard !peaks.isEmpty else{return ([],0)}
        // The expected width of a Hann lobe changes with zero padding.
        let density=1.5*4096/Double(width)*Double(maximum)/energy
        let coverage=min(1,density*peaks.reduce(0){$0+$1.power})
        guard coverage>(bass ? 0.57:0.34) else{return ([],0)}
        if bass {
            var root=peaks.max{$0.power<$1.power}!
            if let low=peaks.first(where:{abs($0.pitch+12-root.pitch)<0.65 && $0.power>0.105}) {root=low}
            return ([root.pitch],min(1,0.45+0.55*coverage))
        }
        var valid=[Peak]()
        for tone in peaks {
            guard tone.power>0.095 || tone.pitch<57 else{continue}
            let harmonic=valid.contains { parent in
                let d=tone.pitch-parent.pitch
                if d<1.65 {return true}
                if abs(d-12)<0.58 || abs(d-24)<0.58 || abs(d-36)<0.58 {return true}
                return (abs(d-19.02)<0.48 || abs(d-27.86)<0.50 || abs(d-31.02)<0.51)
                    && parent.power>tone.power*0.45
            }
            if !harmonic {valid.append(tone)}
        }
        guard !valid.isEmpty else{return ([],0)}
        let floor=valid[0].pitch
        let ranked=valid.dropFirst().filter{$0.pitch-floor<17 && $0.power>0.13}.sorted{$0.power>$1.power}
        let chord=[floor]+ranked.prefix(2).map(\.pitch).sorted()
        let focus=min(1,0.50*coverage+0.45*min(1,density*3.5)+0.05)
        return (chord,focus)
    }

    static func follow(_ pcm:AVAudioPCMBuffer,origin:Double=0,bass:Bool=false)->[LeadNote] {
        let frames=Int(pcm.frameLength)
        guard origin.isFinite,origin>=0,frames>=6000,pcm.format.sampleRate==Double(sampleRate),
              pcm.format.channelCount==2,!pcm.format.isInterleaved,
              let data=pcm.floatChannelData,let fft=Spectrum() else{return []}
        let decimation=bass ? 8:4,n=frames/decimation
        let rate=Double(sampleRate)/Double(decimation)
        var signal=[Float](repeating:0,count:n)
        var dc:Float=0,previous:Float=0
        for i in 0..<n {
            var x:Float=0
            for j in 0..<decimation {
                x+=data[0][i*decimation+j]+data[1][i*decimation+j]
            }
            x/=Float(2*decimation)
            dc+=(x-dc)*(bass ? 0.014:0.046)
            previous+=(x-dc-previous)*(bass ? 0.22:0.77)
            signal[i]=previous
        }
        return signal.withUnsafeBufferPointer { ptr -> [LeadNote] in
            let s=ptr.baseAddress!,total=frames/hop
            var line=[Pulse](repeating:Pulse(),count:total)
            var old=[Float](repeating:0,count:120)
            let lo=bass ? 2:5,hi=bass ? 23:104
            for i in 0..<total {
                let mid=(i*hop+hop/2)/decimation
                var energy:Float=0
                let length=bass ? 127:145
                vDSP_rmsqv(s+max(0,min(n-length,mid-length/2)),1,&energy,vDSP_Length(length))
                guard energy.isFinite else{return []}
                line[i].level=Double(energy)
                if energy<0.001 {for k in lo...hi {old[k]=0};continue}
                let size=bass ? 256:384
                fft.read(s+max(0,min(n-size,mid-size/2)),count:size,log2n:9)
                var sum:Float=0
                for k in lo...hi {
                    let v=sqrtf(fft.power[k])
                    let diff=max(0,v-old[k])
                    sum+=diff*diff;old[k]=v
                }
                line[i].flux=Double(sqrtf(sum))/Double(size)
            }
            let hits=attacks(line,bass:bass)
            var notes=[LeadNote]()
            for (i,j) in hits.enumerated() {
                let stop=i+1<hits.count ? hits[i+1]:total
                guard stop>j+6 else{continue}
                var top=0.0,end=stop,quiet=0
                for k in j..<stop {
                    let level=line[k].level
                    top=max(top,level)
                    if level<max(0.0016,top*(bass ? 0.28:0.33)) {quiet+=1}else{quiet=0}
                    if quiet>=3 {end=k+1-quiet;break}
                }
                guard top>0.005,end>=j+(bass ? 9:7) else{continue}
                let first=j*hop/decimation,last=end*hop/decimation
                let width=min(bass ? 1024:1536,(last-first)/128*128)
                let lead=min((last-first-width)/2,Int(0.026*rate))
                fft.read(s+first+lead,count:width,log2n:12)
                let (pitches,clarity)=voicing(fft,rate:rate,bass:bass,width:width)
                guard let key=pitches.first,clarity>0.59 else{continue}
                var power:Float=0
                vDSP_rmsqv(s+first,1,&power,vDSP_Length(last-first))
                let t=origin+Double(j)*0.01,release=origin+Double(end)*0.01
                let note=LeadNote(start:t,end:release,midi:key,level:Double(power),confidence:clarity,
                                  curve:[0,0,0],chord:Array(pitches.dropFirst()))
                notes.append(note)
            }
            return notes
        }
    }
}
