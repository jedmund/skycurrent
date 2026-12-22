import Darwin
import Foundation
import Network
import Security

enum ProbeError: LocalizedError {
    case invalidIP(String)
    case timeout
    case connectionFailed(String)
    case invalidHTTPResponse

    var errorDescription: String? {
        switch self {
        case .invalidIP(let ip): return "Invalid IPv4 address: \(ip)"
        case .timeout: return "Timed out"
        case .connectionFailed(let msg): return msg
        case .invalidHTTPResponse: return "Invalid HTTP response"
        }
    }
}

struct HTTPResponseHead: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let contentLength: Int?
    let isChunked: Bool
}

enum ProbeEngine {
    // MARK: - IPv4 Validation

    static func isValidIPv4(_ str: String) -> Bool {
        var addr = in_addr()
        return str.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }

    // MARK: - Discovery

    static func discoverCandidates(
        pinnedIP: String?,
        customIPs: [String],
        activeBrowserIPs: [String] = [],
        favoriteIPs: [String] = []
    ) async -> ([EdgeCandidate], [String]) {
        struct Hit: Sendable {
            let source: String
            let ips: [String]
            let isCurrent: Bool
        }

        let hits: [Hit] = await withTaskGroup(of: Hit?.self) { group in
            // 1. System DNS
            group.addTask {
                let ips = querySystemDNS(host: SkyCurrentConfig.targetHost)
                return ips.isEmpty ? nil : Hit(source: "System DNS", ips: ips, isCurrent: true)
            }

            // 2. Public DNS resolvers over UDP
            for resolver in ResolverCatalog.publicResolvers {
                group.addTask {
                    let ips = await queryUDPDNS(serverIP: resolver.ip, host: SkyCurrentConfig.targetHost)
                    return ips.isEmpty ? nil : Hit(source: resolver.label, ips: ips, isCurrent: false)
                }
            }

            // 3. Google DoH ECS fallback
            for region in ResolverCatalog.dohRegions {
                group.addTask {
                    let ips = await queryGoogleDoH(host: SkyCurrentConfig.targetHost, subnet: region.subnet)
                    return ips.isEmpty ? nil : Hit(source: region.label, ips: ips, isCurrent: false)
                }
            }

            var collected: [Hit] = []
            for await hit in group {
                if let hit { collected.append(hit) }
            }
            return collected
        }

        var sourcesByIP: [String: [String]] = [:]
        var currentSet: Set<String> = []

        func addSource(_ ip: String, _ source: String) {
            var arr = sourcesByIP[ip, default: []]
            if !arr.contains(source) {
                arr.append(source)
                sourcesByIP[ip] = arr
            }
        }

        for hit in hits {
            for ip in hit.ips where isValidIPv4(ip) {
                addSource(ip, hit.source)
                if hit.isCurrent {
                    currentSet.insert(ip)
                }
            }
        }

        if let pinnedIP, isValidIPv4(pinnedIP) {
            addSource(pinnedIP, "Hosts Pin")
        }

        for cip in customIPs {
            let trimmed = cip.trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidIPv4(trimmed) {
                addSource(trimmed, "Custom")
            }
        }

        for bip in activeBrowserIPs {
            let trimmed = bip.trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidIPv4(trimmed), sourcesByIP[trimmed] == nil {
                addSource(trimmed, "Active Browser")
            }
        }

        for fip in favoriteIPs {
            let trimmed = fip.trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidIPv4(trimmed), sourcesByIP[trimmed] == nil {
                addSource(trimmed, "Favorite")
            }
        }

        let candidates: [EdgeCandidate] = sourcesByIP.map { ip, rawSources in
            EdgeCandidate(
                ip: ip,
                sources: sortSources(rawSources),
                isCurrent: currentSet.contains(ip),
                isPinned: ip == pinnedIP
            )
        }.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.ip < rhs.ip
        }

