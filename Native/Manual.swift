import AppKit
import AVFoundation

struct ManualState {
    var mode = 0
    var quantize = true
    var track: Int?
    var extra = [Double?](repeating:nil,count:4)
    var loopIn: Double?
    var saved: (start:Double,length:Double)?
    var bendBase: Float?
    var bendID = 0
    var roll: (pad:Int, position:Double, running:Bool, previousStart:Double?, previousSpan:Double)?
    var cueSpan = 4.0
}

extension Booth {
    // A measured grid needs evidence here, not just a plausible average
    // BPM. A hand-corrected grid and the built-in demo clocks are explicit.
    private func cueGridTrusted(_ d:Deck,near p:Double)->Bool {
        guard (40...240).contains(d.track.bpm),p.isFinite else{return false}
        if d.track.file==nil {return true}
        guard let a=d.track.analysis,a.grid==d.grid,a.bpm==d.track.bpm else{return false}
        if a.manualGrid {return true}
        let pulse=d.grid+((p-d.grid)/d.beat).rounded()*d.beat
        return (a.phrases.confidence ?? 0)>=0.47 && (a.phrases.pulseAgreement ?? 0)>=0.60 &&
               a.phrases.pulses != nil && a.phrases.timingTrust(at:pulse,half:8)>=0.62
    }

    // Only quantize the launch. A saved pickup or syllable retains its
    // exact sample, even when it is deliberately off the metrical grid.
    private func scheduleHotCue(_ i:Int,_ j:Int,_ at:Double)->Bool {
        let d=decks[i],other=decks[1-i],p=d.position
        guard !assist,manual[i].quantize,manual[i].mode==0,!pitchOpen[i],d.running,
              !performingSet,!isBusy,!hasLater,exchange==nil,phaseLock==nil,alignment==nil,
              jog==nil,preview==nil,loading.isEmpty,manual[i].bendBase==nil,
              manual[i].roll==nil,d.loopStart==nil,d.mixLoop==nil,d.edit==nil,
              programSide==i,d.programGain>0.01,d.duration-p>d.beat+0.08,
              at>=0,at<d.duration,cueGridTrusted(d,near:p),cueGridTrusted(d,near:at) else{return false}
        if other.running {
            let now=mach_absolute_time()
            let a=d.track.bpm*Double(d.speed.effectiveRate),b=other.track.bpm*Double(other.speed.effectiveRate)
            guard other.mixLoop==nil,manual[1-i].bendBase==nil,cueGridTrusted(other,near:other.position),
                  abs(a-b)<0.003*a,let lhs=d.beatAtHost(now),let rhs=other.beatAtHost(now),
                  abs(beatCorrection(lhs,rhs))<0.08 else{return false}
        }
        return d.stems.queueHotCue(j,at:min(Int(d.buffer.frameLength)-1,Int((at*rate).rounded())),grid:d.grid,beat:d.beat)
    }

    private func manualTime(_ i:Int, _ time:Double) -> Double {
        let d=decks[i]
        guard manual[i].quantize, d.track.bpm>0 else {return time}
        let beat=((time-d.grid)/d.beat).rounded()
        return clamp(d.grid+beat*d.beat,0,d.duration-1/rate)
    }

    private func loopRegion(_ i:Int,_ at:Double,_ length:Double,_ position:Double) {
        let d=decks[i]
        let first=max(0,min(d.duration-length,at))
        let span=min(d.duration-first,length)
        guard span>=0.025, ready() else {return}
        d.loopStart=first
        d.customLoop=span
        manual[i].saved=(first,span)
        manual[i].loopIn=nil
        d.seek(position>=first && position<first+span ? position:first,play:true)
    }

