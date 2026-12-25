import AppKit
import Foundation

enum SkyCurrentConfig {
    static let targetHost = "game.granbluefantasy.jp"
    static let baselineHost = "dynamodb.ap-northeast-1.amazonaws.com"
    static let probePathPrefix = "/r?t="
    /// Scans and re-tests take the same number of samples so their results compare fairly.
    static let sampleCount = 5
    static let hostsMarkerStart = "# SkyCurrent start"
    static let hostsMarkerEnd = "# SkyCurrent end"
}

enum AppDisplayMode: String, CaseIterable, Identifiable {
    case menuBarOnly
    case dockAndMenuBar
    case dockOnly

    static let userDefaultsKey = "appDisplayMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .menuBarOnly: return "Menu bar only"
        case .dockAndMenuBar: return "Dock and menu bar"
        case .dockOnly: return "Dock only"
        }
    }

    var showsMenuBar: Bool {
        self != .dockOnly
    }

    var showsDockIcon: Bool {
        self != .menuBarOnly
    }

    var activationPolicy: NSApplication.ActivationPolicy {
        showsDockIcon ? .regular : .accessory
    }

    static func loadSaved() -> AppDisplayMode {
        guard let raw = UserDefaults.standard.string(forKey: userDefaultsKey),
              let mode = AppDisplayMode(rawValue: raw) else {
            return .dockAndMenuBar
        }
        return mode
    }
}

enum AutoRefreshInterval: Int, CaseIterable, Identifiable {
    case off = 0
    case oneMinute = 60
    case twoMinutes = 120
    case fiveMinutes = 300
    case tenMinutes = 600
    case fifteenMinutes = 900
    case thirtyMinutes = 1800

    static let userDefaultsKey = "autoRefreshIntervalSeconds"

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .oneMinute: return "Every 1 minute"
        case .twoMinutes: return "Every 2 minutes"
        case .fiveMinutes: return "Every 5 minutes"
        case .tenMinutes: return "Every 10 minutes"
        case .fifteenMinutes: return "Every 15 minutes"
        case .thirtyMinutes: return "Every 30 minutes"
        }
    }

    static func loadSaved() -> AutoRefreshInterval {
        let saved = UserDefaults.standard.integer(forKey: userDefaultsKey)
        return AutoRefreshInterval(rawValue: saved) ?? .off
    }
}

struct ResolverMeta: Sendable {
    let address: String
    let dohFriendly: Bool
}

enum ResolverCatalog {
    static let publicResolvers: [(label: String, ip: String)] = [
        ("Cloudflare", "1.1.1.1"),
        ("Google DNS", "8.8.8.8"),
        ("Quad9", "9.9.9.9"),
        ("OpenDNS", "208.67.222.222"),
        ("Level3", "4.2.2.1"),
        ("AdGuard", "94.140.14.14"),
        ("ControlD", "76.76.2.0"),
        ("Quad101", "101.101.101.101"),
        ("CleanBrowsing", "185.228.168.9"),
        ("Verisign", "64.6.64.6"),
    ]

    static let dohRegions: [(label: String, subnet: String)] = [
        ("DoH Tokyo", "133.242.0.0/24"),
        ("DoH US West", "54.244.0.0/24"),
        ("DoH Europe", "18.130.0.0/24"),
    ]

    static let metadata: [String: ResolverMeta] = [
        "Google DNS": ResolverMeta(address: "8.8.8.8", dohFriendly: true),
        "Cloudflare": ResolverMeta(address: "1.1.1.1", dohFriendly: true),
        "Quad9": ResolverMeta(address: "9.9.9.9", dohFriendly: true),
        "OpenDNS": ResolverMeta(address: "208.67.222.222", dohFriendly: true),
        "Level3": ResolverMeta(address: "4.2.2.1", dohFriendly: false),
        "AdGuard": ResolverMeta(address: "94.140.14.14", dohFriendly: true),
        "ControlD": ResolverMeta(address: "76.76.2.0", dohFriendly: true),
        "Quad101": ResolverMeta(address: "101.101.101.101", dohFriendly: false),
        "CleanBrowsing": ResolverMeta(address: "185.228.168.9", dohFriendly: true),
        "Verisign": ResolverMeta(address: "64.6.64.6", dohFriendly: false),
    ]
}

