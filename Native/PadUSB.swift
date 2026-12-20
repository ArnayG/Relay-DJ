import Darwin
import Foundation
import IOKit

// Run discovery and setup off the main thread. The paired controller supplies
// its ephemeral listener port. macOS owns USB trust and Relay authenticates
// the resulting stream before exchanging controls.
enum PadUSB {
    static func availability() -> String {
        target(until: .now() + .milliseconds(900)).status
    }

    // The caller owns the returned nonblocking descriptor, including close().
    static func connect(port: UInt16) -> Int32? {
        let deadline = DispatchTime.now() + .milliseconds(900)
        guard port >= 1024, let id = target(until: deadline).id,
              let mux = Mux(until: deadline),
              let reply = mux.request(["MessageType": "Connect", "DeviceID": id,
                                       "PortNumber": port.bigEndian]),
              reply.MessageType == "Result", reply.Number == 0 else { return nil }
        return mux.takeDescriptor()
    }

    // Decode only the fields we use. Neither serials nor pairing records are
    // needed. Each request uses its own socket with a single outstanding tag.
    private struct Reply: Decodable {
        let MessageType: String?
        let Number: Int32?
        let DeviceList: [Device]?
        struct Device: Decodable {
            let DeviceID: UInt32
            let Properties: Info
        }
        struct Info: Decodable {
            let ConnectionType: String
            let LocationID: UInt32?
            let ProductID: UInt32?
        }
    }

    private static func target(until deadline: DispatchTime) -> (id: UInt32?, status: String) {
        guard let mux = Mux(until: deadline),
              let list = mux.request(["MessageType": "ListDevices"])?.DeviceList
        else { return (nil, "USB service unavailable") }
        let pads = list.filter { $0.DeviceID != 0 && isWiredPad($0.Properties) }
        guard let pad = pads.first else { return (nil, "No USB iPad") }
        guard pads.count == 1 else { return (nil, "Connect only one USB iPad") }
        return (pad.DeviceID, "USB iPad detected")
    }

    // usbmuxd lists phones and network devices too. Match its physical USB
    // location and product against the system registry before opening a port.
    private static func isWiredPad(_ info: Reply.Info) -> Bool {
        guard info.ConnectionType == "USB", let location = info.LocationID,
              let product = info.ProductID else { return false }
        let properties: [String: Any] = ["idVendor": 0x05ac, "idProduct": product,
                                         "locationID": Int32(bitPattern: location)]
        let match = [kIOProviderClassKey: "IOUSBHostDevice", kIOPropertyMatchKey: properties] as CFDictionary
        let device = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard device != 0 else { return false }
        defer { IOObjectRelease(device) }
        guard let name = IORegistryEntryCreateCFProperty(device, "USB Product Name" as CFString,
                                                         kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        else { return false }
        return name == "iPad" || name.hasPrefix("iPad ")
    }

    private final class Mux {
        private var fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        private let deadline: DispatchTime

        init?(until deadline: DispatchTime) {
            self.deadline = deadline
            var on: Int32 = 1
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard fd >= 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, size) == 0 else { return nil }

            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: "/var/run/usbmuxd".utf8) }
            let status = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if status != 0 {
                var error: Int32 = 0
                guard errno == EINPROGRESS, ready(POLLOUT),
                      getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { return nil }
            }
        }

        deinit { if fd >= 0 { Darwin.close(fd) } }

        func takeDescriptor() -> Int32 {
            defer { fd = -1 }
            return fd
        }

        func request(_ fields: [String: Any]) -> Reply? {
            var message = fields
            message["ProgName"] = "Relay"
            message["ClientVersionString"] = "Relay 1.0"
            message["kLibUSBMuxVersion"] = 3
            guard let plist = try? PropertyListSerialization.data(fromPropertyList: message,
                                                                 format: .xml, options: 0) else { return nil }
            // usbmux v1 has a 16-byte little-endian header followed by a plist.
            let header = [UInt32(plist.count + 16), 1, 8, 1].map(\.littleEndian)
            var packet = header.withUnsafeBytes { Data($0) }
            packet.append(plist)
            var response = [UInt32](repeating: 0, count: 4)
            guard packet.withUnsafeMutableBytes({ transfer($0, POLLOUT) }),
                  response.withUnsafeMutableBytes({ transfer($0, POLLIN) }),
                  response[1...] == header[1...] else { return nil }
            let length = Int(UInt32(littleEndian: response[0]))
            guard (17...262_144).contains(length) else { return nil }
            // Read exactly one reply. First Relay bytes can arrive with it.
            var payload = Data(count: length - 16)
            guard payload.withUnsafeMutableBytes({ transfer($0, POLLIN) }) else { return nil }
            return try? PropertyListDecoder().decode(Reply.self, from: payload)
        }

        private func ready(_ event: Int32) -> Bool {
            var item = pollfd(fd: fd, events: Int16(event), revents: 0)
            while true {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline.uptimeNanoseconds else { return false }
                let ms = (deadline.uptimeNanoseconds - now + 999_999) / 1_000_000
                let count = poll(&item, 1, Int32(ms))
                if count < 0 && errno == EINTR { continue }
                return count == 1 && item.revents & item.events != 0
            }
        }

        private func transfer(_ bytes: UnsafeMutableRawBufferPointer, _ event: Int32) -> Bool {
            guard let start = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                guard ready(event) else { return false }
                let n = event == POLLIN
                    ? Darwin.recv(fd, start + offset, bytes.count - offset, 0)
                    : Darwin.send(fd, start + offset, bytes.count - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
}
