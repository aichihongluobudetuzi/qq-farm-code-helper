import Darwin
import Foundation

// This executable links the production relay and uses real loopback UDP sockets.
// No external DNS or farm credentials are needed.
struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(description: message) }
}

final class TestSocket {
    let fd: Int32
    let family: Int32
    let port: UInt16

    init(family: Int32) throws {
        self.family = family
        let fd = socket(family, SOCK_DGRAM, 0)
        self.fd = fd
        guard fd >= 0 else { throw TestFailure(description: "socket failed: \(errno)") }
        var info: UnsafeMutablePointer<addrinfo>?
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_DGRAM
        let host = family == AF_INET ? "127.0.0.1" : "::1"
        guard getaddrinfo(host, "0", &hints, &info) == 0, let address = info else {
            close(fd)
            throw TestFailure(description: "loopback address unavailable")
        }
        let result = bind(fd, address.pointee.ai_addr, socklen_t(address.pointee.ai_addrlen))
        freeaddrinfo(info)
        guard result == 0 else {
            close(fd)
            throw TestFailure(description: "bind failed: \(errno)")
        }
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let named = withUnsafeMutablePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else {
            close(fd)
            throw TestFailure(description: "getsockname failed")
        }
        port = withUnsafeBytes(of: storage) { raw in
            UInt16(raw[2]) << 8 | UInt16(raw[3])
        }
    }

    deinit { close(fd) }

    func readable(timeout: Int32 = 2000) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&descriptor, 1, timeout) == 1 && descriptor.revents & Int16(POLLIN) != 0
    }

    func send(_ data: [UInt8], address: inout sockaddr_storage, length: socklen_t) throws {
        let count = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, data, data.count, 0, $0, length)
            }
        }
        try check(count == data.count, "sendto failed: \(errno)")
    }

    func send(_ data: [UInt8], toRelay port: UInt16) throws {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let count = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, data, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try check(count == data.count, "send to relay failed")
    }

    func receive() throws -> ([UInt8], sockaddr_storage, socklen_t) {
        var bytes = [UInt8](repeating: 0, count: 65535)
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let count = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(fd, &bytes, bytes.count, 0, $0, &length)
            }
        }
        try check(count >= 0, "recvfrom failed")
        return (Array(bytes.prefix(max(0, count))), address, length)
    }

    var addressHeader: [UInt8] {
        let address: [UInt8] = family == AF_INET ? [1, 127, 0, 0, 1] : [4] + [UInt8](repeating: 0, count: 15) + [1]
        return address + [UInt8(port >> 8), UInt8(port & 0xff)]
    }
}

func roundTrip(relay: UdpRelay, client: TestSocket, server: TestSocket, header: [UInt8], payload: [UInt8], label: String) throws {
    try client.send([0, 0, 0] + header + payload, toRelay: relay.port)
    try check(server.readable(), "\(label) request did not reach upstream")
    let (received, sender, length) = try server.receive()
    try check(received == payload, "\(label) payload changed")
    var destination = sender
    try server.send(received, address: &destination, length: length)
    try check(client.readable(), "\(label) reply did not reach client")
    let (reply, _, _) = try client.receive()
    try check(reply == [0, 0, 0] + server.addressHeader + payload, "\(label) reply header or payload changed")
    print("PASS \(label)")
}

