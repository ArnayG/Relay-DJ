// mkdir -p .build
// swiftc -O iPadController/{PadWire,Shared}.swift Tools/check-pad-wire.swift -o .build/check-pad-wire
// .build/check-pad-wire
import Darwin
import Foundation

@main struct CheckPadWire {
    static func main() {
        exercise(wrongKey: false)
        exercise(wrongKey: true)
        print("Pad wire passed ordered commands, state updates, retries, teardown and wrong-key rejection")
    }

    static func connect(_ port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_port = port.bigEndian
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        precondition(result == 0, "Mac loopback connect failed")
        var yes: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func wait(_ condition: @autoclosure () -> Bool, line: UInt = #line) {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !condition() {
            precondition(ProcessInfo.processInfo.systemUptime < deadline, "Timed out at line \(line)")
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
    }

    static func exercise(wrongKey: Bool) {
        let count = 64, burst = 32
        let largeMessage = String(repeating: "x", count: 24_000)
        var pad: PadWire?, states = 0, duplicates = 0
        var outbox = PadOutbox(), order = PadCommandOrder()
        var closed = Set<ObjectIdentifier>(), greeted = Set<ObjectIdentifier>()
        var start = 0.0, times = [Double]()
        func command(_ i: Int) -> PadCommand {
            PadCommand(action: "volume", deck: i % 2, value: Double(i) / Double(count))
        }
        func send(_ wire: PadWire, _ i: Int) {
            start = ProcessInfo.processInfo.systemUptime
            wire.send(outbox.packet(command(i))!)
        }
        func close(_ wire: PadWire) {
            precondition(closed.insert(ObjectIdentifier(wire)).inserted, "Duplicate close")
        }
        func receive(_ wire: PadWire, _ data: Data) -> Bool {
            precondition(!wrongKey && wire.ready, "Unauthenticated frame")
            let id = ObjectIdentifier(wire)
            if data.isEmpty { precondition(greeted.insert(id).inserted); return false }
            precondition(greeted.contains(id) && !closed.contains(id))
            return true
        }
        guard let listener = PadWireListener({ source, client in
            precondition(pad == nil, "Listener accepted twice")
            pad = PadWire(fd: client, offer: source.offer, isPad: true, state: { wire, state in
                precondition(Thread.isMainThread && wire.ready && greeted.contains(ObjectIdentifier(wire)))
                let expected = command(states)
                precondition(state.sequence == states + 1 && state.acknowledged == states + 1)
                outbox.acknowledge(state.acknowledged)
                precondition(state.wired == true && state.decks[expected.deck].volume == expected.value)
                if states == 0 { precondition(state.message == largeMessage) }
                if states > 0 && states < burst {
                    times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                }
                states += 1
                if states < burst { send(wire, states) }
                // Simulate a handoff before any of the burst is acknowledged.
                if states == burst {
                    for i in burst..<count { send(wire, i) }
                    for pending in outbox.replay { wire.send(pending) }
                }
            }, receive: { wire,data in
                precondition(!receive(wire,data))
            }, close: close)
        }) else { print("Could not bind the IPv4 loopback listener"); exit(1) }
        let offer = try! JSONDecoder().decode(PadWireOffer.self, from: JSONEncoder().encode(listener.offer))
        precondition(offer.valid && offer.key == listener.offer.key)
        let key = wrongKey ? PadWireOffer(port: offer.port) : offer
        let mac = PadWire(fd: connect(offer.port), offer: key, isPad: false, receive: { wire, data in
            guard receive(wire, data) else { return }
            let input = try! JSONDecoder().decode(PadCommand.self, from: data)
            var expected = command(order.latest)
            expected.serial = order.latest + 1
            guard order.accepts(input) else { duplicates += 1; return }
            precondition(input == expected)
            var state = PadState(wired: true, acknowledged: input.serial)
            state.decks[input.deck].volume = input.value
            state.sequence = order.latest
            // Force the first frame across multiple reads.
            if order.latest == 1 { state.message = largeMessage }
            wire.send(state)
        }, close: close)
        defer { withExtendedLifetime((listener, pad, mac)) {} }
        if wrongKey {
            mac.send(try! JSONEncoder().encode(PadState()))
        } else {
            wait(greeted.count == 2)
            send(pad!, 0)
            wait(states == count && duplicates == count - burst)
            precondition(order.latest == count && outbox.replay.isEmpty)
            mac.stop()
            mac.stop()
            let samples = times.sorted()
            print(String(format: "Mac loopback median command-to-state round trip %.3f ms", samples[samples.count / 2]))
        }
        wait(closed.count == 2)
        if wrongKey { precondition(greeted.isEmpty && !mac.ready && pad?.ready == false) }
    }
}
