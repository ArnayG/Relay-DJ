import AppKit
import AVFoundation
import CoreAudio
import Accelerate
import os

// A USB interface can reappear under the same object ID. A headphone jack
// can switch to speakers without a change of ID *or* UID.
struct CueRoute {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: UInt32
    let source: UInt32?
    let jack: UInt32?

    private var physical: Bool {
        id != kAudioObjectUnknown && !uid.isEmpty &&
        transport != kAudioDeviceTransportTypeUnknown &&
        transport != kAudioDeviceTransportTypeAggregate &&
        transport != kAudioDeviceTransportTypeVirtual
    }
    func permits(_ current:CueRoute?,system:CueRoute?,master:CueRoute?) -> Bool {
        guard let current,let system,let master,current.physical,system.physical,master.physical,jack != 0,
              current.id==id,current.uid==uid,current.transport==transport,
              current.source==source,current.jack==jack else{return false}
        return system.id != id && master.id != id && system.uid != uid && master.uid != uid
    }
}

// The hardware callback runs independently of AppKit. Once closed, only
// starting a new graph can reopen the route, even if startup was in flight.
final class CueGate: @unchecked Sendable {
    private let closed=OSAllocatedUnfairLock(initialState:false)
    private let apply:(Float)->Void
    private let didLoseRoute:@MainActor (CueGate)->Void
    init(apply:@escaping (Float)->Void,didLoseRoute:@escaping @MainActor (CueGate)->Void){
        self.apply=apply;self.didLoseRoute=didLoseRoute
        apply(0)
    }
    func close(notify:Bool=false){
        let first=closed.withLock { state in
            guard !state else{return false}
            state=true;apply(0)
            return true
        }
        if first && notify {DispatchQueue.main.async {self.didLoseRoute(self)}}
    }
    func level(_ value:Float)->Bool {
        closed.withLock { state in
            guard !state else{return false}
            apply(value.isFinite ? min(1,max(0,value)):0)
            return true
        }
    }
}

/// Preview has a separate graph and a deliberately explicit output route.
/// Call from the main thread. No cue routing is remembered across launches.
final class Audition: NSObject {
    weak var masterEngine: AVAudioEngine?
    var onRouteLoss: ((String)->Void)?
    private let muted=CommandLine.arguments.contains("--check")
    private var onMain=false
    // Public rehearsal has its own playback graph, but the booth and iPad
    // share one master. The separate headphone output stays pre-fader.
    var masterLevel:Float {
        get {masterEngine?.mainMixerNode.outputVolume ?? 0}
        set {
            masterEngine?.mainMixerNode.outputVolume=newValue.isFinite ? min(1,max(0,newValue)):0
            syncMaster()
        }
    }
    weak var roomFeed:RoomFeed?
    private var blend:HeadphoneBlend?
    var returnRecoveries:Int? {blend?.pipe.recoveries}
    private var privateMix:Float=0
    var phonesMix:Float {
        get {privateMix}
        set {
            privateMix=newValue.isFinite && roomFeed != nil ? min(1,max(0,newValue)):0
            blend?.set(privateMix)
        }
    }
    private var privateVolume:Float=0.35
    var phonesLevel:Float {
        get {privateVolume}
        set {
            privateVolume=newValue.isFinite ? min(1,max(0,newValue)):0
            if !onMain {_=gate?.level(routeLevel)}
        }
    }
    // Keep the listener's intent if a cable is lost. A second press on
    // LISTEN must not silently turn into a public speaker rehearsal.
    var privateSetPreview=false
    private var routeLevel:Float {muted ? 0:(onMain ? masterLevel:phonesLevel)}
    private func syncMaster() {
        if onMain { _=gate?.level(routeLevel) }
    }
    private var selection: CueRoute?
    private var menuRoutes: [CueRoute] = []
    private var gate:CueGate?
    private var nextCheck=0.0
    private var routedID:AudioDeviceID=kAudioObjectUnknown
    private let routeQueue=DispatchQueue(label:"Relay.CueRoute",qos:.userInitiated)
    private var output: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private(set) weak var monitoring: Deck?
    private var mirror: CueMirror?
    private var observers=[NSObjectProtocol]()
    private var watch: AudioObjectPropertyListenerBlock?
    private var watched: [(AudioObjectID, AudioObjectPropertyAddress)] = []
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    var isPlaying: Bool { player?.isPlaying == true || mirror?.active==true }
    var elapsed:Double {
        guard let player,let now=player.lastRenderTime,let t=player.playerTime(forNodeTime:now) else{return 0}
        return max(0,Double(t.sampleTime)/t.sampleRate)
    }
    var outputID:AudioDeviceID? {selection?.id}
    var deviceName: String? { selection?.name }

