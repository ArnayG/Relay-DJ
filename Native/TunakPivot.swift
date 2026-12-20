import AVFoundation

// A directional edit of the two local masters. The break after the last
// complete lyric is the new origin. Three outgoing beats hold four dhol hits.
enum TunakPivot {
    static let record="dalermehndi|tunaktunaktun"
    static func plan(_ a:Deck,_ b:Deck)->Edit? {
        AlbumRoute.tunak.plan(a,b)
    }

    // These are breaths measured on DÁKITI's isolated lead, in source
    // seconds. Several lines begin well before the next bass drum, so
    // cutting at the downbeat would carry the start of a new sentence.
    static func vocalOut(_ e:Edit)->Double {
        let beat=Int(((e.start+4*e.a.beat-0.35227)*110/60).rounded())
        let rest:Double
        switch beat {
        case 96:rest=52.23
        case 168:rest=91.32
        case 176:rest=95.22
        case 184:rest=100.25
        case 188:rest=102.44
        case 284:rest=155.15
        default:return 3
        }
        return clamp((rest-e.start)/e.unit,1.75,3.84)
    }

    // Centre of the lead fade, in incoming beats from the first dhol hit.
    static let response=3.355

    // Render on the normal edit worker. No source file or DSP setup ever
    // reaches the output callback. Hand back the exact next PCM sample.
    static func render(_ e:Edit)throws->AVAudioPCMBuffer {
        let a=e.a,b=e.b
        let entry=e.hit-16*b.beat
        let tail=Int((4*b.beat*rate).rounded())
        let count=Int((e.duration*rate).rounded()),landing=count-tail,hit=e.resumeFrame-tail
        // The kicks on A begin 15 ms before the marker. Include their
        // attack when looping the pickup or retriggering it on B's grid.
        let margin=0.060
        guard let meter=e.pivot,meter.old==3,meter.new==4,e.beats==16,
              a.speed==1,b.speed==1,
              let ka=a.bassMap?.kit(a,origin:e.start-margin,span:4*a.beat+margin),
              let kb=b.bassMap?.kit(b,origin:entry-margin,span:16*b.beat+margin),
              let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(count)),
              e.resumeFrame<Int(b.pcm.frameLength),hit>Int((16*b.beat+margin)*rate)+4 else{
            throw BuildFailure("Prepare both drum stems for the Tunak pivot")
        }
        out.frameLength=out.frameCapacity
        let width=e.unit*rate,bWidth=b.beat*rate
        let base=Int((e.start*rate).rounded()),start=base-ka.base
        guard start>=Int(0.06*width)+2,start+Int(4*width)+1<Int(ka.buffer.frameLength),
              hit-kb.base+1<Int(kb.buffer.frameLength),hit-kb.base>Int(16.12*bWidth)+1 else{
            throw BuildFailure("Drum stems do not match the album edits")
        }
        @inline(__always) func fade(_ u:Double)->Double {let x=clamp(u);return x*x*(3-2*x)}
        typealias Pair=SIMD2<Double>
        typealias Channels=UnsafePointer<UnsafeMutablePointer<Float>>
        @inline(__always) func at(_ p:Channels,_ n:Int)->Pair {
            Pair(Double(p[0][n]),Double(p[1][n]))
        }
        @inline(__always) func sample(_ p:Channels,_ t:Double)->Pair {
            let n=Int(t),v=at(p,n)
            return v+(at(p,n+1)-v)*(t-Double(n))
        }
        let cut=vocalOut(e)
        let phrase=a.stem?.excerpt(a.pcm,at:base,count:Int(4*width))
        defer {withExtendedLifetime((ka.buffer,kb.buffer,phrase)){}}
        let vox=phrase?.floatChannelData
        let dry=a.pcm.floatChannelData!,next=b.pcm.floatChannelData!
        let left=ka.buffer.floatChannelData!,right=kb.buffer.floatChannelData!
        let dest=out.floatChannelData!
        let intro=Int((cut-0.12)*width)
        for c in 0...1 {
            dest[c].update(from:dry[c]+base,count:intro)
            (dest[c]+landing).update(from:next[c]+hit,count:tail)
        }
        let pole=1-exp(-2*pi*168/rate),voicePole=1-exp(-2*pi*310/rate)
        let echoes=[Pair(0.45,0.19),Pair(0.11,0.29),Pair(0.15,0.07)]
        let delay=Int((0.75*width).rounded())
        var echoLow=Pair.zero,kickBody=Pair.zero,dholLow=Pair.zero
        for n in intro..<landing {
            let z=Double(n)/width
            var value=Pair.zero
            if z<9.85 {
                // Preserve A's last syllable, then play two complete groups
                // of three native kicks against two bars of dhol.
                let cycle=z<3.94 ? -1:z<6.94 ? 0:1
                let x=cycle<0 ? z:z-4-Double(cycle)*3
                var kit=sample(left,Double(start)+x*width)
                if x < -0.032 {
                    let before=sample(left,Double(start)+(x+(cycle==0 ? 4:3))*width)
                    kit+=(before-kit)*(1-fade((x+0.06)/0.028))
                }
                if z<cut+0.12 {
                    let original=at(dry,base+n)
                    kit=original+(kit-original)*fade((z-cut+0.12)/0.24)
                }
                let duck=1-0.13*fade((z-6.4)/2.9)
                value=kit*(duck*(1-fade((z-9.48)/0.37)))
            }
            if z<6.55,let vox {
                // A short stereo throw of only the singer. The delayed
                // copies at the incoming pulse never replay a second kick.
                var tap=Pair.zero
                for k in 0..<3 {
                    let j=n-(k+1)*delay
                    let t=Double(j)/width-cut
                    if t > -0.74 && t<0.12 {
                        let gate=fade((t+0.74)/0.13)*(1-fade((t+0.12)/0.24))
                        tap+=at(vox,j)*echoes[k]*gate
                    }
                }
                echoLow+=(tap-echoLow)*voicePole
                value+=tap-echoLow
            }
            if z>=3.92 {
                let distance=meter.distance(Double(landing-n)/width)
                let q=16-distance
                let pos=Double(hit)-distance*bWidth
                let kit=sample(right,pos-Double(kb.base))
                let full=sample(next,pos)
                dholLow+=(kit-dholLow)*pole
                // Begin the first whole response before its downbeat.
                let chant=fade((q-response+0.195)/0.39)
                let open=fade((q+0.10)/0.06)
                let release=fade((q-12.8)/2.95)
                let drum=kit-dholLow*((1-release)*0.65)
                let gain=1.34+0.15*fade((q-6.5)/1.5)
                let pickup=drum*gain+(full-kit)*(chant*(1.04+0.27*fade((q-4)/4)))
                value+=(pickup+(full-pickup)*release)*open
                // Tunak has almost no sub during this call. Move the same
                // kick onto B's pulse without speeding up its body. Ease it
                // away as the recording's own bass returns on beats 15–16.
                if q>=7.90 && q<14.76 {
                    let beat=floor(q+0.10),phase=q-beat
                    let envelope=fade((phase+0.095)/0.045)*(1-fade((phase-0.39)/0.19))
                    let body=sample(left,Double(start)+width+phase*bWidth)*envelope
                    kickBody+=(body-kickBody)*pole
                    let gain=0.72-0.36*fade((beat-8)/6)
                    value+=kickBody*gain
                }
            }
            dest[0][n]=Float(value.x);dest[1][n]=Float(value.y)
        }
        DrumSource.pickup.mark(out)
        EnvelopeSafety.apply(out)
        return out
    }
}