    func manualTap(_ i:Int,_ j:Int) {
        let d=decks[i],p=d.position
        d.stems.cancelHotCue()
        switch manual[i].mode {
        case 5:playPitch(i,j)
        case 0,4:
            let cue:Double? = j<4 ? d.pads[j]:manual[i].extra[j-4]
            if NSEvent.modifierFlags.contains(.shift) || cue==nil {
                let at=manualTime(i,p)
                savePad(i,j,at)
                message="Saved cue \(j+1) at \(timeString(at))"
            } else if let at=cue,ready() {
                if manual[i].mode==4 {
                    if let start=d.loopStart,abs(start-at)<0.001 {
                        d.loopStart=nil;d.seek(p,play:d.running)
                    } else {
                        let span=min(manual[i].cueSpan*d.beat,d.duration-at)
                        guard span>=0.025 else {message="Too little music after this cue";return}
                        loopRegion(i,at,span,at)
                    }
                } else if !scheduleHotCue(i,j,at) {d.loopStart=nil;d.seek(at,play:true)}
            }
        case 1:
            let jump=[-1,-4,-8,-16,1,4,8,16][j]
            let at=clamp(p+Double(jump)*d.beat,0,d.duration-1/rate)
            d.loopStart=nil; d.seek(at,play:d.running)
        case 3:
            guard ready() else {return}
            let span=min(d.duration,d.beat*pow(2,Double(j-5)))
            let snapped=d.grid+floor((p-d.grid)/span)*span
            let left=manual[i].quantize && d.track.bpm>0 ? snapped:p
            manual[i].roll=(j,p,d.running,d.loopStart,d.loopLength)
            d.loopStart=clamp(left,0,max(0,d.duration-span))
            d.customLoop=span
            d.seek(p,play:true)
        default:
            let length=pow(2.0,Double(j-2))*d.beat
            manual[i].cueSpan=length/d.beat
            if d.loopStart != nil && abs(d.loopLength-length)<0.001 {
                d.loopStart=nil; d.seek(p,play:d.running)
            } else {
                let left=manual[i].quantize && d.track.bpm>0
                    ? d.grid+floor((p-d.grid)/length)*length:p
                loopRegion(i,left,length,p)
            }
        }
    }

    // The source node's unwrapped sample clock advances through each repeated
    // slice, including any pitch change. Resume the original, unheard playhead.
    func manualRelease(_ side:Int?=nil) {
        for i in manual.indices where side==nil || side==i {
            guard let roll=manual[i].roll else {continue}
            manual[i].roll=nil
            let d=decks[i]
            guard manual[i].track==d.track.index else {continue}
            var next=roll.position+(roll.running ? d.renderPosition:0)
            d.loopStart=roll.previousStart
            if let left=roll.previousStart {
                d.customLoop=roll.previousSpan
                next=left+max(0,next-left).truncatingRemainder(dividingBy:roll.previousSpan)
            }
            if next>=d.duration {d.seek(0,play:false)}
            else {d.seek(next,play:roll.running)}
        }
    }

    private func bend(_ i:Int,_ sign:Float) {
        let d=decks[i], buffer=d.buffer
        let base=manual[i].bendBase ?? d.speed.rate
        manual[i].bendBase=base
        manual[i].bendID+=1
        let token=manual[i].bendID
        let temporary=base*(1+sign*0.04)
        d.speed.rate=temporary
        DispatchQueue.main.asyncAfter(deadline:.now()+0.22){[weak self] in
            guard let self,self.manual[i].bendID==token else{return}
            self.manual[i].bendBase=nil
            if d.buffer===buffer && abs(d.speed.rate-temporary)<0.0001 {d.speed.rate=base}
        }
    }

