import SwiftUI
import MultipeerConnectivity

final class PadLink: NSObject, ObservableObject, MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    @Published private(set) var state: PadState?
    @Published private(set) var hosts = [MCPeerID]()
    @Published private(set) var status = "Searching for a Mac…"
    @Published private(set) var selected: MCPeerID?
    let local = MCPeerID(displayName:"Relay iPad " + String(Int.random(in:1000...9999)))
    private var browser: MCNearbyServiceBrowser?
    private var session: MCSession?
    private var timer: Timer?
    private var listener: PadWireListener?
    private var wire: PadWire?
    private var outbox = PadOutbox()
    private var nextOffer = 0.0
    private var lastUpdate = 0.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func search(_ message: String = "Searching for a Mac…") {
        stop()
        status = message
        let b = MCNearbyServiceBrowser(peer:local,serviceType:"relay-dj")
        browser = b
        b.delegate = self
        b.startBrowsingForPeers()
    }
    func stop() {
        UIApplication.shared.isIdleTimerDisabled = false
        listener = nil; wire?.stop(); wire = nil; nextOffer = 0
        outbox = PadOutbox()
        timer?.invalidate()
        timer = nil
        browser?.stopBrowsingForPeers()
        browser = nil
        session?.delegate = nil
        session?.disconnect()
        session = nil
        selected = nil
        state = nil
        hosts = []
    }
    func connect(_ host: MCPeerID) {
        guard selected == nil, let browser else { return }
        let s = MCSession(peer:local,securityIdentity:nil,encryptionPreference:.required)
        s.delegate = self
        session = s
        selected = host
        status = "Approve \(local.displayName) on \(host.displayName)"
        browser.invitePeer(host,to:s,withContext:nil,timeout:30)
        lastUpdate = now
        let pulse = Timer(timeInterval:1,repeats:true) { [weak self] _ in self?.pulse() }
        timer = pulse
        RunLoop.main.add(pulse,forMode:.common)
    }
    private func pulse() {
        if let wire, now - wire.lastRead > 1.2 { dropCable() }
        if now - lastUpdate > (state == nil ? 33 : 3) {
            search("The Mac stopped responding. Select it to reconnect.")
        } else if state != nil {
            send(PadCommand(action:"heartbeat",deck:0,value:0))
        }
    }
    func send(_ command: PadCommand) {
        guard let s=session, let host=selected, let state else { return }
        let packet = state.supportsWire == true ? outbox.packet(command) : try? JSONEncoder().encode(command)
        guard let packet else { return }
        if let wire, wire.ready { wire.send(packet); return }
        do { try s.send(packet,toPeers:[host],with:.reliable) }
        catch { search("The link closed. Select a Mac to reconnect.") }
    }

    private func offerCable() {
        guard wire == nil, now >= nextOffer, let s=session, let host=selected,
              state?.supportsWire == true, s.connectedPeers.contains(host) else { return }
        nextOffer = now + 2.5
        if listener == nil {
            listener = PadWireListener { [weak self] port, fd in
                guard let self, self.listener === port, self.selected != nil else { Darwin.close(fd); return }
                self.listener = nil
                self.wire = PadWire(fd:fd,offer:port.offer,isPad:true,state:{ [weak self] stream,frame in
                    guard let self, self.wire===stream else { return }
                    self.accept(frame)
                },receive:{ [weak self] stream,data in
                    guard let self, self.wire===stream else { return }
                    if data.isEmpty {
                        for packet in self.outbox.replay { stream.send(packet) }
                        self.send(PadCommand(action:"heartbeat",deck:0,value:0))
                    }
                },close:{ [weak self] stream in
                    guard let self, self.wire===stream else { return }
                    self.dropCable()
                })
            }
        }
        guard let listener, let packet=try? JSONEncoder().encode(listener.offer) else { return }
        try? s.send(packet,toPeers:[host],with:.reliable)
    }

    private func dropCable() {
        let wasActive = wire?.ready == true
        wire?.stop(); wire = nil
        nextOffer = now + 1
        guard wasActive, let s=session, let host=selected else { return }
        guard s.connectedPeers.contains(host) else { search("USB disconnected. Reconnect your Mac."); return }
        state?.wired = false
        do {
            for packet in outbox.replay { try s.send(packet,toPeers:[host],with:.reliable) }
            send(PadCommand(action:"heartbeat",deck:0,value:0))
        } catch { search("Reconnect your Mac.") }
    }

    private func accept(_ snapshot:PadState) {
        guard var merged = snapshot.merging(state) else { return }
        if state == nil { UIApplication.shared.isIdleTimerDisabled = true }
        outbox.acknowledge(merged.acknowledged)
        merged.wired = merged.wired == true && wire?.ready == true
        lastUpdate = now
        state = merged
        offerCable()
    }

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                 withDiscoveryInfo info: [String:String]?) {
        DispatchQueue.main.async {
            guard self.browser === browser, !self.hosts.contains(peerID) else { return }
            self.hosts.append(peerID)
            if self.selected == nil { self.status = "Select your Mac" }
        }
    }
    func browser(_ browser: MCNearbyServiceBrowser,lostPeer peerID:MCPeerID) {
        DispatchQueue.main.async {
            guard self.browser === browser else { return }
            self.hosts.removeAll { $0 == peerID }
            if self.hosts.isEmpty && self.selected == nil { self.status = "Searching for a Mac…" }
        }
    }
    func browser(_ browser: MCNearbyServiceBrowser,didNotStartBrowsingForPeers error: Error) {
        DispatchQueue.main.async {
            guard self.browser === browser else { return }
            self.status = "Check Wi-Fi and Local Network access in Settings, then retry."
        }
    }
    func session(_ session: MCSession, peer peerID:MCPeerID,didChange state:MCSessionState) {
        DispatchQueue.main.async {
            guard self.session === session, self.selected == peerID else { return }
            if state == .notConnected && self.wire?.ready != true { self.search("Disconnected. Enable the controller on the Mac to retry.") }
            if state == .connected {
                self.status = "Waiting for the decks…"
                self.browser?.stopBrowsingForPeers()
                self.browser = nil
            }
        }
    }
    func session(_ session:MCSession,didReceive data:Data,fromPeer peerID:MCPeerID) {
        guard let snapshot = PadState.read(data) else { return }
        DispatchQueue.main.async {
            guard self.session === session, self.selected == peerID else { return }
            self.accept(snapshot)
        }
    }
    func session(_ session:MCSession,didReceive stream:InputStream,withName name:String,fromPeer peerID:MCPeerID) { stream.close() }
    func session(_ session:MCSession,didStartReceivingResourceWithName name:String,fromPeer peerID:MCPeerID,with progress:Progress) { progress.cancel() }
    func session(_ session:MCSession,didFinishReceivingResourceWithName name:String,fromPeer peerID:MCPeerID,at localURL:URL?,withError error:Error?) {}
}
