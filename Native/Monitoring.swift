import AppKit

extension Booth {
    // Both surfaces use exactly the same private routing and toggle. The
    // iPad never opens a picker on top of the performer's Mac.
    func cueChannel(_ index:Int,canSelect:Bool) {
        guard decks.indices.contains(index),!loading.contains(index) else{return}
        if audition.monitoring === decks[index] {
            stopListen();message="Headphone cue off";return
        }
        if audition.deviceName==nil,canSelect {stopListen();audition.selectOutput()}
        guard let name=audition.deviceName else{message="Choose a separate headphone output on the Mac";return}
        guard decks[index].edit==nil else{message="Finish this transition before cueing the deck";return}
        stopListen()
        do {
            try audition.monitor(decks[index])
            message="PFL \(index==0 ? "A":"B")   /   "+name
        }catch{message=error.localizedDescription}
    }

    func previewMenu(){
        guard !preparingSet,!performingSet else{return}
        let menu=NSMenu(title:"Set preview output")
        for (tag,title) in ["Main speakers","Headphones  •  "+(audition.deviceName ?? "Select output…")].enumerated() {
            let item=menu.addItem(withTitle:title,action:#selector(setPreviewRoute(_:)),keyEquivalent:"")
            item.target=self;item.tag=tag
            item.state=(audition.privateSetPreview == (tag==1)) ? .on:.off
        }
        menu.popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil)
    }
    @objc private func setPreviewRoute(_ item:NSMenuItem){
        guard !preparingSet,!performingSet else{return}
        stopListen()
        audition.privateSetPreview=item.tag==1
        if audition.privateSetPreview {
            if audition.deviceName==nil {audition.selectOutput()}
            setStatus=audition.deviceName.map{"Preview • "+$0} ?? "Headphones unavailable • choose OUT"
        }else{setStatus="Preview • main speakers"}
    }

    private func outputPicker() {
        stopListen();audition.selectOutput()
        message=audition.deviceName.map{"Headphones • "+$0} ?? "Private output off"
    }
    func cueHeader() {
        let stop=audition.isPlaying || listening || audition.monitoring != nil
        if assist {
            button(stop ? "STOP":"P  CUE",R(x:98,y:8,width:55,height:30),white,stop,11){[unowned self] in
                if stop {self.stopListen()}else{self.listen(rehearse:false)}
            }
        }
        let name=audition.deviceName
        let output=assist ? "OUT ▾":name.map{String($0.prefix(13))+" ▾"} ?? "CUE OUT ▾"
        button(output,R(x:assist ? 156:98,y:8,width:assist ? 51:109,height:30),white,name != nil,11){[unowned self] in self.outputPicker()}
        let x=217.0,width=assist ? 43.0:70.0,gain=Double(audition.phonesLevel)
        text("PHONES",x-5,7,10,name==nil ? muted:gold,width+10,.center)
        line(x,29,x+width,29,bg,5)
        line(x,29,x+width*gain,29,name==nil ? muted:gold,3)
        disc(x+width*gain,29,4,white)
        hits.append((R(x:x-7,y:6,width:width+14,height:34),{[unowned self] in
            let reset=self.clicks==2
            self.drag={ [unowned self] point in
                self.audition.phonesLevel=reset ? 0.35:Float(clamp(Double(point.x-x)/width))
                self.message="Phones  \(Int((100*self.audition.phonesLevel).rounded()))%   /   "+(self.audition.deviceName ?? "Select OUT")
            }
        }))
        let cueX=assist ? 276.0:309.0,travel=assist ? 59.0:89.0
        let value=Double(audition.phonesMix),ready=name != nil && audition.roomFeed != nil
        let tint=ready ? gold:muted
        text("CUE ↔ MAIN",cueX-6,7,10,tint,travel+12,.center)
        line(cueX,29,cueX+travel,29,bg,5)
        line(cueX,29,cueX+travel*value,29,tint,3)
        line(cueX+travel/2,24,cueX+travel/2,34,muted,1)
        disc(cueX+travel*value,29,4,ready ? white:muted)
        hits.append((R(x:cueX-7,y:6,width:travel+14,height:34),{[unowned self] in
            guard ready else {
                self.message=self.audition.roomFeed==nil ? "Main return unavailable • PFL still works":"Select a headphone output in OUT first"
                return
            }
            let reset=self.clicks==2
            self.drag={ [unowned self] point in
                guard self.audition.deviceName != nil else{return}
                self.audition.phonesMix=reset ? 0:Float(clamp((point.x-cueX)/travel))
                let percent=Int((self.audition.phonesMix*100).rounded())
                let route=percent==0 ? "Cue only":percent==100 ? "Main only":"\(percent)% Main"
                self.message="Headphones • "+route+(self.audition.monitoring==nil ? "   /   Select PFL A or B":"")
            }
        }))
        if assist {
            let r=R(x:349,y:8,width:61,height:30)
            if sampler.hasVoices {
                button("STOP FX",r,gold,true,10){[unowned self] in self.sampler.stopAll()}
            }else{
                button("R  MAIN",r,white,false,11){[unowned self] in self.listen(rehearse:true)}
            }
        }
    }

    func drawProgramLevel() {
        let overload=clock<program.warningUntil
        let pressure=audioWatch.pressure(clock)
        let title=audioWatch.suspended ? "OUT !":pressure ? "AUDIO !":overload ? "PEAK":"MASTER"
        text(title,771,17,11,audioWatch.suspended || pressure ? gold:overload ? red:muted,54)
        hits.append((R(x:765,y:5,width:63,height:35),{[unowned self] in self.showAudioCheck()}))
        let v=Double(audition.masterLevel)
        box(R(x:838,y:13,width:113,height:4),border,2)
        box(R(x:838,y:13,width:113*v,height:4),white,2)
        disc(838+113*v,15,5,white)
        hits.append((R(x:831,y:4,width:130,height:37),{[unowned self] in
            let reset=self.clicks==2
            self.drag={ [unowned self] p in self.audition.masterLevel=reset ? 0.45:Float(clamp(Double(p.x-838)/113)) }
        }))
        for lane in 0...1 {
            let y=26.0+Double(lane)*6
            let peak=program.levelDB[lane]
            // Pre-limiter, dBFS. Last steps are −6, −3 and 0.
            for j in 0..<19 {
                let tint=j==18 ? red:j>=16 ? gold:mint
                let lit=peak>=Double((j-18)*3)
                box(R(x:838+6*Double(j),y:y,width:5,height:4),lit ? tint:tint.withAlphaComponent(0.17))
            }
        }
    }
}
