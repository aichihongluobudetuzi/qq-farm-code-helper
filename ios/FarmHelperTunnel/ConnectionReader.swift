import Foundation
import Network

final class ConnectionReader {
    private let readChunk: (Int) async throws -> Data?
    private var buffer = Data()

    init(readChunk: @escaping (Int) async throws -> Data?) { self.readChunk = readChunk }

    convenience init(_ connection: NWConnection) {
        self.init { maximum in try await connection.readChunk(maximumLength: maximum) }
    }

    func readExact(_ count: Int) async throws -> Data {
        while buffer.count < count {
            guard let chunk = try await readChunk(max(4096, count)) else {
                throw TunnelError.closed
            }
            buffer.append(chunk)
        }
        let result = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(result)
    }

    func takeBuffered() -> Data {
        // Data.removeFirst preserves startIndex; readHello uses zero-based byte ranges.
        let data = Data(buffer)
        buffer.removeAll()
        return data
    }

    struct HelloData {
        let result: TlsHelloResult
        let consumed: Data
        let extra: Data
    }

    func readHello(maximum: Int = 65536) async throws -> HelloData {
        var data = takeBuffered()
        while true {
            let parsed = TlsHelloParser.parse(data)
            switch parsed {
            case .needMore:
                if data.count >= maximum {
                    return HelloData(result: .notTLS(consumed: data.count), consumed: data, extra: Data())
                }
                guard let chunk = try await readChunk(16384) else {
                    throw TunnelError.closed
                }
                data.append(chunk)
            case .notTLS(let consumed):
                let count = min(max(consumed, 0), data.count)
                return HelloData(
                    result: parsed,
                    consumed: data.subdata(in: 0..<count),
                    extra: data.subdata(in: count..<data.count)
                )
            case .parsed(let consumed, _):
                let count = min(max(consumed, 0), data.count)
                return HelloData(
                    result: parsed,
                    consumed: data.subdata(in: 0..<count),
                    extra: data.subdata(in: count..<data.count)
                )
            }
        }
    }
}