struct EdgeCandidate: Sendable, Hashable {
    let ip: String
    let sources: [String]
    let isCurrent: Bool
    let isPinned: Bool
}

struct BaselineResult: Sendable, Equatable {
    let host: String
    let tcpMs: Double
    let ttfbMs: Double
    let error: String?
}

struct ProbeResult: Identifiable, Sendable, Equatable {
    var id: String { ip }
    let ip: String
    let sources: [String]
    let isCurrent: Bool
    var isPinned: Bool
    var isFavorite: Bool = false
    var location: String = ""
    let edgePingMs: Double
    let tlsMs: Double
    let originTtfbMs: Double
    let minTtfbMs: Double
    let maxTtfbMs: Double
    let jitterMs: Double
    let deltaVsBaselineMs: Double
    let originVerified: Bool
    let statusCode: Int
    let akamaiGrn: String
    let samples: [Double]
    let error: String?

    var subnetPrefix: String {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return ip }
        return "\(parts[0]).\(parts[1]).\(parts[2])"
    }

    var primaryResolverLabel: String {
        let filtered = sources.filter { !$0.hasPrefix("DoH ") }
        let list = filtered.isEmpty ? sources : filtered
        guard !list.isEmpty else { return "—" }
        if list.count == 1 { return list[0] }
        let two = "\(list[0]), \(list[1])"
        if list.count == 2 && two.count <= 18 { return two }
        return "\(list[0]) +\(list.count - 1)"
    }

    var sortFavoriteKey: Int {
        isFavorite ? 0 : 1
    }

    var sortOriginKey: Double {
        error == nil && originTtfbMs > 0 ? originTtfbMs : 999_999
    }

    var sortEdgeKey: Double {
        error == nil && edgePingMs > 0 ? edgePingMs : 999_999
    }

    var sortDeltaKey: Double {
        // Every row is shown against the same Tokyo time, so this is the same order as origin TTFB.
        sortOriginKey
    }
}

extension [ProbeResult] {
    /// Adds or replaces a node's result, including with a failure. For scans, so a node that went down shows it.
    mutating func replace(_ result: ProbeResult) {
        if let idx = firstIndex(where: { $0.ip == result.ip }) {
            self[idx] = result
        } else {
            append(result)
        }
    }

    /// Adds or replaces a node's result. A failed re-test doesn't replace an earlier good one.
    mutating func merge(_ result: ProbeResult) {
        guard let idx = firstIndex(where: { $0.ip == result.ip }) else {
            append(result)
            return
        }
        if result.error == nil || self[idx].error != nil {
            self[idx] = result
        }
    }
}

struct LiveSample: Identifiable, Sendable {
    let id: Int
    let ip: String
    let ttfbMs: Double
    let edgePingMs: Double
    let timestamp: Date
    let error: String?
}

struct BrowserApp: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let appURL: URL
    let icon: NSImage
    let menuIcon: NSImage

    static func == (lhs: BrowserApp, rhs: BrowserApp) -> Bool {
        lhs.id == rhs.id && lhs.appURL == rhs.appURL
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(appURL)
    }
}

struct ActiveBrowserRoute: Identifiable, Equatable {
    var id: String { browser.id }
    let browser: BrowserApp
    let ip: String
    let launchedAt: Date
}

struct RouteHealthAlert: Equatable {
    enum Severity: Equatable {
        case warning
        case critical
    }

    let ip: String
    let severity: Severity
    let pillText: String
    let message: String
    let isHostsPin: Bool
}

enum BottomPillMode: Equatable {
    case automatic
    case browser(String)
    case hostsPin
    case systemDNS
}
