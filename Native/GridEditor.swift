import AppKit
import AVFoundation

/// Anchor tempo changes at the DJ's chosen downbeat, even when it occurs
/// several minutes into a recording. The engine expects an origin within bar 1.
private struct GridDraft {
    var bpm:Double,anchor:Double
    private var taps=[Double]()
    var beat:Double {60/bpm}
    var origin:Double {
        let bar=4*beat
        let r=anchor.truncatingRemainder(dividingBy:bar)
        let phase=r<0 ? bar+r:r
        return min(phase,bar-phase)<1e-9 ? 0:phase
    }
    init(bpm:Double,grid:Double,cursor:Double) {
        self.bpm=(40...240).contains(bpm) ? bpm:120
        let span=240/self.bpm
        anchor=bpm>0 ? grid+((cursor-grid)/span).rounded()*span:cursor
    }
    @discardableResult mutating func tempo(_ value:Double)->Bool {
        guard (40...240).contains(value) else{return false}
        bpm=value;return true
    }
    mutating func tap(_ time:Double)->Int {
        if let last=taps.last {
            if time-last<0.20 {return taps.count}
            if time-last>1.55 {taps=[]}
        }
        taps.append(time)
        if taps.count>9 {taps.removeFirst()}
        if taps.count>=3 {
            let gaps=zip(taps.dropFirst(),taps).map{$0-$1}.sorted()
            let median=gaps[gaps.count/2]
            let usable=gaps.filter{abs($0-median)<=0.20*median}
            if usable.count>=2 {
                tempo((6000*Double(usable.count)/usable.reduce(0,+)).rounded()/100)
            }
        }
        return taps.count
    }
    // Render the metronome into a short copy. Never write clicks into the
    // source PCM or schedule them on either performance deck.
    func preview(_ pcm:AVAudioPCMBuffer,at cursor:Double)->AVAudioPCMBuffer? {
        let sr=pcm.format.sampleRate
        let start=max(0,Int((cursor-0.15)*sr))
        let n=min(Int(pcm.frameLength)-start,Int((8*beat+0.15)*sr))
        guard n>0,pcm.format.channelCount==2,!pcm.format.isInterleaved,
              let input=pcm.floatChannelData,
              let result=AVAudioPCMBuffer(pcmFormat:pcm.format,frameCapacity:AVAudioFrameCount(n)),
              let out=result.floatChannelData else{return nil}
        result.frameLength=AVAudioFrameCount(n)
        for ch in 0...1 {for j in 0..<n {out[ch][j]=input[ch][start+j]*0.65}}
        let first=Int(ceil((Double(start)/sr-origin)/beat))
        for i in first..<(first+10) {
            let frame=Int(((origin+Double(i)*beat)*sr).rounded())-start
            if frame>=n {break}
            let down=i.isMultiple(of:4)
            for j in 0..<min(n-frame,Int(sr*0.035)) {
                let t=Double(j)/sr
                let click=Float((down ? 0.32:0.20)*sin(2*Double.pi*(down ? 1650:980)*t)*exp(-145*t))
                out[0][frame+j]+=click;out[1][frame+j]+=click
            }
        }
        return result
    }
}

extension TrackAnalysis {
    var manualGrid:Bool {neuralStamp?.hasPrefix("dj-grid.1.")==true}

    fileprivate init(_ base:TrackAnalysis,correction:GridDraft,pcm:AVAudioPCMBuffer) {
        stamp=base.stamp;frames=base.frames;gain=base.gain;loudness=base.loudness
        key=base.key;energy=base.energy;bpm=correction.bpm;grid=correction.origin
        opening=entrance(pcm,bpm,grid)
        // Recompute landmarks on the new clock. Retaining the old pulse array
        // would magnetize the ruler and pads back to the discarded detections.
        phrases=PhraseMap(pcm,bpm:bpm,grid:grid)
        neuralStamp="dj-grid.1.\(bpm.bitPattern).\(grid.bitPattern)"
    }
}

