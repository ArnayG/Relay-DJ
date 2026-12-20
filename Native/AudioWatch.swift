import AppKit
import AVFoundation
import CoreAudio
import Synchronization

/// Separate evidence for hardware overloads, missed source renders and peaks.
/// A hot input to the limiter is not in itself evidence of a dropped sample.
/// The hardware listener can run at audio priority. Count only, report later.
final class AudioWatch {
    private final class Events:Sendable {
        let overloads=Atomic<Int>(0)
        let changed=Atomic<Bool>(false)
    }
    private let events=Events()
    private let queue=DispatchQueue(label:"Relay.DeviceEvents")
    private var overloaded:AudioObjectPropertyListenerBlock?
    private var device:AudioDeviceID=kAudioObjectUnknown
    private var config:NSObjectProtocol?
    private static let overloadKey=AudioObjectPropertyAddress(mSelector:kAudioDeviceProcessorOverload,
        mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
    private var observed=0,lastMisses=SIMD2<Int>.zero
    private(set) var sessionOverloads=0,sourceMisses=SIMD2<Int>.zero
    private(set) var interrupted=0,pressureUntil=0.0
    private(set) var log=[String]()
    private var playing=false
    private(set) var room="No main output selected"
    private(set) var format="Start playback to check the audio device"
    private(set) var suspended=false
    private var peakStart=0.0,peaks=0
    private let timestamp:DateFormatter={
        let f=DateFormatter()
        f.dateFormat="HH:mm:ss"
        return f
    }()

    func observe(_ engine:AVAudioEngine) {
        guard config==nil else{return}
        config=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,
            object:engine,queue:nil) { [events] _ in events.changed.store(true,ordering:.releasing) }
    }
    deinit {
        unwatch()
        if let config {NotificationCenter.default.removeObserver(config)}
    }
    private func unwatch(){
        if let overloaded {
            var key=Self.overloadKey
            AudioObjectRemovePropertyListenerBlock(device,&key,queue,overloaded)
        }
        overloaded=nil;device=kAudioObjectUnknown
    }
    func connected(_ engine:AVAudioEngine){
        let output=engine.outputNode
        let next=output.auAudioUnit.deviceID
        if playing && device==next {return}
        unwatch()
        device=next
        playing=true;suspended=false
        let hz=output.outputFormat(forBus:0).sampleRate
        format=String(format:"%.1f kHz",hz/1000)
        room="Main output"
        guard next != kAudioObjectUnknown else{return}
        var name:Unmanaged<CFString>?,size=UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var key=AudioObjectPropertyAddress(mSelector:kAudioObjectPropertyName,
            mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(device,&key,0,nil,&size,&name)==noErr,let name {
            room=name.takeRetainedValue() as String
        }
        key.mSelector=kAudioDevicePropertyBufferFrameSize
        size=4
        var frames:UInt32=0
        if AudioObjectGetPropertyData(device,&key,0,nil,&size,&frames)==noErr,frames>0,hz>0 {
            format+=String(format:"   •   %d frames   •   %.1f ms per buffer",frames,1000*Double(frames)/hz)
        }
        key=Self.overloadKey
        let notify:AudioObjectPropertyListenerBlock={ [events] _,_ in
            _=events.overloads.wrappingAdd(1,ordering:.relaxed)
        }
        if AudioObjectHasProperty(device,&key) &&
           AudioObjectAddPropertyListenerBlock(device,&key,queue,notify)==noErr {overloaded=notify}
    }

    /// An output change that stopped the engine invalidates scheduled host
    /// times. Never let an old automation continue against a stopped clock.
    func changed(_ engine:AVAudioEngine)->Bool {
        guard events.changed.exchange(false,ordering:.acquiring) else{return false}
        playing=false
        if engine.isRunning {connected(engine);return false}
        unwatch()
        return true
    }

    private func note(_ what:String,_ booth:Booth) {
        let d=booth.decks[booth.programSide],t=Int(max(0,d.position))
        let mark=String(format:"%02d:%02d",t/60,t%60)
        log.insert(timestamp.string(from:Date())+"   "+what+"   •   "+String(d.track.title.prefix(32))+"  "+mark,at:0)
        if log.count>12 {log.removeLast()}
    }
    func stopped(_ booth:Booth){
        interrupted+=1;suspended=true
        room="Output changed"
        format="Check the device and press PLAY to restart"
        note("Device stopped",booth)
    }
    func pressure(_ now:Double)->Bool {now<pressureUntil}
    func update(_ booth:Booth) {
        let count=events.overloads.load(ordering:.relaxed)
        let misses=SIMD2(booth.decks[0].stems.missed,booth.decks[1].stems.missed)
        let hot=booth.program.warningUntil
        if hot>peakStart+1.25 && hot>booth.clock {
            peakStart=hot;peaks+=1
        }
        if count==observed,misses==lastMisses {return}
        let diff=count-observed
        observed=count
        let previous=lastMisses
        lastMisses=misses
        var any=false
        if diff>0 {
            sessionOverloads+=diff
            note("Output overload ×\(diff)",booth)
            any=true
        }
        for i in 0...1 where misses[i]>previous[i] && booth.decks[i].running {
            let missed=misses[i]-previous[i]
            sourceMisses[i]+=missed
            note("Deck \(i==0 ? "A":"B") missed \(missed) block"+(missed==1 ? "":"s"),booth)
            any=true
        }
        if any {pressureUntil=booth.clock+12}
    }
    func clear(_ booth:Booth){
        observed=events.overloads.load(ordering:.relaxed)
        lastMisses=SIMD2(booth.decks[0].stems.missed,booth.decks[1].stems.missed)
        sessionOverloads=0;sourceMisses = .zero;interrupted=0;peaks=0;log=[]
    }
    var summary:[String] {
        let count=overloaded==nil ? "\(sessionOverloads)  •  device reporting unavailable":"\(sessionOverloads)"
        return ["Hardware overloads   \(count)",
                "Source blocks missed   A \(sourceMisses.x)     B \(sourceMisses.y)",
                "Output interruptions   \(interrupted)     Peak warnings   \(peaks)"]
    }
    func simulateEvent(_ change:Bool) {
        precondition(CommandLine.arguments.contains("--check"))
        if change {events.changed.store(true,ordering:.releasing)}
        else {_=events.overloads.wrappingAdd(1,ordering:.relaxed)}
    }
}

extension Booth {
    /// Run from the main loop only. Keep current song positions, masks and
    /// the saved program. A fresh Play gesture starts the newly chosen device.
    @discardableResult func handleOutputChange()->Bool {
        guard audioWatch.changed(engine) else{return false}
        let live=decks.contains(where:{$0.running}) || isBusy || hasLater || performingSet ||
              sampler.hasVoices || recorder.recording || preview != nil || jog != nil
        stopListen()
        guard live else{return false}
        audioWatch.stopped(self)
        let wasSet=performingSet
        if recorder.recording {recorder.stop()}
        wasRecording=false
        pad.release();manualRelease();cueUp()
        sampler.stopAll();stopPitch(0);stopPitch(1)
        cancel()
        for d in decks {
            let pos=d.position
            d.seek(pos,play:false)
            d.echo.reset()
        }
        levels()
        if wasSet {setStatus="Output changed • paused on decks • Play Set restarts the show"}
        message="Output changed • check speakers, then press PLAY"
        needsDisplay=true
        return true
    }