    private func failure(_ message: String) -> NSError {
        NSError(domain:"Audition",code:1,userInfo:[NSLocalizedDescriptionKey:message])
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector:selector,mScope:scope,mElement:kAudioObjectPropertyElementMain)
    }
    private static func value(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              _ scope:AudioObjectPropertyScope=kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var key=address(selector,scope), result:UInt32=0, size=UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(id,&key) else{return nil}
        guard AudioObjectGetPropertyData(id,&key,0,nil,&size,&result)==noErr else {return nil}
        return result
    }
    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var key=address(selector), ref:Unmanaged<CFString>?, size=UInt32(MemoryLayout<CFString>.size)
        guard AudioObjectGetPropertyData(id,&key,0,nil,&size,&ref)==noErr, let ref else {return nil}
        return ref.takeRetainedValue() as String
    }
    private static func read(_ id:AudioDeviceID)->CueRoute? {
        var stream=address(kAudioDevicePropertyStreams,kAudioDevicePropertyScopeOutput)
        var length:UInt32=0
        guard id != kAudioObjectUnknown,value(id,kAudioDevicePropertyDeviceIsAlive)==1,
              AudioObjectGetPropertyDataSize(id,&stream,0,nil,&length)==noErr,length>0,
              let uid=string(id,kAudioDevicePropertyDeviceUID),
              let name=string(id,kAudioObjectPropertyName),
              let transport=value(id,kAudioDevicePropertyTransportType) else{return nil}
        return CueRoute(id:id,uid:uid,name:name,transport:transport,
                        source:value(id,kAudioDevicePropertyDataSource,kAudioDevicePropertyScopeOutput),
                        jack:value(id,kAudioDevicePropertyJackIsConnected,kAudioDevicePropertyScopeOutput))
    }
    private static func outputs() -> [CueRoute] {
        var key=address(kAudioHardwarePropertyDevices),size:UInt32=0
        guard AudioObjectGetPropertyDataSize(system,&key,0,nil,&size)==noErr, size>0 else {return []}
        let bytes=MemoryLayout<AudioDeviceID>.stride
        var ids=[AudioDeviceID](repeating:0,count:Int(size)/bytes)
        guard AudioObjectGetPropertyData(system,&key,0,nil,&size,&ids)==noErr else {return []}
        return ids.prefix(Int(size)/bytes).compactMap(read)
    }

    // Different object IDs are insufficient when a multi-output device mirrors
    // the same speakers. Decline ambiguous aggregate or virtual routes.
    private func available(_ route:CueRoute) -> Bool {
        guard let main=Self.value(Self.system,kAudioHardwarePropertyDefaultOutputDevice),
              let master=masterEngine?.outputNode.auAudioUnit.deviceID else{return false}
        let system=Self.read(main)
        return route.permits(Self.read(route.id),system:system,master:master==main ? system:Self.read(master))
    }

    func selectOutput() {
        stop()
        let menu=NSMenu(title:"Preview output")
        menu.autoenablesItems=false
        let clear=menu.addItem(withTitle:"Preview off",action:#selector(pick(_:)),keyEquivalent:"")
        clear.target=self; clear.tag = -1
        clear.state=selection==nil ? .on:.off
        menu.addItem(.separator())
        menuRoutes=Self.outputs()
        var hasChoice=false
        for (index,route) in menuRoutes.enumerated() {
            let enabled=available(route)
            let item=menu.addItem(withTitle:route.name+(enabled ? "":"  (unavailable)"),action:#selector(pick(_:)),keyEquivalent:"")
            item.target=self;item.tag=index;item.isEnabled=enabled
            item.state=selection?.uid==route.uid ? .on:.off
            hasChoice = hasChoice || enabled
        }
        if !hasChoice {
            menu.addItem(withTitle:"Connect a separate output for cueing",action:nil,keyEquivalent:"").isEnabled=false
        }
        menu.popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil)
        menuRoutes=[]
    }
    @objc private func pick(_ item:NSMenuItem) {
        selection=nil
        if menuRoutes.indices.contains(item.tag) {
            privateSetPreview=true
            if available(menuRoutes[item.tag]) {selection=menuRoutes[item.tag]}
        }
    }

    func stop() {
        gate?.close();gate=nil
        if blend != nil {roomFeed?.listen(nil)}
        for observer in observers {NotificationCenter.default.removeObserver(observer)}
        observers=[]
        if let watch {
            for (id,var key) in watched { AudioObjectRemovePropertyListenerBlock(id,&key,routeQueue,watch) }
        }
        watch=nil;watched=[]
        player?.stop()
        output?.stop()
        player=nil; output=nil; monitoring=nil; mirror=nil; blend=nil; onMain=false
        routedID=kAudioObjectUnknown
    }
    deinit {stop()}

    private func routeLost(){
        let rehearsal=onMain
        stop()
        if !rehearsal {selection=nil}
        onRouteLoss?(rehearsal ? "Output changed. Rehearsal stopped.":"Cue stopped. Choose OUT to select headphones again.")
    }

    private func monitor(_ engine:AVAudioEngine,gate:CueGate,device:AudioDeviceID) throws {
        // Silence this graph before waiting for the main run loop.
        let invalidate: @Sendable ()->Void = { [weak gate] in gate?.close(notify:true) }
        let changed:AudioObjectPropertyListenerBlock = { _,_ in invalidate() }
        watch=changed
        var keys=[(Self.system,Self.address(kAudioHardwarePropertyDefaultOutputDevice)),
                  (device,Self.address(kAudioDevicePropertyDeviceIsAlive))]
        // Only observe the selected output, not every unrelated USB hotplug.
        for selector in [kAudioDevicePropertyDataSource,kAudioDevicePropertyJackIsConnected] {
            var key=Self.address(selector,kAudioDevicePropertyScopeOutput)
            if AudioObjectHasProperty(device,&key) {keys.append((device,key))}
        }
        for (id,var key) in keys {
            guard AudioObjectAddPropertyListenerBlock(id,&key,routeQueue,changed)==noErr else {
                throw failure("Can't monitor preview output. Preview stopped.")
            }
            watched.append((id,key))
        }
        // A master device can also be changed independently of the system
        // default. Don't wait for the next AppKit timer to notice a collision.
        var engines=[engine]
        if !onMain,let masterEngine {engines.append(masterEngine)}
        for graph in engines {
            let observer=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:graph,queue:nil) {
                [routeQueue] _ in routeQueue.async(execute:invalidate)
            }
            observers.append(observer)
        }
    }

    func play(_ b:AVAudioPCMBuffer) throws {try play(b,rehearsalOnMain:false)}

    // A rendered handoff starts and ends mid-song. Taper only the audition
    // copy, preserving the exact joins in the saved performance buffer.
    static func previewClip(_ source:AVAudioPCMBuffer)->AVAudioPCMBuffer? {
        let frames=Int(source.frameLength)
        guard frames>1,source.format==stereo,let from=source.floatChannelData,
              let copy=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:source.frameLength),
              let into=copy.floatChannelData else{return nil}
        copy.frameLength=source.frameLength
        let edge=min(192,frames/2)
        for channel in 0...1 {
            var energy:Float=0
            vDSP_svesq(from[channel],1,&energy,vDSP_Length(frames))
            guard energy.isFinite else{return nil}
            into[channel].update(from:from[channel],count:frames)
            for i in 0..<edge {
                let t=Float(i)/Float(edge),gain=t*t*(3-2*t)
                into[channel][i]*=gain
                into[channel][frames-1-i]*=gain
            }
        }
        return copy
    }

    /// Only the explicit rehearsal action may call this with true.
    func play(_ b:AVAudioPCMBuffer,rehearsalOnMain:Bool,side:SongSide?=nil) throws {
        try start(b,rehearsalOnMain:rehearsalOnMain,deck:nil,side:side)
    }

    /// Select a single pre-fader listen source. Press again to deselect.
    /// A paused deck remains armed without playing through either output.
    func monitor(_ deck:Deck) throws {
        if monitoring === deck {stop();return}
        guard deck.edit==nil else {throw failure("Finish the edit before monitoring this deck.")}
        guard let pcm=deck.buffer else {throw failure("Load a track before monitoring this deck.")}
        try start(pcm,rehearsalOnMain:false,deck:deck)
    }

    func updateMonitor() {
        // Keep the iPad's available-output state honest even while idle.
        // Expensive Core Audio property reads stay off the render thread.
        if let route=selection {
            let now=ProcessInfo.processInfo.systemUptime
            if now>=nextCheck {
                nextCheck=now+0.5
                if !available(route) {
                    if !onMain,output != nil {routeLost();return}
                    selection=nil
                }
            }
        }
        guard let engine=output else{return}
        guard engine.isRunning,engine.outputNode.auAudioUnit.deviceID==routedID else{routeLost();return}
        if onMain {syncMaster();return}
        // A rendered transition has no mirror, but is just as private as PFL.
        guard selection?.id==routedID,let masterID=masterEngine?.outputNode.auAudioUnit.deviceID,
              masterID != kAudioObjectUnknown,masterID != routedID else{routeLost();return}
        guard let mirror else{return}
        guard let deck=monitoring,deck.edit==nil else{stop();return}
        mirror.follow(deck,returnLag:blend?.pipe.delay ?? 0)
    }

    private func start(_ b:AVAudioPCMBuffer,rehearsalOnMain:Bool,deck:Deck?,side:SongSide?=nil) throws {
        stop()
        guard b.frameLength>0,b.format==stereo else {throw failure("No stereo audio to preview.")}
        let route=rehearsalOnMain ? nil:selection
        guard rehearsalOnMain || route.map(available)==true else {
            selection=nil
            throw failure("Choose a separate output for the preview.")
        }
        let clip=deck==nil ? Self.previewClip(b):nil
        guard deck != nil || clip != nil else{throw failure("Invalid audio. Preview stopped.")}
        let engine=AVAudioEngine()
        let hardware=engine.outputNode.auAudioUnit
        output=engine
        do {
            // Compare against the requested ID throughout startup. Reading
            // it back as the target would accept an intervening fallback.
            routedID=route?.id ?? hardware.deviceID
            if let route {try hardware.setDeviceID(route.id)}
            guard routedID != kAudioObjectUnknown,hardware.deviceID==routedID else {
                throw failure("Couldn't route the preview.")
            }
            guard engine.outputNode.outputFormat(forBus:0).channelCount>0 else {throw failure("Output has no audio channels.")}
            let safety=CueGate(apply:{ [mixer=engine.mainMixerNode] level in
                if mixer.outputVolume != level {mixer.outputVolume=level}
            }) { [weak self] invalidated in
                guard let self,self.gate===invalidated else{return}
                self.routeLost()
            }
            gate=safety
            let program=ProgramOutput()
            program.connect(engine)
            if deck != nil {
                if let feed=roomFeed {
                    let monitor=HeadphoneBlend(engine,program.mix,phonesMix)
                    blend=monitor
                    mirror=CueMirror(engine,monitor.cueBus)
                    feed.listen(monitor.pipe)
                }else{
                    mirror=CueMirror(engine,program.mix)
                }
            } else {
                let node=AVAudioPlayerNode()
                engine.attach(node)
                if let side {
                    let speed=DeckTempo()
                    speed.connect(engine,from:node,to:program.mix,format:b.format)
                    speed.setLock(side.locked);speed.rate=Float(side.speed);speed.shift=side.shift
                } else {engine.connect(node,to:program.mix,format:b.format)}
                player=node
            }
            onMain=rehearsalOnMain
            try monitor(engine,gate:safety,device:routedID)
            try engine.start()
            // Start the graph silently and verify its actual output before scheduling PCM.
            guard engine.isRunning,hardware.deviceID==routedID,
                  route.map(available) ?? rehearsalOnMain,safety.level(routeLevel) else {
                throw failure("Output changed. Check the route and try again.")
            }
            if let deck {
                monitoring=deck
                mirror?.follow(deck,returnLag:blend?.pipe.delay ?? 0)
                return
            }
            guard let node=player,let clip else{throw failure("Couldn't start preview.")}
            node.scheduleBuffer(clip,completionCallbackType:.dataPlayedBack){ [weak self,weak engine] _ in
                DispatchQueue.main.async {
                    guard let self,let engine,self.output===engine else{return}
                    self.stop()
                }
            }
            node.play()
        } catch {
            stop()
            if !rehearsalOnMain {selection=nil}
            throw error
        }
    }
}