/// The correction is an independent overlay. Both native and model analysis
/// remain available to the offline scanner and to the Reset action.
enum GridOverride {
    private static func location(_ url:URL,_ root:URL)->URL {
        root.appendingPathComponent("grid-overrides").appendingPathComponent(TrackAnalysis.hash(url.path)+".plist")
    }
    static func read(_ url:URL,under root:URL)->TrackAnalysis? {
        guard let data=try? Data(contentsOf:location(url,root)),
              let a=try? PropertyListDecoder().decode(TrackAnalysis.self,from:data),
              a.manualGrid,!a.stamp.isEmpty,a.stamp==TrackAnalysis.stamp(url),
              a.frames>0,(40...240).contains(a.bpm),a.grid>=0,a.grid<min(240/a.bpm,a.seconds),
              a.gain.isFinite,a.gain<=10 else{return nil}
        return a
    }
    fileprivate static func commit(_ draft:GridDraft?,to url:URL,under root:URL,
                                   base:TrackAnalysis,pcm:AVAudioPCMBuffer)throws->TrackAnalysis {
        let at=location(url,root)
        guard !base.stamp.isEmpty,base.stamp==TrackAnalysis.stamp(url),
              base.frames==Int(pcm.frameLength) else{throw BuildFailure("Track changed • reload before editing")}
        guard let draft else{
            guard let original=TrackAnalysis.read(url,under:root),original.stamp==base.stamp,
                  original.frames==base.frames else{throw BuildFailure("Analyze the track before resetting")}
            if FileManager.default.fileExists(atPath:at.path) {try FileManager.default.removeItem(at:at)}
            return original
        }
        guard (40...240).contains(draft.bpm),draft.origin.isFinite,draft.origin<base.seconds else{
            throw BuildFailure("Check BPM and first downbeat")
        }
        let result=TrackAnalysis(base,correction:draft,pcm:pcm)
        let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        let data=try encoder.encode(result)
        guard TrackAnalysis.stamp(url)==base.stamp else{throw BuildFailure("Track changed • reload before editing")}
        try FileManager.default.createDirectory(at:at.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:at,options:.atomic)
        return result
    }
}

extension Booth {
    fileprivate func gridReady(_ i:Int,_ key:String)->Bool {
        guard !deferDiscovery,exchange==nil,alignment==nil,phaseLock==nil,
              audition.monitoring==nil,previewSetIndex==nil,!CueLibrary.shared.isUpdating(key),
              decks.indices.contains(i),let t=decks[i].track,t.key==key,t.file != nil,
              library.indices.contains(t.index),library[t.index].key==key,
              !hiddenTracks.contains(key),let base=library[t.index].analysis else{return false}
        return decks.allSatisfy{$0.track.key != key || ($0.track.analysis?.stamp==base.stamp &&
            $0.buffer.frameLength==base.frames && $0.edit==nil && $0.loopStart==nil && $0.mixLoop==nil)}
    }
    func editGrid(_ i:Int){
        guard let host=window,host.attachedSheet==nil,let t=decks[i].track else{return}
        guard gridReady(i,t.key),let a=library[t.index].analysis else{
            message="Grid • pause both decks, finish mixes and wait for analysis";return
        }
        let editor=GridEditorPane(self,i,a)
        let sheet=NSPanel(contentRect:editor.bounds,styleMask:[.titled],backing:.buffered,defer:false)
        sheet.title="Beat grid   /   "+(i==0 ? "A":"B")+"   /   "+t.title
        sheet.appearance=NSAppearance(named:.darkAqua)
        sheet.contentView=editor
        host.beginSheet(sheet){_ in editor.stopTest()}
    }
    fileprivate func applyGrid(_ draft:GridDraft?,deck i:Int,key:String,pcm:AVAudioPCMBuffer)throws {
        guard gridReady(i,key),decks[i].buffer===pcm,let file=decks[i].track.file,
              let base=library[decks[i].track.index].analysis else{
            throw BuildFailure("Deck changed or in use • close and reopen the editor")
        }
        let a=try GridOverride.commit(draft,to:file,under:dataRoot,base:base,pcm:pcm)
        var t=library[decks[i].track.index]
        t.analysis=a;t.bpm=a.bpm;library[t.index]=t
        for side in decks.indices where decks[side].track.key==key {
            let d=decks[side]
            d.track=t;d.grid=a.grid;d.phrases=a.phrases;d.publishFX()
            installCues(side)
        }
        // Preserve the position, cue and independent saved show snapshots.
        lastHeard=nil;generated=nil;pairRoutine=nil;chosenPair=nil;chosen=false
        pickWorker.invalidate();recommend();rank()
        message=draft==nil ? "Detected beat grid restored":"Beat grid saved • manual cues preserved"
        needsDisplay=true
    }
}