    func manualPads(_ i:Int,_ side:Double){
        let d=decks[i],c=colors[i]
        if manual[i].track != d.track.index {
            manual[i]=ManualState(track:d.track.index)
        }
        let mode=manual[i].mode
        func cap(_ name:String,_ x:Double,_ y:Double,_ width:Double,_ height:Double,
                 _ on:Bool=false,_ action:@escaping ()->Void) {
            let r=R(x:side+x,y:y,width:width,height:height)
            self.pressFace(r) {
                keycap(r,fill:on ? color(0x212326):color(0x393b3e))
                if on {box(R(x:r.minX+5,y:y+3,width:width-10,height:2),c,1)}
                label(name,r.offsetBy(dx:0,dy:on ? 1:0),height>30 ? 14:11,on ? c:white)
            }
            hits.append((r,{[unowned self] in
                guard !self.loading.contains(i) else{return}
                self.active=i;self.cancel();action()
            }))
        }
        let names=["CUE","JMP","LOOP","ROLL","C-LP","PITCH"]
        let offsets=[0.0,28,55,91,125,156,196]
        for j in names.indices {
            cap(names[j],offsets[j],282,offsets[j+1]-offsets[j]-2,24,j==mode){[unowned self] in
                self.selectPadBank(i,j)
                if j==3 {self.message="Hold a roll pad. Release to catch up."}
                if j==4 {self.message="Cue loop · \(String(format:"%g",self.manual[i].cueSpan)) beats. Select length in LOOP."}
            }
        }
        let pending=d.stems.pendingPad
        for j in 0..<8 {
            let name:String,on:Bool
            if mode==0 || mode==4 {
                let position:Double?=j<4 ? d.pads[j]:manual[i].extra[j-4]
                let set=position != nil
                name=dropPad(i)==j ? landingName(i):set ? String(j+1):"+ \(j+1)"
                on=mode==0 ? (pending.map{$0==j} ?? set) : (set && abs((d.loopStart ?? -1)-(position ?? -2))<0.001)
            } else if mode==1 {
                name=["−1","−4","−8","−16","+1","+4","+8","+16"][j]
                on=false
            } else if mode==3 {
                name=["1/32","1/16","⅛","¼","½","1","2","4"][j]
                on=manual[i].roll?.pad==j
            } else {
                name=["¼","½","1","2","4","8","16","32"][j]
                on=d.loopStart != nil && abs(d.loopLength-pow(2.0,Double(j-2))*d.beat)<0.001
            }
            cap(name,Double(j%4)*49,311+Double(j/4)*35,47,32,on){[unowned self] in self.manualTap(i,j)}
        }
        cap("IN",0,386,39,25,manual[i].loopIn != nil){[unowned self] in
            let pos=d.position
            if d.loopStart != nil {d.loopStart=nil;d.seek(pos,play:d.running)}
            self.manual[i].loopIn=self.manualTime(i,pos)
        }
        cap("OUT",42,386,40,25){[unowned self] in
            guard let first=self.manual[i].loopIn else {self.message="Set loop IN first";return}
            let span=self.manualTime(i,d.position)-first
            guard span>=0.025 else {self.message="Set OUT after IN";return}
            self.loopRegion(i,first,span,first)
        }
        cap(d.loopStart==nil ? "RELOOP":"EXIT",85,386,66,25,d.loopStart != nil){[unowned self] in
            if d.loopStart != nil {
                let p=d.position
                d.loopStart=nil; d.seek(p,play:d.running)
            } else if let prior=self.manual[i].saved {self.loopRegion(i,prior.start,prior.length,prior.start)}
            else {self.message="Set IN and OUT or select a beat loop first"}
        }
        cap("Q",154,386,40,25,manual[i].quantize && d.track.bpm>0){[unowned self] in
            guard d.track.bpm>0 else{self.message="No beat grid. Jump and loop pads use 0.5 s units.";return}
            self.manual[i].quantize.toggle()
            self.message=self.manual[i].quantize ? "Q on • playing master cues launch on beat when timing is reliable":"Q off • pads launch immediately"
        }
        cap(d.fx.mode.name,0,417,60,25,d.fxAmount>0){[unowned self] in self.toggleFX(i)}
        cap("−",66,417,37,25){[unowned self] in self.bend(i,-1)}
        text("BEND",side+105,423,11,muted,48,.center)
        cap("+",157,417,37,25){[unowned self] in self.bend(i,1)}
        text("TEMPO",side,449,11,muted)
        text(String(format:"%+.1f%%",(d.speed.rate-1)*100),side+94,446,14,c,100,.right,true)
        line(side+11,482,side+183,482,bg,6)
        for j in 0...16 {
            let x=side+11+Double(j)*10.75
            line(x,488,x,j%4==0 ? 497:492,j==8 ? white:muted)
        }
        fader(side+97+clamp(Double(d.speed.rate)-1,-0.2,0.2)*430,482,vertical:false)
        hits.append((R(x:side,y:464,width:194,height:38),{[unowned self] in
            self.cancel();self.active=i
            let reset=self.clicks==2
            self.drag={ [unowned self] p in self.setMixerTempo(i,reset ? 1:1+(Double(p.x)-80-side-97)/430)}
        }))
    }
}
