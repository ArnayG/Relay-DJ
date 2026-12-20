import CryptoKit
import Darwin
import Foundation

/// A single-use capability exchanged inside an already approved, encrypted
/// Multipeer session. No static port, pairing database or persistent secret.
struct PadWireOffer: Codable {
    let port: UInt16
    let key: Data
    var valid: Bool { port >= 1024 && key.count == 32 }
    init(port: UInt16) {
        self.port = port
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

/// Each endpoint sends an authenticated greeting before any application
/// frames. Direction and message number are bound into the authentication
/// tag. Reject duplicate, reordered, malformed and oversized records.
final class PadWire {
    private let io = DispatchQueue(label:"relay.controller.wire",qos:.userInteractive)
    private let fd: Int32
    private let key: SymmetricKey
    private let isPad: Bool
    private let reader: DispatchSourceRead
    private var writer: DispatchSourceWrite?
    private var input = Data(), output = Data()
    private var received: UInt64 = 0, sent: UInt64 = 0
    private var closed = false
    private let didReceive: (PadWire,Data)->Void
    private let didClose: (PadWire)->Void
    private let didUpdate: ((PadWire,PadState)->Void)?
    private(set) var ready = false
    let started = ProcessInfo.processInfo.systemUptime
    private(set) var lastRead = ProcessInfo.processInfo.systemUptime

    init(fd: Int32, offer: PadWireOffer, isPad: Bool,
         state: ((PadWire,PadState)->Void)? = nil,
         receive: @escaping (PadWire,Data)->Void, close: @escaping (PadWire)->Void) {
        self.fd = fd
        self.key = SymmetricKey(data:offer.key)
        self.isPad = isPad
        didReceive = receive
        didClose = close
        didUpdate = state
        var yes: Int32 = 1
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,socklen_t(MemoryLayout.size(ofValue:yes)))
        _ = fcntl(fd,F_SETFL,fcntl(fd,F_GETFL) | O_NONBLOCK)
        reader = DispatchSource.makeReadSource(fileDescriptor:fd,queue:io)
        reader.setCancelHandler { Darwin.close(fd) }
        reader.setEventHandler { [weak self] in self?.readFrames() }
        reader.resume()
        send(Data())
    }

    deinit { writer?.cancel(); reader.cancel() }
    func stop() { io.async { self.finish() } }
    private func finish() {
        guard !closed else { return }
        closed = true
        writer?.cancel(); writer = nil
        reader.cancel()
        DispatchQueue.main.async { self.didClose(self) }
    }
    private func header(_ pad:Bool,_ number:UInt64) -> Data {
        var bytes = Data([pad ? 1:0])
        withUnsafeBytes(of:number.bigEndian) { bytes.append(contentsOf:$0) }
        return bytes
    }
    func send(_ data:Data) {
        io.async { self.writeFrame(data) }
    }
    // SwiftUI and the mixer thread only exchange immutable state. Keep the
    // page-size JSON encoding and decoding on the ordered cable queue.
    func send(_ state:PadState) {
        io.async {
            guard !self.closed,let packet=try? JSONEncoder().encode(state) else { return }
            self.writeFrame(packet)
        }
    }
    private func writeFrame(_ data:Data) {
        guard !closed else { return }
        do {
            guard data.count < 65536, output.count < 131072 else { finish(); return }
            let aad = header(isPad,sent)
            let box = try ChaChaPoly.seal(data,using:key,authenticating:aad)
            sent &+= 1
            withUnsafeBytes(of:UInt32(box.combined.count).bigEndian) { output.append(contentsOf:$0) }
            output.append(box.combined)
            flush()
        } catch { finish() }
    }
    private func flush() {
        guard !closed else { return }
        while !output.isEmpty {
            let n = output.withUnsafeBytes { Darwin.send(fd,$0.baseAddress,$0.count,0) }
            if n>0 { output.removeFirst(n); continue }
            if n<0 && errno == EINTR { continue }
            if n<0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if writer == nil {
                    let writable = DispatchSource.makeWriteSource(fileDescriptor:fd,queue:io)
                    writer = writable
                    writable.setEventHandler { [weak self] in self?.flush() }
                    writable.resume()
                }
                return
            }
            finish(); return
        }
        writer?.cancel(); writer = nil
    }
    private func readFrames() {
        guard !closed else { return }
        var bytes = [UInt8](repeating:0,count:16384)
        while true {
            let n = Darwin.recv(fd,&bytes,bytes.count,0)
            if n<0 && errno == EINTR { continue }
            if n<0 && (errno == EAGAIN || errno == EWOULDBLOCK) { return }
            guard n>0 else { finish(); return }
            input.append(contentsOf:bytes.prefix(n))
            while input.count>=4 {
                let length = input.prefix(4).reduce(0) { $0*256+Int($1) }
                guard (28...65563).contains(length) else { finish(); return }
                guard input.count>=length+4 else { break }
                let record = Data(input.dropFirst(4).prefix(length))
                input.removeFirst(length+4)
                do {
                    let sealed = try ChaChaPoly.SealedBox(combined:record)
                    let data = try ChaChaPoly.open(sealed,using:key,authenticating:header(!isPad,received))
                    guard data.isEmpty == (received==0) else { finish(); return }
                    received &+= 1
                    let snapshot = data.isEmpty || didUpdate == nil ? nil:PadState.read(data)
                    if !data.isEmpty && didUpdate != nil && snapshot == nil { continue }
                    DispatchQueue.main.async {
                        self.ready = true
                        self.lastRead = ProcessInfo.processInfo.systemUptime
                        if let snapshot { self.didUpdate?(self,snapshot) }
                        else { self.didReceive(self,data) }
                    }
                } catch { finish(); return }
            }
        }
    }
}

// The local port is accessible via the paired USB link. Bind to loopback
// exclusively, never to the campus network. The first accept retires it.
final class PadWireListener {
    let offer: PadWireOffer
    private let listener: DispatchSourceRead
    init?(_ accept: @escaping (PadWireListener,Int32)->Void) {
        let fd = socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(addr.sin_len)
        let ok = withUnsafeMutablePointer(to:&addr) { pointer -> Bool in
            pointer.withMemoryRebound(to:sockaddr.self,capacity:1) {
                Darwin.bind(fd,$0,size) == 0 && Darwin.listen(fd,1)==0 && getsockname(fd,$0,&size)==0
            }
        }
        guard ok, fcntl(fd,F_SETFL,O_NONBLOCK)==0 else { Darwin.close(fd); return nil }
        offer = PadWireOffer(port:UInt16(bigEndian:addr.sin_port))
        listener = DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        listener.setCancelHandler { Darwin.close(fd) }
        listener.setEventHandler { [weak self] in
            guard let self, !self.listener.isCancelled else { return }
            let client = Darwin.accept(fd,nil,nil)
            guard client>=0 else { return }
            self.listener.cancel()
            var yes:Int32=1
            setsockopt(client,IPPROTO_TCP,TCP_NODELAY,&yes,socklen_t(MemoryLayout.size(ofValue:yes)))
            accept(self,client)
        }
        listener.resume()
    }
    deinit { listener.cancel() }
}