@MainActor private final class GridEditorPane:NSView,NSTextFieldDelegate {
    private weak var booth:Booth?
    private let side:Int,key:String,pcm:AVAudioPCMBuffer,peaks:[Double],initial:Double,main:Bool
    private var draft:GridDraft
    private var cursor:Double,zoom=1.0,dragFrom:NSPoint?,dragTime=0.0
    private var ticket:Int?,timer:Timer?
    private var note="Drag the waveform to line up the downbeat, then press SET 1."
    private let bpm=NSTextField(),test=NSButton(),save=NSButton()
    private let overview=R(x:18,y:14,width:684,height:24),focus=R(x:18,y:43,width:684,height:115)
    private var duration:Double {Double(pcm.frameLength)/pcm.format.sampleRate}
    private var scale:Double {160*zoom}
    private var playTitle:String {main ? "Test on master":"Test in cue"}
    override var isFlipped:Bool {true}
    init(_ booth:Booth,_ i:Int,_ a:TrackAnalysis){
        self.booth=booth;side=i
        let deck=booth.decks[i]
        key=deck.track.key;pcm=deck.buffer;peaks=deck.peaks
        initial=deck.heardPosition;cursor=initial
        main=booth.audition.deviceName==nil
        draft=GridDraft(bpm:a.bpm,grid:a.grid,cursor:initial)
        super.init(frame:R(x:0,y:0,width:720,height:336))
        if a.bpm==0 {note="No tempo detected. Tap or type the BPM, then set the downbeat."}
        func keycap(_ title:String,_ x:Double,_ y:Double,_ width:Double,_ tag:Int,_ provided:NSButton?=nil){
            let button=provided ?? NSButton()
            button.frame=R(x:x,y:y,width:width,height:29)
            button.title=title;button.bezelStyle = .regularSquare
            button.font=NSFont.systemFont(ofSize:12,weight:.semibold)
            button.tag=tag;button.target=self;button.action=#selector(press(_:))
            addSubview(button)
        }
        keycap("Playhead",488,165,86,0)
        keycap("−",593,165,46,1);keycap("+",642,165,60,2)
        keycap("SET 1",18,203,94,3)
        keycap("−10 ms",122,203,76,4);keycap("−1 ms",201,203,71,5)
        keycap("+1 ms",275,203,71,6);keycap("+10 ms",349,203,76,7)
        keycap("−1 beat",449,203,84,8);keycap("+1 beat",536,203,84,9)
        keycap("TAP",630,203,72,10)
        bpm.frame=R(x:64,y:244,width:106,height:27)
        bpm.font=NSFont.monospacedDigitSystemFont(ofSize:16,weight:.semibold)
        bpm.alignment = .center;bpm.delegate=self;bpm.stringValue=formatted
        bpm.setAccessibilityLabel("Source BPM")
        addSubview(bpm)
        keycap("−0.01",178,243,66,11);keycap("+0.01",247,243,66,12)
        keycap("÷ 2",321,243,58,13);keycap("× 2",382,243,58,14)
        keycap(playTitle,545,243,157,15,test)
        keycap("Reset to analysis",18,292,145,16)
        keycap("Cancel",487,292,97,17)
        keycap("Save grid",590,292,112,18,save)
        save.keyEquivalent="\r"
    }
    required init?(coder:NSCoder){fatalError()}
    private var formatted:String {String(format:"%.4f",draft.bpm)}
    private func showTempo(){
        window?.makeFirstResponder(nil)
        bpm.stringValue=formatted;save.isEnabled=true;test.isEnabled=true
    }
    func controlTextDidChange(_ notification:Notification){
        stopTest()
        let value=Double(bpm.stringValue.replacingOccurrences(of:",",with:"."))
        let valid=value.map{draft.tempo($0)} ?? false
        save.isEnabled=valid;test.isEnabled=valid
        note=valid ? "Tempo adjusted around the selected downbeat.":"Enter a tempo from 40 to 240 BPM."
        needsDisplay=true
    }
    private func choose(_ value:Double) {
        guard draft.tempo(value) else{note="Tempo must stay between 40 and 240 BPM.";return}
        showTempo();note="Tempo adjusted around the selected downbeat."
    }
    @objc private func press(_ sender:NSButton) {
        guard let booth else{return}
        let playing=ticket != nil
        stopTest();needsDisplay=true
        switch sender.tag {
        case 0:cursor=initial
        case 1:zoom=max(0.5,zoom/2)
        case 2:zoom=min(8,zoom*2)
        case 3:
            draft.anchor=cursor
            note=String(format:"Beat 1 set at %.4f s. Tempo changes stay pinned here.",cursor)
        case 4...9:
            let adjustment=[-0.010,-0.001,0.001,0.010,-draft.beat,draft.beat][sender.tag-4]
            draft.anchor+=adjustment
            note=String(format:"Grid shifted %+.1f ms. The cursor stays fixed.",1000*adjustment)
        case 10:
            let taps=draft.tap(booth.clock)
            if taps>=3 {showTempo()}
            note="Tap on the beat   /   \(taps) taps"
        case 11:choose(draft.bpm-0.01)
        case 12:choose(draft.bpm+0.01)
        case 13:choose(draft.bpm/2)
        case 14:choose(draft.bpm*2)
        case 15:
            if playing {return}
            guard booth.gridReady(side,key),booth.decks[side].buffer===pcm,
                  let clip=draft.preview(pcm,at:cursor) else{note="Deck unavailable. Pause both decks.";return}
            do {
                booth.stopListen()
                try booth.audition.play(clip,rehearsalOnMain:main)
                ticket=booth.previewJob;test.title="Stop test"
                note="Eight beats at source tempo with the downbeat accented."
                timer=Timer.scheduledTimer(timeInterval:0.05,target:self,selector:#selector(checkTest),userInfo:nil,repeats:true)
            }catch{note=error.localizedDescription}
        case 16,18:
            do {try booth.applyGrid(sender.tag==16 ? nil:draft,deck:side,key:key,pcm:pcm)}
            catch {note=error.localizedDescription;return}
            dismiss()
        case 17:dismiss()
        default:break
        }
    }
    @objc private func checkTest(){
        guard let booth,ticket==booth.previewJob,booth.audition.isPlaying,
              !booth.decks.contains(where:{$0.running}),!booth.isBusy,!booth.performingSet else{
            stopTest();return
        }
        needsDisplay=true
    }
    func stopTest(){
        timer?.invalidate();timer=nil
        if let ticket,let booth,ticket==booth.previewJob {booth.stopListen()}
        ticket=nil;test.title=playTitle
    }
    override func cancelOperation(_ sender:Any?) {dismiss()}
    private func dismiss(){
        stopTest()
        if let panel=window {panel.sheetParent?.endSheet(panel)}
    }
    override func mouseDown(with event:NSEvent) {
        let p=convert(event.locationInWindow,from:nil)
        guard focus.contains(p) || overview.contains(p) else{return}
        stopTest();dragFrom=p;dragTime=cursor
        if overview.contains(p) {mouseDragged(with:event)}
    }
    override func mouseDragged(with event:NSEvent) {
        guard let start=dragFrom else{return}
        let x=convert(event.locationInWindow,from:nil).x
        let at=focus.contains(start) ? dragTime+(start.x-x)/scale:(x-overview.minX)*duration/overview.width
        cursor=clamp(at,0,duration-1/pcm.format.sampleRate)
        needsDisplay=true
    }
    override func mouseUp(with event:NSEvent){dragFrom=nil}
    override func draw(_ dirtyRect:R) {
        let tint=colors[side]
        box(bounds,consoleColor);box(overview,bg);box(focus,bg)
        if let g=NSGraphicsContext.current?.cgContext,let data=pcm.floatChannelData {
            let sr=pcm.format.sampleRate
            g.setFillColor(tint.cgColor)
            for i in 0..<Int(overview.width) {
                let x=Double(i),q=x/overview.width
                if !peaks.isEmpty {
                    let h=min(11,peaks[Int(q*Double(peaks.count))]*13)
                    g.fill(R(x:overview.minX+x,y:overview.midY-h,width:1,height:h*2))
                }
                let t=cursor+(x-focus.width/2)/scale
                let start=max(0,Int(t*sr)),end=min(Int(pcm.frameLength),Int((t+1/scale)*sr))
                guard start<end else{continue}
                var top:Float=0,base:Float=0
                for j in start..<end {
                    top=max(top,data[0][j],data[1][j]);base=min(base,data[0][j],data[1][j])
                }
                let upper=min(44,Double(top)*64),lower=min(44,-Double(base)*64)
                g.fill(R(x:focus.minX+x,y:focus.midY-upper,width:1,height:max(1,upper+lower)))
            }
        }
        let marker=overview.minX+cursor/duration*overview.width
        line(marker,overview.minY,marker,overview.maxY,gold,2)
        let first=Int(floor((cursor-focus.width/2/scale-draft.origin)/draft.beat))
        for n in first...first+Int(ceil(focus.width/scale/draft.beat))+1 {
            let t=draft.origin+Double(n)*draft.beat,x=focus.midX+(t-cursor)*scale
            guard t>=0,t<duration,x>=focus.minX,x<=focus.maxX else{continue}
            let down=n.isMultiple(of:4)
            line(x,focus.minY,x,focus.maxY,down ? gold:white.withAlphaComponent(0.53),down ? 2:1)
            text(String((n%4+4)%4+1),x+3,focus.minY+1,12,down ? gold:white,16,.left,true)
        }
        line(focus.midX,focus.minY,focus.midX,focus.maxY,white)
        if ticket != nil,let booth {
            let at=max(cursor-0.15,0)+booth.audition.elapsed
            let x=focus.midX+(at-cursor)*scale
            if focus.minX...focus.maxX ~= x {line(x,focus.minY,x,focus.maxY,mint,2)}
        }
        text(String(format:"CURSOR   %.4f s    /    FIRST DOWNBEAT   %.4f s    /    %g×",cursor,draft.origin,zoom),
             18,172,13,white,464,.left,true)
        text("BPM",18,250,13,white,42)
        text("8 beats + click",446,250,12,muted,95,.center)
        line(18,282,702,282,border)
        text(note,174,300,11,save.isEnabled ? muted:gold,309,.center)
    }
}

enum GridEditorCheck {
    static func run() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("DJGrid-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:root)}
        let file=root.appendingPathComponent("test.wav")
        try Data("fixture".utf8).write(to:file)
        let fmt=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
        let pcm=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:44100*16)!
        pcm.frameLength=pcm.frameCapacity
        for channel in 0...1 {
            let lane=pcm.floatChannelData![channel]
            lane.update(repeating:0,count:Int(pcm.frameLength))
            for i in stride(from:0,to:Int(pcm.frameLength),by:22050){(lane+i).update(repeating:0.25,count:64)}
        }
        let stamp=TrackAnalysis.stamp(file)
        let base=TrackAnalysis(pcm:pcm,stamp:stamp,tempoHint:0,keyHint:"Am")
        try base.save(file,under:root)
        let baseline=try Data(contentsOf:TrackAnalysis.location(file,under:root))
        var draft=GridDraft(bpm:120,grid:0.125,cursor:10.14)
        precondition(abs(draft.anchor-10.125)<0.00001)
        draft.anchor=10.375
        precondition(draft.tempo(60) && draft.tempo(120) && draft.tempo(123.45))
        precondition(!draft.tempo(241) && !draft.tempo(.nan) && !draft.tempo(0))
        let index=(draft.anchor-draft.origin)/(4*draft.beat)
        precondition(abs(index.rounded()-index)<1e-6)
        draft.anchor = -0.001
        precondition(abs(4*draft.beat-draft.origin-0.001)<1e-7)
        for i in 0...6 {_=draft.tap(20+Double(i)*0.5)}
        precondition(draft.bpm==120 && draft.tap(30)==1)
        draft.anchor=10.375
        let preview=draft.preview(pcm,at:10.375)!
        precondition(abs(preview.floatChannelData![0][6615+6])>0.2)
        precondition(pcm.floatChannelData![0][Int(10.375*44100)+6]==0)
        let applied=try GridOverride.commit(draft,to:file,under:root,base:base,pcm:pcm)
        let reloaded=GridOverride.read(file,under:root)!
        precondition(reloaded.manualGrid && reloaded.bpm==120 && reloaded.grid==0.375)
        precondition(reloaded.stamp==base.stamp && reloaded.gain==base.gain && reloaded.key==base.key)
        precondition(reloaded.phrases.pulses==nil && reloaded.phrases.density(at:1)>0)
        let restored=try GridOverride.commit(nil,to:file,under:root,base:applied,pcm:pcm)
        precondition(!restored.manualGrid && restored.bpm==base.bpm && restored.grid==base.grid)
        precondition(GridOverride.read(file,under:root)==nil)
        _=try GridOverride.commit(draft,to:file,under:root,base:base,pcm:pcm)
        let unchanged=try Data(contentsOf:TrackAnalysis.location(file,under:root))
        precondition(unchanged==baseline)
        try Data("replacement track".utf8).write(to:file)
        precondition(GridOverride.read(file,under:root)==nil)
        do {
            _=try GridOverride.commit(draft,to:file,under:root,base:base,pcm:pcm)
            throw BuildFailure("Unexpected stale grid acceptance")
        }catch let error as BuildFailure where error.localizedDescription.contains("Track changed") {}
        print("Grid editor • anchor, tempo, tap, click, save, reset and stale file checks passed")
    }
}
