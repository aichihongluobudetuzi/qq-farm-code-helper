import Darwin
import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}
private func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw TestFailure(description: message) }
}
private final class Chunks {
    var chunks: [Data]
    private(set) var reads = 0
    init(_ chunks: [Data]) { self.chunks = chunks }
    func next(_ maximum: Int) -> Data? {
        reads += 1
        guard !chunks.isEmpty else { return nil }
        let data = chunks.removeFirst()
        precondition(data.count <= maximum)
        return data
    }
}
private func u16(_ value: Int) -> [UInt8] {
    [UInt8(value >> 8), UInt8(value & 255)]
}
private func clientHello(_ host: String) -> Data {
    let name = Array(host.utf8)
    let entry: [UInt8] = [0] + u16(name.count) + name
    let serverName = u16(entry.count) + entry
    let ext: [UInt8] = [0, 0] + u16(serverName.count) + serverName
    var body: [UInt8] = [3, 3] + [UInt8](repeating: 0x42, count: 32)
    body += [0, 0, 2, 0x13, 1, 1, 0]
    body += u16(ext.count) + ext
    let handshake: [UInt8] = [1, 0, UInt8(body.count >> 8), UInt8(body.count & 255)] + body
    return Data([22, 3, 3] + u16(handshake.count) + handshake)
}
private func runTLS(chunks: [Data], prefix: Data, hello: Data, extra: Data, label: String) async throws {
    let source = Chunks(chunks)
    let reader = ConnectionReader(readChunk: { maximum in source.next(maximum) })
    // Repeated exact reads reproduce SOCKS parsing removing prefixes from one buffer.
    let first = try await reader.readExact(2)
    let rest = try await reader.readExact(prefix.count - 2)
    try expect(first == Data(prefix.prefix(2)), "\(label): first SOCKS bytes")
    try expect(rest == Data(prefix.dropFirst(2)), "\(label): remaining SOCKS bytes")
    try expect(first.startIndex == 0 && rest.startIndex == 0, "\(label): exact reads rebased")
    let result = try await reader.readHello()
    try expect(result.result == .parsed(consumed: hello.count, serverName: "farm.example"), "\(label): parsed SNI")
    try expect(result.consumed == hello, "\(label): ClientHello bytes preserved")
    try expect(result.extra == extra, "\(label): coalesced extra preserved")
    try expect(result.consumed.startIndex == 0 && result.extra.startIndex == 0, "\(label): hello outputs rebased")
    try expect(source.reads == chunks.count, "\(label): no extra transport reads")
}
private func runTests() async throws {
    let prefix = Data([5, 1, 2, 1, 4, 102, 97, 114, 109, 0])
    let hello = clientHello("farm.example")
    let extra = Data([23, 3, 3, 0, 2, 0xaa, 0xbb])
    let all = prefix + hello + extra
    try await runTLS(chunks: [all], prefix: prefix, hello: hello, extra: extra, label: "coalesced")
    let cuts = [1, 3, prefix.count + 2, prefix.count + 5, all.count]
    var chunks: [Data] = []
    var offset = 0
    for cut in cuts {
        chunks.append(all.subdata(in: offset..<cut))
        offset = cut
    }
    try await runTLS(chunks: chunks, prefix: prefix, hello: hello, extra: extra, label: "fragmented record header")
    let oneByte = all.prefix(prefix.count + 7).map { Data([$0]) }
    try await runTLS(chunks: oneByte + [all.subdata(in: (prefix.count + 7)..<all.count)], prefix: prefix, hello: hello, extra: extra, label: "one-byte chunks")

    let opaque = Data("GET / HTTP/1.1\r\n\r\n".utf8)
    let source = Chunks([prefix + opaque])
    let reader = ConnectionReader(readChunk: { maximum in source.next(maximum) })
    _ = try await reader.readExact(prefix.count)
    let result = try await reader.readHello()
    try expect(result.result == .notTLS(consumed: 5), "nonTLS classification")
    try expect(result.consumed + result.extra == opaque, "nonTLS preserves every byte")
    try expect(result.consumed.startIndex == 0 && result.extra.startIndex == 0, "nonTLS outputs rebased")

    let buffered = ConnectionReader(readChunk: { _ in prefix + opaque })
    _ = try await buffered.readExact(prefix.count)
    let remainder = buffered.takeBuffered()
    try expect(remainder == opaque && remainder.startIndex == 0, "takeBuffered rebases after removeFirst")
    try expect(buffered.takeBuffered().isEmpty, "takeBuffered consumes buffer once")

    let closed = ConnectionReader(readChunk: { _ in nil })
    do {
        _ = try await closed.readExact(1)
        throw TestFailure(description: "EOF should throw TunnelError.closed")
    } catch TunnelError.closed { }
    print("ConnectionReader regression tests passed")
}
@main
private struct Main {
    static func main() async {
        do { try await runTests() }
        catch {
            fputs("ConnectionReader regression failed: \(error)\n", stderr)
            exit(1)
        }
    }
}