    @objc func showAudioCheck(){
        let menu=NSMenu(title:"Audio check")
        func row(_ line:String) {menu.addItem(withTitle:line,action:nil,keyEquivalent:"")}
        row(audioWatch.room)
        row(audioWatch.format)
        row("Headphones   "+(audition.deviceName ?? "Choose OUT"))
        if let count=audition.returnRecoveries {row("Private return recoveries   \(count)")}
        menu.addItem(.separator())
        for stat in audioWatch.summary {row(stat)}
        if audioWatch.pressure(clock) {row("Reducing projector work for audio recovery")}
        if !audioWatch.log.isEmpty {
            menu.addItem(.separator())
            for event in audioWatch.log {row(event)}
        }
        menu.addItem(.separator())
        menu.addItem(withTitle:"Clear counters",action:#selector(resetAudioCheck),keyEquivalent:"").target=self
        menu.popUp(positioning:nil,at:NSPoint(x:745,y:43),in:self)
    }
    @objc private func resetAudioCheck(){audioWatch.clear(self)}

    func checkAudioWatch() {
        precondition(CommandLine.arguments.contains("--check") && !engine.isRunning)
        audioWatch.clear(self)
        audioWatch.simulateEvent(true)
        precondition(!handleOutputChange() && audioWatch.interrupted==0)
        let first=decks[0].cue+4*decks[0].beat
        decks[0].seek(first,play:true)
        decks[1].seek(decks[1].cue,play:false)
        let level=audition.masterLevel
        for _ in 0..<3 {audioWatch.simulateEvent(false)}
        audioWatch.update(self)
        precondition(audioWatch.sessionOverloads==3 && audioWatch.pressure(clock))
        precondition(decks[0].running && !audioWatch.pressure(clock+13))
        audioWatch.simulateEvent(true)
        precondition(handleOutputChange() && audioWatch.interrupted==1 && audioWatch.suspended)
        precondition(!decks[0].running && !decks[1].running && !isBusy)
        precondition(abs(first-decks[0].position)<0.0001 && level==audition.masterLevel)
        precondition(!handleOutputChange() && audioWatch.log.count==2)
        audioWatch.clear(self)
        precondition(audioWatch.log.isEmpty && audioWatch.sessionOverloads==0)
        print("Audio watch • idle change, grouped overloads, pressure timeout, interruption, position and clear passed")
    }
}