// Both clocks count unwrapped source frames, including inside a loop. One
// slower device can have a stable buffer offset. Re-seeking every frame
// because of that offset turns a perfectly good cue into a stutter.
struct CueSync {
    private let anchor:Double
    private var previous:Double
    private var offset:Double?
    private var slowTicks=0
    init(_ deck:Double){anchor=deck;previous=deck}
    mutating func lost(deck:Double,cue:Double)->Bool {
        defer {previous=deck}
        if deck<previous {return true}  // retrigger at the same cue
        guard cue>0.10 else{return false}
        let delta=deck-anchor-cue
        guard let offset else{self.offset=delta;return false}
        if abs(delta-offset)>0.05 {slowTicks+=1} else {slowTicks=0}
        return slowTicks>=3
    }
}

/// A separate read head shares immutable PCM and stem buffers, never the
/// room's channel gain. StemRack smooths loop joins, hot cues and pauses.
private final class CueMirror {
    private let rack=StemRack(),speed=DeckTempo()
    private let eq=AVAudioUnitEQ(numberOfBands:4),echo=AVAudioUnitDelay()
    private weak var source:AVAudioPCMBuffer?
    private var start=0.0,loopStart:Double?,length=0.0
    private var sync=CueSync(0)
    private var knobs=[Double]()
    private(set) var active=false

