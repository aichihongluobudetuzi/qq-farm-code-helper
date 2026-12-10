import Darwin
import Foundation
import HevSocks5Tunnel
import NetworkExtension

/// Bridges NEPacketTunnelFlow packets to hev-socks5-tunnel through a socketpair. hev's Apple
/// tunnel handler expects a 4-byte big-endian address family before each IP packet.
final class TunnelEngine: @unchecked Sendable {
    private static let coreLock = NSLock()
    private static var coreOwner: UUID?
    private let coreToken = UUID()
    private let workerDone = DispatchGroup()
    private let packetFlow: NEPacketTunnelFlow
    private let config: Data
    private let queue = DispatchQueue(label: "io.github.ccpopy.farmhelper.tunnel", qos: .userInitiated)
    private var tunFD: Int32 = -1
    private var bridgeFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let stateLock = NSLock()
    private var runningValue = false
    private var running: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return runningValue }
        set { stateLock.lock(); runningValue = newValue; stateLock.unlock() }
    }
    var isRunning: Bool { running }
    private let queueKey = DispatchSpecificKey<UInt8>()

    init(socksPort: UInt16, password: String, mtu: Int, packetFlow: NEPacketTunnelFlow) {
        self.packetFlow = packetFlow
        let text = """
        tunnel:
          name: tun0
          mtu: \(mtu)
          ipv4: 10.231.0.1
          ipv6: 'fd71:fa42::1'
        socks5:
          address: 127.0.0.1
          port: \(socksPort)
          username: farm
          password: '\(password)'
          udp: udp
        misc:
          log-level: error
          log-file: null
          task-stack-size: 36864
          tcp-buffer-size: 16384
          udp-recv-buffer-size: 65536
          udp-copy-buffer-nums: 4
          max-session-count: 128
          # hev timeout values are milliseconds.
          connect-timeout: 10000
          tcp-read-write-timeout: 300000
          udp-read-write-timeout: 60000
        """
        self.config = Data(text.utf8)
        queue.setSpecific(key: queueKey, value: 1)
    }

    func start() throws {
        Self.coreLock.lock()
        guard Self.coreOwner == nil else {
            Self.coreLock.unlock()
            throw TunnelError.invalid("上次转发核心仍在退出，请稍后重试")
        }
        Self.coreOwner = coreToken
        Self.coreLock.unlock()
        var descriptors = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else {
            Self.coreLock.lock()
            Self.coreOwner = nil
            Self.coreLock.unlock()
            throw TunnelError.socket("socketpair 创建失败")
        }
        tunFD = descriptors[0]
        bridgeFD = descriptors[1]
        tuneSocket(tunFD)
        tuneSocket(bridgeFD)
        setNonBlocking(bridgeFD)
        running = true
        startReadLoop()
        startPacketRead()

        let config = self.config
        let fd = self.tunFD
        let token = coreToken
        let done = workerDone
        done.enter()
        Thread.detachNewThread { [weak self] in
            defer { done.leave() }
            let result: Int32
            if self?.running == true {
                result = config.withUnsafeBytes { raw -> Int32 in
                    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                    return hev_socks5_tunnel_main_from_str(base, UInt32(raw.count), fd)
                }
            } else {
                result = 0
            }
            close(fd) // The core must finish using its descriptor before it is closed.
            self?.running = false
            Self.coreLock.lock()
            if Self.coreOwner == token { Self.coreOwner = nil }
            Self.coreLock.unlock()
            SharedLog.append("VPN", "转发核心已退出（\(result)）", source: .tunnel)
        }
    }

    func stop() {
        let cleanup = {
            guard self.running || self.tunFD >= 0 else { return }
            self.running = false
            Self.coreLock.lock()
            if Self.coreOwner == self.coreToken { hev_socks5_tunnel_quit() }
            Self.coreLock.unlock()
            self.source?.cancel()
            self.source = nil
            self.bridgeFD = -1
            // The worker owns closing tunFD after hev returns; closing it here
            // could make the core access a descriptor reused by a new socket.
            self.tunFD = -1
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil { cleanup() }
        else { queue.sync(execute: cleanup) }
        if workerDone.wait(timeout: .now() + 2) == .timedOut {
            SharedLog.append("诊断", "转发核心退出超过 2 秒，阻止新核心并发启动", source: .tunnel)
        }
    }

    func stats() -> (txPackets: UInt64, txBytes: UInt64, rxPackets: UInt64, rxBytes: UInt64) {
        var txPackets = 0
        var txBytes = 0
        var rxPackets = 0
        var rxBytes = 0
        hev_socks5_tunnel_stats(&txPackets, &txBytes, &rxPackets, &rxBytes)
        return (UInt64(txPackets), UInt64(txBytes), UInt64(rxPackets), UInt64(rxBytes))
    }

    private func startPacketRead() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.queue.async {
                guard self.running else { return }
                for (index, packet) in packets.enumerated() {
                    let family = index < protocols.count ? protocols[index].int32Value : AF_INET
                    guard family == AF_INET || family == AF_INET6 else { continue }
                    self.writePacket(packet, family: family)
                }
                if self.running { self.startPacketRead() }
            }
        }
    }

    private func writePacket(_ packet: Data, family: Int32) {
        guard bridgeFD >= 0 else { return }
        var header = UInt32(bitPattern: family).bigEndian
        let result = withUnsafeMutablePointer(to: &header) { headerPointer in
            packet.withUnsafeBytes { bytes -> Int in
                guard let base = bytes.baseAddress else { return -1 }
                var vectors = [
                    iovec(iov_base: UnsafeMutableRawPointer(headerPointer), iov_len: MemoryLayout<UInt32>.size),
                    iovec(iov_base: UnsafeMutableRawPointer(mutating: base), iov_len: bytes.count),
                ]
                return writev(bridgeFD, &vectors, 2)
            }
        }
        if result <= 0, errno != EAGAIN {
            SharedLog.append("VPN", "写入转发核心失败（errno \(errno)）", source: .tunnel)
        }
    }

    private func startReadLoop() {
        let fd = bridgeFD
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        readSource.setEventHandler { [weak self] in self?.drainOutput() }
        readSource.setCancelHandler { close(fd) }
        readSource.resume()
        source = readSource
    }

    private func drainOutput() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        for _ in 0..<64 {
            guard running else { break }
            let count = read(bridgeFD, &buffer, buffer.count)
            if count > 4 {
                let family = buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard family == UInt32(AF_INET) || family == UInt32(AF_INET6) else { continue }
                let payload = Data(buffer[4..<count])
                let protocolNumber = NSNumber(value: Int32(bitPattern: family))
                packetFlow.writePackets([payload], withProtocols: [protocolNumber])
                continue
            }
            if count == 0 { break }
            if count < 0, errno == EAGAIN { break }
            break
        }
    }

    private func tuneSocket(_ fd: Int32) {
        var size: Int32 = 256 * 1024
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }

    private func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }
}