func run() throws {
    guard let relay = UdpRelay() else { throw TestFailure(description: "relay could not start") }
    defer { relay.stop() }
    let client = try TestSocket(family: AF_INET)
    let ipv4 = try TestSocket(family: AF_INET)
    // Synthetic DNS query for example.invalid, with a fixed non-secret transaction ID.
    let dns: [UInt8] = [0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 7] + Array("example".utf8) + [7] + Array("invalid".utf8) + [0, 0, 1, 0, 1]
    try roundTrip(relay: relay, client: client, server: ipv4, header: ipv4.addressHeader, payload: dns, label: "IPv4 DNS")
    let ipv6 = try TestSocket(family: AF_INET6)
    try roundTrip(relay: relay, client: client, server: ipv6, header: ipv6.addressHeader, payload: [0, 255, 0, 128, 5], label: "IPv6 binary UDP")
    let name = Array("127.0.0.1".utf8)
    let domain: [UInt8] = [3, UInt8(name.count)] + name + [UInt8(ipv4.port >> 8), UInt8(ipv4.port & 0xff)]
    try roundTrip(relay: relay, client: client, server: ipv4, header: domain, payload: dns, label: "Domain address")

    // Invalid RSV, unsupported fragmentation and truncated IPv4/domain headers must drop.
    let malformed: [[UInt8]] = [
        [5, 0, 0] + ipv4.addressHeader + dns,
        [0, 1, 0] + ipv4.addressHeader + dns,
        [0, 0, 1] + ipv4.addressHeader + dns,
        [0, 0, 0, 1, 127],
        [0, 0, 0, 3, 20, 65],
        [0, 0, 0],
    ]
    for frame in malformed { try client.send(frame, toRelay: relay.port) }
    try check(!ipv4.readable(timeout: 250), "Malformed packet was forwarded")
    try check(!client.readable(timeout: 50), "Unexpected reply to malformed packet")
    try roundTrip(relay: relay, client: client, server: ipv4, header: ipv4.addressHeader, payload: dns, label: "Valid packet after malformed input")
    print("PASS malformed datagrams rejected; relay remains usable")
}


func waitUntil(_ message: String, timeout: TimeInterval = 2, condition: () -> Bool) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !condition() {
        try check(ProcessInfo.processInfo.systemUptime < deadline, message)
        usleep(10_000)
    }
}

func testAssociationLifecycle() throws {
    guard let relay = UdpRelay(maxAssociations: 2, idleTimeout: 0.5) else {
        throw TestFailure(description: "bounded relay could not start")
    }
    defer { relay.stop() }
    let server = try TestSocket(family: AF_INET)
    let clients = try (0..<3).map { _ in try TestSocket(family: AF_INET) }
    let payload: [UInt8] = [17, 0, 255]
    for index in 0..<2 {
        try roundTrip(relay: relay, client: clients[index], server: server,
                      header: server.addressHeader, payload: payload, label: "Association \(index)")
    }
    try check(relay.snapshot().associations == 2, "association count should reach limit")
    try clients[2].send([0, 0, 0] + server.addressHeader + payload, toRelay: relay.port)
    try waitUntil("association cap was not enforced") { relay.snapshot().rejected == 1 }
    try check(relay.snapshot().associations == 2, "association limit exceeded")
    try check(!server.readable(timeout: 30), "overflow association reached upstream")
    // No incoming traffic is needed: the timer must release idle associations.
    try waitUntil("idle associations were not expired") { relay.snapshot().associations == 0 }
    try check(relay.snapshot().expired == 2, "expired association count incorrect")
    try roundTrip(relay: relay, client: clients[2], server: server,
                  header: server.addressHeader, payload: payload, label: "Association after expiry")

    // Exercise cancellation while packets are queued, then allocate a replacement
    // relay while old cancel handlers may still be pending (descriptor reuse).
    for _ in 0..<64 {
        try clients[2].send([0, 0, 0] + server.addressHeader + payload, toRelay: relay.port)
    }
    relay.stop()
    relay.stop()
    try check(!relay.snapshot().active && relay.snapshot().associations == 0,
              "stop did not clear associations synchronously")
    guard let replacement = UdpRelay(maxAssociations: 1, idleTimeout: 1) else {
        throw TestFailure(description: "replacement relay could not start")
    }
    defer { replacement.stop() }
    let newServer = try TestSocket(family: AF_INET)
    try roundTrip(relay: replacement, client: clients[0], server: newServer,
                  header: newServer.addressHeader, payload: payload, label: "Relay after concurrent stop")
    print("PASS association cap, idle expiry and idempotent stop")
}

do {
    try run()
    try testAssociationLifecycle()
} catch {
    fputs("UDP relay integration FAILED: \(error)\n", stderr)
    exit(1)
}