    init(_ engine:AVAudioEngine,_ destination:AVAudioNode) {
        let sources=AVAudioMixerNode()
        engine.attach(sources);engine.attach(eq);engine.attach(echo)
        speed.source=rack
        rack.connect(engine,to:sources)
        speed.connect(engine,from:sources,to:eq,format:stereo)
        engine.connect(eq,to:echo,format:stereo)
        engine.connect(echo,to:destination,format:stereo)
    }

    private func controls(_ d:Deck) {
        speed.setLock(d.keyLock);speed.shift=d.speed.shift
        speed.rate=d.speed.rate;speed.phaseTrim=d.speed.phaseTrim
        if d.knobs != knobs {
            for (from,to) in zip(d.eq.bands,eq.bands) {
                to.filterType=from.filterType;to.gain=from.gain;to.frequency=from.frequency
                to.bandwidth=from.bandwidth;to.bypass=from.bypass
            }
            knobs=d.knobs
        }
        if echo.delayTime != d.echo.delayTime {echo.delayTime=d.echo.delayTime}
        if echo.feedback != d.echo.feedback {echo.feedback=d.echo.feedback}
        if echo.wetDryMix != d.echo.wetDryMix {echo.wetDryMix=d.echo.wetDryMix}
        if rack.values != d.stems.values {rack.set(d.stems.values)}
        rack.applyFX(d.fx.packet(beat:d.beat,grid:d.grid))
    }

