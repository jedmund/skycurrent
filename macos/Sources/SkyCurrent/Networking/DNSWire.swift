import Darwin
import Foundation
import Network

extension ProbeEngine {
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
                    if let ip = String(bytes: utf8, encoding: .utf8), !ips.contains(ip) {
                        ips.append(ip)
                    }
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

    static func buildDNSQuery(host: String) -> Data {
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

    static func parseDNSARecords(from data: Data) -> [String] {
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

        let answers: [Answer]?

        enum CodingKeys: String, CodingKey {
            case answers = "Answer"
        }
    }

    static func queryGoogleDoH(host: String, subnet: String) async -> [String] {
        guard var comps = URLComponents(string: "https://dns.google/resolve") else { return [] }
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
            return (decoded.answers ?? []).compactMap { ans in
                ans.type == 1 && isValidIPv4(ans.data) ? ans.data : nil
            }
        } catch {
            return []
        }
    }
}
