import Foundation
import Network
import Security

struct HTTPResponseHead: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let contentLength: Int?
    let isChunked: Bool
}

// Protected internally by `lock`; mutable `claimed` state is only accessed while holding `lock`.
// swiftlint:disable:next unchecked_concurrency
final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

// MARK: - Persistent TLS HTTP/1.1 Keep-Alive Connection via Apple Network.framework

// Serialized by `queue` (dedicated serial DispatchQueue) and sequential async callers per connection.
// swiftlint:disable:next unchecked_concurrency
final class WarmTLSConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private(set) var tcpHandshakeMs: Double = 0
    private(set) var tlsHandshakeMs: Double = 0

    private init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    static func connect(host: NWEndpoint.Host, sniHost: String, timeoutSeconds: Double) async throws -> WarmTLSConnection {
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, sniHost)
        sec_protocol_options_add_tls_application_protocol(tlsOptions.securityProtocolOptions, "http/1.1")
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.connectionTimeout = max(3, Int(timeoutSeconds))

        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        let conn = NWConnection(host: host, port: 443, using: params)
        let queue = DispatchQueue(label: "skycurrent.tls.\(UUID().uuidString.prefix(8))")
        let wrapper = WarmTLSConnection(connection: conn, queue: queue)

        let start = ContinuousClock.now
        try await awaitReady(connection: conn, queue: queue, timeoutSeconds: timeoutSeconds)

        let fallbackTotalMs = elapsedMs(since: start)
        await captureHandshakeReport(for: wrapper, connection: conn, queue: queue, fallbackTotalMs: fallbackTotalMs)
        return wrapper
    }

    private static func awaitReady(
        connection: NWConnection,
        queue: DispatchQueue,
        timeoutSeconds: Double
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = OneShotGate()

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                if gate.claim() {
                    connection.cancel()
                    continuation.resume(throwing: ProbeError.timeout)
                }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.claim() { continuation.resume() }
                case .failed(let err):
                    if gate.claim() {
                        connection.cancel()
                        continuation.resume(throwing: ProbeError.connectionFailed(err.localizedDescription))
                    }
                case .waiting(let err):
                    if case .posix(let code) = err, code == .ECONNREFUSED || code == .ENETUNREACH {
                        if gate.claim() {
                            connection.cancel()
                            continuation.resume(throwing: ProbeError.connectionFailed(err.localizedDescription))
                        }
                    }
                case .cancelled:
                    if gate.claim() {
                        continuation.resume(throwing: ProbeError.connectionFailed("Connection canceled"))
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private static func captureHandshakeReport(
        for wrapper: WarmTLSConnection,
        connection: NWConnection,
        queue: DispatchQueue,
        fallbackTotalMs: Double
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = OneShotGate()
            queue.asyncAfter(deadline: .now() + .milliseconds(400)) {
                if gate.claim() { continuation.resume() }
            }
            connection.requestEstablishmentReport(queue: queue) { report in
                if let report {
                    for hs in report.handshakes {
                        let ms = hs.handshakeDuration * 1000.0
                        if hs.definition == NWProtocolTCP.definition {
                            wrapper.tcpHandshakeMs = ms
                        } else if hs.definition == NWProtocolTLS.definition {
                            wrapper.tlsHandshakeMs = ms
                        }
                    }
                }
                if wrapper.tcpHandshakeMs <= 0 {
                    wrapper.tcpHandshakeMs = fallbackTotalMs / 2.0
                }
                if gate.claim() { continuation.resume() }
            }
        }
    }

    func request(path: String, hostHeader: String) async throws -> (Double, HTTPResponseHead) {
        let userAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 " +
            "(KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        let reqText =
            "GET \(path) HTTP/1.1\r\n" +
            "Host: \(hostHeader)\r\n" +
            "User-Agent: \(userAgent)\r\n" +
            "Accept: */*\r\n" +
            "Cache-Control: no-cache\r\n" +
            "Connection: keep-alive\r\n\r\n"

        let sendStart = ContinuousClock.now
        try await sendAll(Data(reqText.utf8))

        // Read until header delimiter (\r\n\r\n), measuring TTFB at the very first response chunk
        var firstByteMs: Double?
        let delimiter = Data([13, 10, 13, 10])

        while buffer.range(of: delimiter) == nil {
            let chunk = try await receiveChunk(timeoutSeconds: 6)
            if firstByteMs == nil {
                firstByteMs = Self.elapsedMs(since: sendStart)
            }
            buffer.append(chunk)
            if buffer.count > 65_536 {
                throw ProbeError.invalidHTTPResponse
            }
        }

        guard let headerEndRange = buffer.range(of: delimiter) else {
            throw ProbeError.invalidHTTPResponse
        }

        let headerData = buffer.subdata(in: buffer.startIndex..<headerEndRange.lowerBound)
        buffer.removeSubrange(buffer.startIndex..<headerEndRange.upperBound)

        let head = try parseHTTPHead(headerData)
        try await drainBody(head: head)

        return (firstByteMs ?? Self.elapsedMs(since: sendStart), head)
    }

    func close() {
        connection.cancel()
    }

    private func sendAll(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { err in
                if let err {
                    continuation.resume(throwing: ProbeError.connectionFailed(err.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func receiveChunk(timeoutSeconds: Double) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let gate = OneShotGate()
            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                if gate.claim() {
                    continuation.resume(throwing: ProbeError.timeout)
                }
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, err in
                guard gate.claim() else { return }
                if let err {
                    continuation.resume(throwing: ProbeError.connectionFailed(err.localizedDescription))
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: ProbeError.connectionFailed("Connection closed"))
                } else {
                    continuation.resume(throwing: ProbeError.invalidHTTPResponse)
                }
            }
        }
    }

    private func parseHTTPHead(_ data: Data) throws -> HTTPResponseHead {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ProbeError.invalidHTTPResponse
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw ProbeError.invalidHTTPResponse
        }
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let code = Int(parts[1]) else {
            throw ProbeError.invalidHTTPResponse
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }

        let contentLength = headers["content-length"].flatMap(Int.init)
        let isChunked = (headers["transfer-encoding"] ?? "").lowercased().contains("chunked")
        return HTTPResponseHead(
            statusCode: code,
            headers: headers,
            contentLength: contentLength,
            isChunked: isChunked
        )
    }

    private func drainBody(head: HTTPResponseHead) async throws {
        if let length = head.contentLength {
            while buffer.count < length {
                buffer.append(try await receiveChunk(timeoutSeconds: 5))
            }
            if length > 0 {
                buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: length))
            }
            return
        }

        if head.isChunked {
            try await drainChunkedBody()
        }
    }

    private func drainChunkedBody() async throws {
        let crlf = Data([13, 10])
        while true {
            while buffer.range(of: crlf) == nil {
                buffer.append(try await receiveChunk(timeoutSeconds: 5))
            }
            guard let lineRange = buffer.range(of: crlf) else { break }
            let sizeData = buffer.subdata(in: buffer.startIndex..<lineRange.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<lineRange.upperBound)
            let sizeStr = (String(data: sizeData, encoding: .ascii) ?? "0")
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces) ?? "0"
            guard let chunkSize = Int(sizeStr, radix: 16) else { break }

            if chunkSize == 0 {
                try await drainChunkedTrailers(crlf: crlf)
                break
            }

            let needed = chunkSize + 2
            while buffer.count < needed {
                buffer.append(try await receiveChunk(timeoutSeconds: 5))
            }
            buffer.removeFirst(needed)
        }
    }

    private func drainChunkedTrailers(crlf: Data) async throws {
        while buffer.count < 2 {
            buffer.append(try await receiveChunk(timeoutSeconds: 5))
        }
        if buffer.prefix(2) == crlf {
            buffer.removeFirst(2)
        } else {
            let trailerEnd = Data([13, 10, 13, 10])
            while buffer.range(of: trailerEnd) == nil {
                buffer.append(try await receiveChunk(timeoutSeconds: 5))
            }
            if let range = buffer.range(of: trailerEnd) {
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            }
        }
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let dur = ContinuousClock.now - start
        let comps = dur.components
        return Double(comps.seconds) * 1000.0 + Double(comps.attoseconds) / 1e15
    }
}
