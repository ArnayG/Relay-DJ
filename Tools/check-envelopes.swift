import AVFoundation

// Offline, deterministic tests for every style. No output device, source
// recordings, neural model, microphone or active Relay window is required.
@main enum CheckEnvelopes {
    private static func make(_ n:Int)->AVAudioPCMBuffer {
        let pcm=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(n))!
        pcm.frameLength=pcm.frameCapacity
        for c in 0...1 {pcm.floatChannelData![c].update(repeating:0,count:n)}
        return pcm
    }

    // Real stereo voice excerpts, with one measurable frequency per singer.
    // Keep both the test sound and its index in this run's temporary directory.
    private static func song(_ root:URL,_ id:Int)throws->SongSide {
        let n=Int(24*rate),dry=make(n),voice=make(n)
        let a=dry.floatChannelData!,v=voice.floatChannelData!
        for j in 0..<n {
            let t=Double(j)*2*pi/rate
            let lead=Float(0.141*sin((id==0 ? 427.3:623.2)*t))
            let bed=Float(0.12*sin((id==0 ? 59.7:71.8)*t)+0.045*sin(197.2*t))
            v[id][j]=lead
            a[id][j]=lead+bed
            a[1-id][j]=bed
        }
        let file=root.appendingPathComponent("test"+String(id))
        try Data([0]).write(to:file)
        let pref=root.appendingPathComponent("stems-audio").appendingPathComponent(file.lastPathComponent)
        let wav=pref.appendingPathExtension("wav")
        do {
            var settings=stereo.settings;settings[AVLinearPCMIsNonInterleaved]=false
            let stream=try AVAudioFile(forWriting:wav,settings:settings)
            try stream.write(from:voice)
        }
        let mod=try file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate!
        let json:[String:Any]=["version":1,"path":file.path,"modified":mod.timeIntervalSince1970,"size":1,
            "frames":n,"sampleRate":Int(rate),"hop":0.1,"activity":[Double](repeating:0.96,count:240),"voicedSeconds":24]
        try JSONSerialization.data(withJSONObject:json).write(to:pref.appendingPathExtension("json"))
        var song=SongSide(dry,120,0,0,nil)
        song.level=1
        song.stem=VocalStem.find(file,in:root)
        guard song.stem != nil else{throw BuildFailure("Synthetic vocal unavailable")}
        return song
    }

    /// Independent band energy used to detect accidental double attenuation.
    /// This checks commanded gains. Filters, echoes and real songs have their
    /// own measurements in check-performance and check_transitions.
    private static func bandDB(_ f:MixerFrame,_ k:Int)->Double {
        let a=f.outLevel*cos(f.x*pi/2)*pow(10,MixerEQ.gainDB(f.out[k])/20)
        let b=f.inLevel*sin(f.x*pi/2)*pow(10,MixerEQ.gainDB(f.into[k])/20)
        return 20*log10(max(0.00001,hypot(a,b)))
    }

    private static func tone(_ clip:AVAudioPCMBuffer,_ channel:Int,_ hz:Double,_ at:Double,_ length:Double)->Double {
        let p=clip.floatChannelData![channel]
        let start=Int(at*rate),n=Int(length*rate)
        var a=0.0,b=0.0
        for j in 0..<n {
            let ph=Double(j)*2*pi*hz/rate
            let sample=Double(p[start+j])*(1-cos(2*pi*Double(j)/Double(n)))
            a+=sin(ph)*sample;b+=cos(ph)*sample
        }
        return 2*hypot(a,b)/Double(n)
    }

    private static func curves(_ a:SongSide,_ b:SongSide,_ report:Bool)throws {
        let high=Spectrum.Bands(repeating:1)
        let dense=DeskPlan(fader:[0.20,0.58,0.89],bassSwap:0.31,midCut:1,echo:0.54)
        let calm=DeskPlan(fader:[0.07,0.34,0.75],bassSwap:0.69,midCut:0.3,echo:0)
        let baseA=Strip(a),baseB=Strip(b)
        for k in moveNames.indices where !renderedMove(k) || liveExchange(k) || k==16 {
            var low=0.0,mid=0.0,top=0.0,highPoint=0.0,clash=0.0
            var invalid=false
            let desk = !renderedMove(k)
            let beats=desk ? DeskMotion.length(k,pulse:a.beat)/a.beat:Double(editBars(k)*4)
            let curve=ExchangeCurve(kind:k,beats:beats)
            var first=beats,last=0.0
            for plan in (desk ? [nil,dense,calm]:[nil]) {
                var cut:Double?
                for i in 0...1024 {
                    let t=Double(i)/1024
                    let f:MixerFrame
                    if desk {
                        let (u,v,x,_)=DeskMotion.frame(t,kind:k,out:baseA,into:baseB,
                                                       collision:plan==nil ? .zero:high,generated:plan)
                        f=MixerFrame(x:x,out:u.eq,into:v.eq,outLevel:u.level,inLevel:v.level)
                        if u.echo>75 || u.echo<0 || v.echo>75 || v.echo<0 {invalid=true}
                        if (i==0 || i==1024) && (u.echo != 0 || v.echo != 0) {invalid=true}
                    }else{f=curve.frame(t)}
                    if !(0...1).contains(f.x) || !f.outLevel.isFinite || !f.inLevel.isFinite {invalid=true}
                    if desk && (10...15).contains(k) && (0.518...0.53).contains(t) && (f.x<=0 || f.x>=1) {invalid=true}
                    if i==0 && (f.x != 0 || f.out != .zero || f.outLevel != 1) {invalid=true}
                    if i==1024 && (f.x != 1 || f.into != .zero || f.out != .zero || f.inLevel != 1 || f.outLevel != 1) {invalid=true}
                    for q in 0...3 {
                        if !(-1...1).contains(f.out[q]) || !(-1...1).contains(f.into[q]) {invalid=true}
                    }
                    if let v=f.lanes {
                        let a=v.out.x*v.gain*cos(f.x*pi/2),b=v.into.x*v.gain*sin(f.x*pi/2)
                        clash=max(clash,min(a,b))
                        if a<0.70 && cut==nil {cut=t*beats}
                    }else{
                        let lead=f.outLevel*cos(f.x*pi/2)*pow(10,MixerEQ.gainDB(f.out.y)/20)
                        if lead<0.70 && cut==nil {cut=t*beats}
                        let air=bandDB(f,0),body=bandDB(f,1),sub=bandDB(f,2)
                        low=min(sub,low);mid=min(body,mid);top=min(air,top)
                        highPoint=max(highPoint,air,body,sub)
                    }
                }
                if let cut {first=min(first,cut);last=max(last,cut)}
            }
            let expected=EnvelopeTiming.voiceOut(k,beats:beats)
            let detail=String(format:"%02d low %+.2f mid %+.2f high %+.2f max %+.2f dB",k,low,mid,top,highPoint)
            print(detail,String(format:"lead %.2f • %.2f…%.2f",expected,first,last),invalid ? "invalid controls":"")
            // The loop ceases to be an uninterrupted phrase at the first
            // repeat even when its fader remains open for several beats.
            if !report && k != 16 && max(abs(expected-first),abs(expected-last))>0.26 {
                throw BuildFailure("Planner no longer matches the vocal envelope of "+moveNames[k])
            }
            if !report && (invalid || clash>0.001 || min(low,mid,top)<(-4.0) || highPoint>1.15) {
                throw BuildFailure("Unbalanced live move "+detail)
            }
        }
    }

    private static func loops()throws {
        // Normal loop blends use eight beats. A fitted bass motif uses
        // sixteen. Both loop lengths must retain the two original trims.
        for length in [16.0,32.0] {
            for period in [2,4] {
            var curve=ExchangeCurve(kind:16,beats:length)
            let fill=[Float](repeating:0,count:period*8)
            curve.bassMatch=BassMatch(period:period,shift:0,rhythm:0.9,contour:0.89,confidence:0.86,
                                      bends:fill,level:fill,color:0,outgoing:fill,incoming:fill)
            curve.outgoing=SIMD4(0.15,-0.26,0.18,0.02)
            curve.incoming=SIMD4(-0.33,0.02,0.14,-0.01)
            curve.levelA=0.72;curve.levelB=0.91
            let initial=curve.frame(0),final=curve.frame(1)
            guard initial.out==curve.outgoing,initial.x==0,
                  final.x==1,final.out==curve.outgoing,final.into==curve.incoming,
                  final.outLevel==curve.levelA,final.inLevel==curve.levelB,
                  EnvelopeTiming.voiceOut(16,beats:length,period:period)==Double(period)
            else{throw BuildFailure("Matched loop did not preserve its control state")}
            var last=0.0
            for i in 0...1024 {
                let t=Double(i)/1024,f=curve.frame(t)
                guard f.x>=last-0.00001 else{throw BuildFailure("Loop fader reversed")}
                if t<0.60 && f.into.z > -0.99 {throw BuildFailure("Early second bassline")}
                if t>0.78 && t<0.90 && f.out.z > -0.99 {throw BuildFailure("Late first bassline")}
                if t>0.90 && f.out.z > -0.99 && f.x<0.99999 {throw BuildFailure("Live low shelf reset")}
                last=f.x
            }
            }
        }
    }

    /// Exercise both sampled kits and either kit by itself, at unrelated
    /// tempi. Each attack is a decaying stereo tone on its own source grid.
    private static func pads()throws {
        var total=0,worst=0.0
        for (a,b) in [(118.4,126.3),(97.3,143.0),(160.1,122.3)] {
            let width=60/a*1.04/0.96*rate
            func source(_ id:Int,_ bpm:Double)->EnvelopePercussion.Source {
                let beat=60/bpm
                let clip=make(Int(4*beat*rate)+2),p=clip.floatChannelData!
                for i in 0..<4 {
                    let frame=Int((Double(i)*beat*rate).rounded())
                    let hz=(i%2==0 ? 78.0:3100.0)*Double(id+1)
                    for n in 0..<Int(0.56*beat*rate) {
                        let t=Double(n)/rate
                        let value=Float(0.44*exp(-12*t)*sin(2*pi*t*hz))
                        p[0][frame+n]=value;p[1][frame+n]=value*0.82
                    }
                }
                return EnvelopePercussion.Source(buffer:clip,base:0,origin:0,beat:beat,
                                                 step:id==0 ? 0.96/1.04:1,map:nil)
            }
            let first=source(0,a),second=source(1,b)
            for k in [5,27] {
                for mode in 0...3 {
                    let bank=EnvelopePercussion(kind:k,landing:Int((8*width).rounded()),width:width,
                                               left:mode&1==0 ? nil:first,right:mode&2==0 ? nil:second)
                    if mode==0 || k==5 && mode==1 {
                        if bank != nil {throw BuildFailure("Missing kit used by the sampler")}
                        continue
                    }
                    guard let kit=bank else{throw BuildFailure("Expected an audible kit")}
                    let beats:[Double]=k==5 ? [3.5,4.5,5.5,6.5,7]:[4,4.5,5,5.5,6,6+1.0/3,6+2.0/3,7,7+1.0/3,7+2.0/3]
                    for beat in beats {
                        let p=kit.pcm.floatChannelData![0]
                        let at=Int((beat*width).rounded())-kit.first
                        var nearest=1200
                        for j in -120..<1200 where abs(p[at+j])>0.024 {nearest=min(nearest,abs(j))}
                        worst=max(worst,Double(nearest)/rate)
                        total+=1
                    }
                }
            }
        }
        if worst>0.005 {throw BuildFailure("Late or missing percussion pickup")}
        print("Isolated kit hits",total,"largest attack offset ms",worst*1000)
    }

    /// One C4 hit that is long enough even after the +7 pad speeds it
    /// up. Place it in A's opening bar so its attack really is in the mix.
    private static func pitchSource(_ a:SongSide)->SongSide {
        let n=Int(a.pcm.frameLength),dry=make(n)
        let first=Int(10.25*rate),count=Int(1.6*rate)
        let omega=2*pi*440*exp2(-9.0/12)/rate
        for c in 0...1 {
            let p=dry.floatChannelData![c]
            p.update(from:a.pcm.floatChannelData![c],count:n)
            for j in 0..<count {
                let x=Float(min(1,Double(min(j,count-j-1))/220))
                p[first+j]+=x*(Float(0.15*sin(Double(j)*omega))-p[first+j])
            }
        }
        var side=SongSide(dry,120,0,0,nil)
        side.stem=a.stem;side.instrumentalOnly=true
        return side
    }

    private static func attachPitch(_ e:inout Edit)throws {
        let notes=PitchCues(LeadSheet(voice:[],keys:[
            LeadNote(start:10.25,end:11.85,midi:60,level:0.11,confidence:1,curve:[0,0,0])
        ]),at:e.start,beat:e.a.beat,part:.keys,aCents:e.a.cents,bCents:e.b.cents)
        guard let excerpt=PitchDSP.excerpt(e.b.pcm,first:Int(e.hit*rate),count:Int(8*e.b.beat*rate)),
              let line=LeadSheet(voice:[],keys:BackingRiff.follow(excerpt,origin:e.hit))
                  .phrase(at:e.hit,beat:e.b.beat),
              let plan=notes.fit(line,hit:e.hit,beat:e.b.beat,ending:e.beats) else {
            throw BuildFailure("No single-cue test plan")
        }
        e.pitchPlan=plan
    }

    private static func pitchTarget(_ b:SongSide)->SongSide {
        let original=b.pcm,n=Int(original.frameLength),copy=make(n)
        let p=copy.floatChannelData!,first=Int(18*rate)
        let notes=[60,64,67,64],size=Int(rate*b.beat)
        for c in 0...1 {
            p[c].update(from:original.floatChannelData![c],count:n)
            for i in 0..<(4*size) {
                let hz=440*exp2(Double(notes[i/size]-69)/12)
                let envelope=min(1,Double(min(i%size,size-1-i%size))/170)
                // A pilot only on B distinguishes the actual recording
                // from a pad performing the same pitch at the same time.
                let pilot=0.018*sin(Double(i)*2*pi*5193/rate)
                p[c][first+i]=Float(envelope*(0.19*sin(Double(i%size)*2*pi*hz/rate)+pilot))
            }
        }
        var side=SongSide(copy,120,0,0,nil)
        side.instrumentalOnly=true;side.pitchPart = .keys
        return side
    }

    private static func pitchCheck(_ e:Edit,_ audio:AVAudioPCMBuffer)throws {
        guard let show=PitchPerformance.read(audio),show.measured,show.sample=="Keys",show.singleCue,show.reference==4,
              show.taps.count==4,show.span==4,
              show.taps.enumerated().allSatisfy({abs($0.element.at-Double(12+$0.offset))<0.06 &&
                abs($0.element.gate-1)<0.08}),
              show.active(11.8)==nil,show.active(12.1)==show.taps.first?.pad,show.active(16)==nil,
              show.next(11.5)==show.taps.first?.pad,EnvelopeTiming.voiceOut(e)==4,
              try JSONDecoder().decode(PitchPerformance.self,from:JSONEncoder().encode(show))==show
        else{throw BuildFailure("Missing pad score or phrase timing")}
        guard show.call==nil,
              show.section(at:8.75,beats:e.beats)=="DRUMS",
              show.section(at:12.75,beats:e.beats)=="PADS",
              tone(audio,0,5193,8*e.unit+0.06,0.21)<0.001,
              tone(audio,0,5193,12*e.unit+0.06,0.21)<0.001,
              tone(audio,0,5193,16*e.unit+0.06,0.21)>0.008 else{
            throw BuildFailure("Incoming hook leaked before the landing")
        }
        let notes=[60,64,67,64]
        var weakest=1.0
        for (i,tap) in show.taps.suffix(4).enumerated() {
            let expected=440*exp2(Double(notes[i]-69)/12)
            let frequency=show.labels[tap.pad]
            let at=tap.at*e.unit+0.018
            let correct=tone(audio,0,expected,at,0.106)
            let unpitched=tone(audio,0,427.3,at,0.106)
            guard frequency==["C4","E4","G4","E4"][i],correct>0.036,correct>4*unpitched else{
                throw BuildFailure("Wrong note or no real sample on pad \(tap.pad+1)")
            }
            weakest=min(weakest,correct)
        }
        guard LeadSheet(voice:[],keys:[]).phrase(at:0,beat:e.b.beat)==nil else{
            throw BuildFailure("Invented notes in silence")
        }
        let release=Int((e.beats*e.unit*rate).rounded())
        for c in 0...1 {
            let raw=e.b.pcm.floatChannelData![c],pcm=audio.floatChannelData![c]
            let j=Int(audio.frameLength)-1
            guard abs(pcm[j]-raw[e.resumeFrame-1])<0.00001,
                  abs(pcm[release+140]-raw[Int(e.hit*rate)+140])<0.004 else{
                throw BuildFailure("Pitch Play missed the incoming attack")
            }
        }
        print("Pitch Play",show.taps.count,"stabs • weakest matched note",weakest)
    }

    /// A real pickup, repeated pitch with a deliberate rest, long held
    /// note, and a syncopation. The reference times do not lie on the
    /// half-beat grid. Check the printed pad score AND the sound it drives.
    private static func irregular(_ a:SongSide)throws {
        let expected:[(Int,Double,Double)]=[(62,0.13,0.24),(64,0.55,0.16),(64,0.87,0.54),
            (67,1.53,0.27),(66,2.17,0.95),(62,3.39,0.52)]
        let clip=make(Int(12*rate))
        let p=clip.floatChannelData!
        for (key,t,len) in expected {
            let f=440*exp2(Double(key-69)/12)
            let first=Int(((2+t)*rate).rounded()),size=Int((len*rate).rounded())
            for i in 0..<size {
                let env=min(1,Double(i)/110,Double(size-1-i)/110)
                let x=Float(0.22*env*sin(2*pi*f*Double(i)/rate))
                p[0][first+i]=x;p[1][first+i]=x
            }
        }
        var b=SongSide(clip,120,0,0,nil)
        b.musicalKey="F#m";b.instrumentalOnly=true;b.pitchPart = .keys
        for speed in [0.963,1,1.046] {
            var left=pitchSource(a);left.speed=speed;left.locked=true
            b.speed=speed;b.locked=true
            guard var edit=Edit(prepared:left,next:b,style:36,exit:18,hit:2) else{throw BuildFailure("Phrase setup")}
            try attachPitch(&edit)
            let rendered=try edit.render()
            guard let score=PitchPerformance.read(rendered),score.taps.count==expected.count,score.span==8 else{
                throw BuildFailure("Lost a pickup or filled a rest")
            }
            for (event,tap) in zip(expected,score.taps) {
                let at=(tap.at-8)*edit.unit/b.speed,gate=tap.gate*edit.unit/b.speed
                let f=440*exp2(Double(event.0-69)/12)
                let sec=tap.at*edit.unit
                let level=tone(rendered,0,f,sec+0.024,0.095)
                let held=tone(rendered,0,f,sec+tap.gate*edit.unit-0.119,0.085)
                guard abs(at-event.1/speed)<0.027,abs(gate-event.2/speed)<0.035,
                      min(level,held)>0.028 else{throw BuildFailure("Wrong pitch, onset or held length at \(at) \(gate) \(level) \(held)")}
            }
            let empty=tone(rendered,0,440*exp2(-5.0/12),8*edit.unit+1.93,0.145)
            guard empty<0.010 else{throw BuildFailure("Sound in B’s rest")}
        }
        let blank=make(Int(12*rate))
        var noLead=SongSide(blank,120,0,0,nil)
        noLead.musicalKey="Am"
        let none=Edit(prepared:a,next:noLead,style:36,exit:18,hit:2)!
        guard (try? none.render())==nil else{throw BuildFailure("A key signature produced a made-up performance")}
        print("Incoming phrase • 3 deck speeds, held notes, pickups, rests and refusal on silence passed")
    }

    /// Simultaneous but unrelated vocals, synth and bass. A single key
    /// detector on the dry mix would choose the louder singer throughout.
    private static func parts()throws {
        let width=0.47
        let voice=make(Int(rate*9)),keys=make(Int(rate*9)),low=make(Int(rate*9))
        func strike(_ pcm:AVAudioPCMBuffer,_ pitch:Double,_ beat:Double,_ length:Double,_ level:Double) {
            let t=Int((rate*width*beat).rounded()),n=Int((rate*width*length).rounded())
            let omega=2*pi*440*exp2((pitch-69)/12)/rate
            for j in 0..<n {
                let env=min(1,Double(min(j,n-1-j))/132)
                let x=Float(sin(Double(j)*omega)*level*env)
                pcm.floatChannelData![0][t+j]+=x;pcm.floatChannelData![1][t+j]+=x
            }
        }
        let attacks=[0.0,0.76,1.5,2.248,3,3.51,4,4.75,5.5,6.25,7.017,7.50]
        let roots=[58,61,58,61]
        let subs=[30,35,35,30,32,32]
        for bar in [0,8] {
            for i in 0..<8 {strike(voice,Double(71-i%4),Double(bar+i),0.85,0.30)}
            for (i,t) in attacks.enumerated() {
                let note=Double(roots[i/3])
                strike(keys,note,t+Double(bar),0.34,0.10)
                strike(keys,66,t+Double(bar),0.34,0.14)
            }
            for (i,t) in [1.5,2.5,3.5,5.5,6.5,7.5].enumerated() {
                strike(low,Double(subs[i]),t+Double(bar),0.42,0.20)
            }
        }
        let s=LeadSheet(voice:LeadTracker.follow(voice),keys:BackingRiff.follow(keys),
                        bass:BackingRiff.follow(low,bass:true))
        guard let riff=s.phrase(at:0,beat:width),riff.part == .keys,
              let sub=s.phrase(at:0,beat:width,part:.bass),sub.part == .bass,
              !s.voice.isEmpty,riff.notes.count==attacks.count,sub.notes.map(\.key)==subs,
              LeadSheet(voice:s.voice,keys:[]).phrase(at:0,beat:width)==nil,
              LeadSheet(voice:s.voice,keys:s.keys).phrase(at:0,beat:width,part:.bass)==nil,
              LeadSheet(voice:s.voice,keys:[],bass:s.bass).phrase(at:0,beat:width)==nil else {
            throw BuildFailure("Confused the backing riff, bass or vocal")
        }
        for (i,n) in riff.notes.enumerated() {
            guard n.key==roots[i/3],n.chord.isEmpty,
                  abs(n.start-attacks[i]*width)<0.023,abs(n.length-0.34*width)<0.032 else{
                throw BuildFailure("Missed a backing chord at \(i) • \(n.key) \(n.chord) \(n.start)")
            }
        }
        let upper=PitchCues(captured:58,duration:0.5,part:.keys,shift:0,beat:width)
        let lower=PitchCues(captured:30,duration:0.5,part:.bass,shift:0,beat:width)
        guard let score=upper.fit(riff,hit:0,beat:width,ending:8),
              let bass=lower.fit(sub,hit:0,beat:width,ending:8),
              bass.register==0,score.taps.map(\.pad)==[4,4,4,7,7,7,4,4,4,7,7,7] else{
            throw BuildFailure("Incorrect pad assignment or bass register")
        }
        let source=make(Int(rate*0.50)),subSource=make(Int(rate*0.50))
        strike(source,58,0,0.97,0.17);strike(subSource,30,0,0.97,0.17)
        guard let keysBank=score.bank(source),let bassBank=bass.bank(subSource),
              let demo=score.audition(keysBank,beat:width),
              let other=bass.audition(bassBank,beat:width) else{
            throw BuildFailure("No pitch rehearsal")
        }
        for (i,tap) in score.taps.enumerated() {
            let base=Double(roots[i/3])
            let start=tap.at*width+0.018
            guard tone(demo,0,440*exp2((base-69)/12),start,0.105)>0.024,
                  tone(demo,0,440*exp2(-3.0/12),start,0.105)<0.014 else{
                throw BuildFailure("Expected only the moving part on pad \(tap.pad+1)")
            }
        }
        for (tap,key) in zip(bass.taps,subs) {
            let hz=440*exp2(Double(key-69)/12)
            guard tone(other,0,hz,tap.at*width+0.018,0.138)>0.055 else{
                throw BuildFailure("Bass fundamental is missing on pad \(tap.pad+1)")
            }
        }
        print("Backing parts • 12 single-cue strikes, 6 offbeat bass hits, independent vocal and no cross-part fallback passed")
    }

    private static func prints(_ a:SongSide,_ input:SongSide,_ report:Bool)throws {
        for k in moveNames.indices where renderedMove(k) && !liveExchange(k) && k != 16 {
            let b=k==PitchArrange.style ? pitchTarget(input):input
            let left=k==PitchArrange.style ? pitchSource(a):a
            guard var e=Edit(prepared:left,next:b,style:k,exit:18,hit:18) else{throw BuildFailure("Cannot plan "+moveNames[k])}
            if k==PitchArrange.style {try attachPitch(&e)}
            let then=ProcessInfo.processInfo.systemUptime
            let audio=try e.render()
            let ms=1000*(ProcessInfo.processInfo.systemUptime-then)
            if k==PitchArrange.style {try pitchCheck(e,audio)}
            let n=Int(audio.frameLength),land=n-Int(4*b.beat*rate),p=audio.floatChannelData!
            var step:Float=0,peak:Float=0,edge:Float=0
            for c in 0...1 {
                edge=max(edge,abs(p[c][0]-a.pcm.floatChannelData![c][Int((e.start*rate).rounded())]))
                edge=max(edge,abs(p[c][n-1]-b.pcm.floatChannelData![c][e.resumeFrame-1]))
                for j in 1..<n {
                    guard p[c][j].isFinite else{throw BuildFailure("Nonfinite audio in "+moveNames[k])}
                    step=max(step,abs(p[c][j]-p[c][j-1]))
                    peak=max(peak,abs(p[c][j]))
                }
            }
            let detail=String(format:"%02d peak %.4f step %.5f edge %.6f %.1f ms",k,peak,step,edge,ms)
            print(detail)
            if !report && (edge>0.0001 || peak>1 || step>0.07 || land<=0) {throw BuildFailure("Splice issue "+detail)}
            if k==29 {
                let down=tone(audio,1,623.2*pow(2,-5.0/12),2.55,0.10)
                let back=tone(audio,1,623.2,2.78,0.13)
                let stray=tone(audio,0,427.3,3.2,0.24)
                print("Hook tease down, back, late A leakage",down,back,stray)
                if !report && (down<0.07 || back<0.07 || stray>0.004) {throw BuildFailure("Hook pad order")}
            }
            if k==28 || k==31 {
                let at=k==28 ? 7.27:0.41
                let old=tone(audio,0,427.3,at,0.055)
                let new=tone(audio,1,623.2,at,0.055)
                print("Voice at",at,"seconds • A",old,"B",new)
                if !report && (old<0.087 || new>0.01) {throw BuildFailure("Two singers before the handoff")}
            }
            if k==5 {
                let natural=tone(audio,0,427.3,2.55,0.35)
                let coast=tone(audio,0,427.3,3.61,0.26)
                if !report && (natural<0.068 || coast>natural*0.25) {throw BuildFailure("Reloop or vinyl coast missing")}
            }
        }
    }

    static func main()throws {
        let report=CommandLine.arguments.contains("--report")
        let manager=FileManager.default
        let root=manager.temporaryDirectory.appendingPathComponent("Envelope-"+UUID().uuidString)
        try manager.createDirectory(at:root.appendingPathComponent("stems-audio"),withIntermediateDirectories:true)
        defer {try? manager.removeItem(at:root)}
        let a=try song(root,0),b=try song(root,1)
        try curves(a,b,report)
        try loops()
        try pads()
        try prints(a,b,report)
        try irregular(a)
        try parts()
        let burst=make(44100),ch=burst.floatChannelData!
        for i in 10000...10500 {ch[0][i]=1.8;ch[1][i] = -0.63}
        EnvelopeSafety.apply(burst)
        for i in 10000...10500 {
            guard ch[0][i]<=0.955,abs(ch[0][i]*0.35+ch[1][i])<0.00001 else{throw BuildFailure("Stereo gain mismatch")}
        }
        // The first B attack used to be multiplied by zero on the downbeat.
        for c in 0...1 {
            a.pcm.floatChannelData![c].update(repeating:0,count:Int(a.pcm.frameLength))
            b.pcm.floatChannelData![c].update(repeating:0,count:Int(b.pcm.frameLength))
        }
        b.pcm.floatChannelData![1][Int(18*rate)]=0.6
        for k in [5,6,7,8,9,18,19,24,25,26,27] {
            let e=Edit(prepared:a,next:b,style:k,exit:18,hit:18)!
            let clip=try e.render()
            let attack=clip.floatChannelData![1][Int(clip.frameLength)-Int(4*rate*b.beat)]
            if report {print("Attack",k,attack)}
            else if abs(attack-0.6)>0.00001 {throw BuildFailure("Missing first attack in "+moveNames[k])}
        }
        if !report {print("All \(moveNames.count) moves passed envelope and synthetic print checks.")}
    }
}
