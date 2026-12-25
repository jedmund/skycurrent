import Darwin
import Foundation
import Network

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
        warmCount: Int = SkyCurrentConfig.sampleCount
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

    // MARK: - Node Geolocation (Batch HTTPS via GeoJS)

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
            let countryCode: String?
            let country: String?

            enum CodingKeys: String, CodingKey {
                case ip, city, region, country
                case countryCode = "country_code"
            }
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
                let cc = (e.countryCode ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