    func follow(_ d:Deck,returnLag:Double=0) {
        guard let pcm=d.buffer,pcm.format==stereo,pcm.frameLength>0 else{
            if active {rack.stop();active=false}
            return
        }
        if source !== pcm || (rack.ready && rack.parts !== d.stems.parts) {
            rack.load(d.stems.parts)
            source=pcm;active=false
            echo.reset()
        } else if let parts=d.stems.parts,!rack.ready {
            rack.attach(parts,to:pcm)
        }
        let clock=d.stems.clock
        // A quantized start may be armed well ahead of its first sample.
        guard d.running,clock.host != 0,!d.stems.ended else{
            if active {rack.stop();active=false}
            return
        }
        controls(d)
        let repeatBank=d.loopLit ? d.mixLoop:nil
        let point=repeatBank?.point ?? d.loopStart
        let period=repeatBank?.period ?? d.loopLength
        if active,start==d.start,point==loopStart,point==nil || length==period,
           !sync.lost(deck:clock.elapsed,cue:rack.clock.elapsed) {return}

        let frames=Int(pcm.frameLength)
        // Compensate the short FIFO in the private path only. Keep
        // monitoring inside the armed loop when compensation crosses IN.
        let delay=clamp(returnLag,0,0.10)*Double(d.speed.effectiveRate)
        var at=d.position-delay
        if let point,period>0,at<point,d.position>=point {
            at=point+((at-point).truncatingRemainder(dividingBy:period)+period).truncatingRemainder(dividingBy:period)
        }
        let first=max(0,Int((at*rate).rounded()))
        start=d.start;loopStart=point;length=period;sync=CueSync(clock.elapsed)
        if let point {
            let left=max(0,Int((point*rate).rounded()))
            let right=min(frames,left+Int((period*rate).rounded()))
            guard left<right else{rack.stop();active=false;return}
            rack.play(pcm,first:(left..<right).contains(first) ? first:left,end:right,repeatFrom:left)
        } else {
            guard first<frames else{rack.stop();active=false;return}
            rack.play(pcm,first:first,end:frames)
        }
        active=true
    }
}