        return (candidates, Array(currentSet).sorted())
    }

    private static func sortSources(_ list: [String]) -> [String] {
        func priority(_ s: String) -> Int {
            switch s {
            case "System DNS": return 0
            case "Hosts Pin": return 1
            case "Active Browser": return 2
            case "Favorite": return 3
            case "Custom": return 4
            default: return s.hasPrefix("DoH ") ? 5 : 4
            }
        }
        return list.sorted { a, b in
            let pa = priority(a), pb = priority(b)
            return pa != pb ? pa < pb : a < b
        }
    }

    // MARK: - System DNS (POSIX getaddrinfo)

    static func querySystemDNS(host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM

        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            return []
        }
        defer { freeaddrinfo(first) }

        var ips: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let sa = info.pointee.ai_addr {
                var sin = sockaddr_in()
                memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let utf8 = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                    let ip = String(decoding: utf8, as: UTF8.self)
                    if !ips.contains(ip) { ips.append(ip) }
                }
            }
            cursor = info.pointee.ai_next
        }
        return ips
    }

    // MARK: - Minimal RFC 1035 UDP DNS A-Record Query via NWConnection

    static func queryUDPDNS(serverIP: String, host: String) async -> [String] {
        guard let ipv4 = IPv4Address(serverIP) else { return [] }
        let queryPacket = buildDNSQuery(host: host)
        let conn = NWConnection(host: .ipv4(ipv4), port: 53, using: .udp)

        return await withCheckedContinuation { continuation in
            let gate = OneShotGate()
            let queue = DispatchQueue(label: "skycurrent.dns.\(serverIP)")

            let finish: @Sendable ([String]) -> Void = { ips in
                guard gate.claim() else { return }
                conn.cancel()
                continuation.resume(returning: ips)
            }

            queue.asyncAfter(deadline: .now() + .milliseconds(2200)) {
                finish([])
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: queryPacket, completion: .contentProcessed { sendErr in
                        if sendErr != nil {
                            finish([])
                            return
                        }
                        conn.receiveMessage { data, _, _, _ in
                            guard let data else {
                                finish([])
                                return
                            }
                            finish(parseDNSARecords(from: data))
                        }
                    })
                case .failed, .cancelled:
                    finish([])
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private static func buildDNSQuery(host: String) -> Data {
        var packet = Data()
        let txID = UInt16.random(in: 1...UInt16.max)
        packet.append(UInt8(txID >> 8))
        packet.append(UInt8(txID & 0xFF))
        // Flags: standard query, recursion desired (0x0100)
        packet.append(contentsOf: [0x01, 0x00])
        // QDCOUNT=1, ANCOUNT=0, NSCOUNT=0, ARCOUNT=0
        packet.append(contentsOf: [0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])

        for label in host.split(separator: ".") {
            let bytes = Array(label.utf8)
            packet.append(UInt8(bytes.count))
            packet.append(contentsOf: bytes)
        }
        packet.append(0x00) // Root label
        // QTYPE = A (1), QCLASS = IN (1)
        packet.append(contentsOf: [0x00, 0x01, 0x00, 0x01])
        return packet
    }

    private static func parseDNSARecords(from data: Data) -> [String] {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return [] }
        let qdCount = Int(bytes[4]) << 8 | Int(bytes[5])
        let anCount = Int(bytes[6]) << 8 | Int(bytes[7])

        var offset = 12
        func skipName(_ idx: inout Int) -> Bool {
            var jumps = 0
            while idx < bytes.count && jumps < 16 {
                let len = bytes[idx]
                if len == 0 {
                    idx += 1
                    return true
                }
                if (len & 0xC0) == 0xC0 {
                    guard idx + 1 < bytes.count else { return false }
                    idx += 2
                    return true
                }
                idx += 1 + Int(len)
                jumps += 1
            }
            return false
        }

        for _ in 0..<qdCount {
            guard skipName(&offset), offset + 4 <= bytes.count else { return [] }
            offset += 4
        }

        var ips: [String] = []
        for _ in 0..<anCount {
            guard skipName(&offset), offset + 10 <= bytes.count else { break }
            let rtype = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            let rdLength = Int(bytes[offset + 8]) << 8 | Int(bytes[offset + 9])
            offset += 10
            guard offset + rdLength <= bytes.count else { break }
            if rtype == 1 && rdLength == 4 {
                let ip = "\(bytes[offset]).\(bytes[offset + 1]).\(bytes[offset + 2]).\(bytes[offset + 3])"
                if !ips.contains(ip) { ips.append(ip) }
            }
            offset += rdLength
        }
        return ips
    }

    // MARK: - Google DoH ECS Fallback

    private struct DoHResponse: Decodable {
        struct Answer: Decodable {
            let type: Int
            let data: String
        }
        let Answer: [Answer]?
    }

    static func queryGoogleDoH(host: String, subnet: String) async -> [String] {
        var comps = URLComponents(string: "https://dns.google/resolve")!
        comps.queryItems = [
            URLQueryItem(name: "name", value: host),
            URLQueryItem(name: "type", value: "A"),
            URLQueryItem(name: "edns_client_subnet", value: subnet),
        ]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(DoHResponse.self, from: data)
            return (decoded.Answer ?? []).compactMap { ans in
                ans.type == 1 && isValidIPv4(ans.data) ? ans.data : nil
            }
        } catch {
            return []
        }
    }

    // MARK: - AWS Tokyo Baseline Probe

    static func probeAWSBaseline() async -> BaselineResult {
        do {
            let session = try await WarmTLSConnection.connect(
                host: .name(SkyCurrentConfig.baselineHost, nil),
                sniHost: SkyCurrentConfig.baselineHost,
                timeoutSeconds: 6
            )
            defer { session.close() }

            // 1 warm-up + 3 warm requests
            _ = try await session.request(path: "/", hostHeader: SkyCurrentConfig.baselineHost)
            var samples: [Double] = []
            for _ in 0..<3 {
                let (ttfb, _) = try await session.request(path: "/", hostHeader: SkyCurrentConfig.baselineHost)
                samples.append(ttfb)
            }

            let median = round1(medianValue(samples))
            let tcpMs = round1(session.tcpHandshakeMs > 0 ? session.tcpHandshakeMs : median)
            return BaselineResult(
                host: SkyCurrentConfig.baselineHost,
                tcpMs: tcpMs,
                ttfbMs: median,
                error: nil
            )
        } catch {
            return BaselineResult(
                host: SkyCurrentConfig.baselineHost,
                tcpMs: 0,
                ttfbMs: 0,
                error: error.localizedDescription
            )
        }
    }

    // MARK: - Akamai Edge IP Probe (Direct IP + TLS SNI + Keep-Alive)

    static func probeEdgeIP(
        candidate: EdgeCandidate,
        baselineMs: Double,
        warmCount: Int = 3
    ) async -> ProbeResult {
        guard let ipv4 = IPv4Address(candidate.ip) else {
            return errorResult(for: candidate, message: "Invalid IPv4 address")
        }

        do {
            let session = try await WarmTLSConnection.connect(
                host: .ipv4(ipv4),
                sniHost: SkyCurrentConfig.targetHost,
                timeoutSeconds: 6
            )
            defer { session.close() }

            let nonceBase = Int64(Date().timeIntervalSince1970 * 1_000_000)

            // Warm-up request (establishes origin pool & verifies headers)
            let (_, warmHead) = try await session.request(
                path: "\(SkyCurrentConfig.probePathPrefix)\(nonceBase)",
                hostHeader: SkyCurrentConfig.targetHost
            )

            let serverHdr = (warmHead.headers["server"] ?? "").lowercased()
            let cacheHdr = (warmHead.headers["cache-control"] ?? "").lowercased()
            let akamaiGrn = warmHead.headers["akamai-grn"] ?? ""
            let originVerified = serverHdr.contains("nginx") &&
                (cacheHdr.contains("no-store") || cacheHdr.contains("no-cache"))

            var samples: [Double] = []
            for i in 1...max(1, warmCount) {
                let (ttfbMs, _) = try await session.request(
                    path: "\(SkyCurrentConfig.probePathPrefix)\(nonceBase + Int64(i))",
                    hostHeader: SkyCurrentConfig.targetHost
                )
                samples.append(round1(ttfbMs))
            }

            let sorted = samples.sorted()
            let median = round1(medianValue(sorted))
            let minVal = round1(sorted.first ?? 0)
            let maxVal = round1(sorted.last ?? 0)
            let jitter = round1(maxVal - minVal)
            let delta = baselineMs > 0 ? round1(median - baselineMs) : 0

            return ProbeResult(
                ip: candidate.ip,
                sources: candidate.sources,
                isCurrent: candidate.isCurrent,
                isPinned: candidate.isPinned,
                edgePingMs: round1(session.tcpHandshakeMs),
                tlsMs: round1(session.tlsHandshakeMs),
                originTtfbMs: median,
                minTtfbMs: minVal,
                maxTtfbMs: maxVal,
                jitterMs: jitter,
                deltaVsBaselineMs: delta,
                originVerified: originVerified,
                statusCode: warmHead.statusCode,
                akamaiGrn: akamaiGrn,
                samples: samples,
                error: nil
            )
        } catch {
            return errorResult(for: candidate, message: error.localizedDescription)
        }
    }

    private static func errorResult(for candidate: EdgeCandidate, message: String) -> ProbeResult {
        ProbeResult(
            ip: candidate.ip,
            sources: candidate.sources,
            isCurrent: candidate.isCurrent,
            isPinned: candidate.isPinned,
            edgePingMs: 0,
            tlsMs: 0,
            originTtfbMs: 0,
            minTtfbMs: 0,
            maxTtfbMs: 0,
            jitterMs: 0,
            deltaVsBaselineMs: 0,
            originVerified: false,
            statusCode: 0,
            akamaiGrn: "",
            samples: [],
            error: message
        )
    }

    // MARK: - Persistent Live Monitor Stream

    static func liveMonitorStream(ip: String, interval: Duration = .milliseconds(1500)) -> AsyncStream<LiveSample> {
        AsyncStream { continuation in
            let task = Task {
                guard let ipv4 = IPv4Address(ip) else {
                    continuation.finish()
                    return
                }

                var session: WarmTLSConnection?
                var seq = 0

                defer {
                    session?.close()
                    continuation.finish()
                }

                while !Task.isCancelled {
                    do {
                        if session == nil {
                            let s = try await WarmTLSConnection.connect(
                                host: .ipv4(ipv4),
                                sniHost: SkyCurrentConfig.targetHost,
                                timeoutSeconds: 6
                            )
                            // Silent warm-up probe so subsequent ticks are steady-state
                            let warmupNonce = Int64(Date().timeIntervalSince1970 * 1_000_000)
                            _ = try await s.request(
                                path: "\(SkyCurrentConfig.probePathPrefix)\(warmupNonce)",
                                hostHeader: SkyCurrentConfig.targetHost
                            )
                            session = s
                        }

                        guard let active = session else { break }
                        seq += 1
                        let nonce = Int64(Date().timeIntervalSince1970 * 1_000_000) + Int64(seq)
                        let (ttfb, _) = try await active.request(
                            path: "\(SkyCurrentConfig.probePathPrefix)\(nonce)",
                            hostHeader: SkyCurrentConfig.targetHost
                        )

                        continuation.yield(LiveSample(
                            id: seq,
                            ip: ip,
                            ttfbMs: round1(ttfb),
                            edgePingMs: round1(active.tcpHandshakeMs),
                            timestamp: Date(),
                            error: nil
                        ))
                    } catch {
                        if Task.isCancelled { break }
                        session?.close()
                        session = nil
                        seq += 1
                        continuation.yield(LiveSample(
                            id: seq,
                            ip: ip,
                            ttfbMs: 0,
                            edgePingMs: 0,
                            timestamp: Date(),
                            error: error.localizedDescription
                        ))
                    }

                    try? await Task.sleep(for: interval)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - PoP Geolocation (Batch HTTPS via GeoJS)

    static func lookupLocations(ips: [String]) async -> [String: String] {
        let valid = Array(Set(ips.filter { isValidIPv4($0) })).sorted()
        guard !valid.isEmpty else { return [:] }

        let joined = valid.joined(separator: ",")
        guard let url = URL(string: "https://get.geojs.io/v1/ip/geo.json?ip=\(joined)") else {
            return [:]
        }

        struct GeoEntry: Decodable {
            let ip: String?
            let city: String?
            let region: String?
            let country_code: String?
            let country: String?
        }

        var req = URLRequest(url: url, timeoutInterval: 4.5)
        req.setValue("SkyCurrent/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return [:] }

            let entries: [GeoEntry]
            if let list = try? JSONDecoder().decode([GeoEntry].self, from: data) {
                entries = list
            } else if let single = try? JSONDecoder().decode(GeoEntry.self, from: data) {
                entries = [single]
            } else {
                return [:]
            }

            var out: [String: String] = [:]
            for e in entries {
                guard let ip = e.ip, !ip.isEmpty else { continue }
                let city = (e.city ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let region = (e.region ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let cc = (e.country_code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let country = (e.country ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                let label: String
                if !city.isEmpty && !cc.isEmpty {
                    label = "\(city), \(cc)"
                } else if !region.isEmpty && !cc.isEmpty {
                    label = "\(region), \(cc)"
                } else if !city.isEmpty {
                    label = city
                } else if !country.isEmpty {
                    label = country
                } else {
                    label = ""
                }
                if !label.isEmpty {
                    out[ip] = label
                }
            }
            return out
        } catch {
            return [:]
        }
    }

    // MARK: - Math Helpers

    static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    static func medianValue(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }
}

// MARK: - Thread-safe One-Shot Continuation Gate

// Protected internally by `lock`; mutable `claimed` state is only accessed while holding `lock`.
// swiftlint:disable:next unchecked_concurrency
private final class OneShotGate: @unchecked Sendable {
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
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = OneShotGate()

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                if gate.claim() {
                    conn.cancel()
                    continuation.resume(throwing: ProbeError.timeout)
                }
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.claim() {
                        continuation.resume()
                    }
                case .failed(let err):
                    if gate.claim() {
                        conn.cancel()
                        continuation.resume(throwing: ProbeError.connectionFailed(err.localizedDescription))
                    }
                case .waiting(let err):
                    if case .posix(let code) = err, code == .ECONNREFUSED || code == .ENETUNREACH {
                        if gate.claim() {
                            conn.cancel()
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
            conn.start(queue: queue)
        }

        let fallbackTotalMs = elapsedMs(since: start)

        // Extract Apple kernel TCP & TLS handshake durations from EstablishmentReport
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = OneShotGate()
            queue.asyncAfter(deadline: .now() + .milliseconds(400)) {
                if gate.claim() { continuation.resume() }
            }
            conn.requestEstablishmentReport(queue: queue) { report in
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

        return wrapper
    }

    func request(path: String, hostHeader: String) async throws -> (Double, HTTPResponseHead) {
        let reqText =
            "GET \(path) HTTP/1.1\r\n" +
            "Host: \(hostHeader)\r\n" +
            "User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15\r\n" +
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
                let chunk = try await receiveChunk(timeoutSeconds: 5)
                buffer.append(chunk)
            }
            if length > 0 {
                buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: length))
            }
            return
        }

        if head.isChunked {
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
                    // Consume trailing CRLF (or trailers ending in CRLF)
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
                        if let r = buffer.range(of: trailerEnd) {
                            buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                        }
                    }
                    break
                }

                let needed = chunkSize + 2
                while buffer.count < needed {
                    buffer.append(try await receiveChunk(timeoutSeconds: 5))
                }
                buffer.removeFirst(needed)
            }
        }
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let dur = ContinuousClock.now - start
        let comps = dur.components
        return Double(comps.seconds) * 1000.0 + Double(comps.attoseconds) / 1e15
    }
}
