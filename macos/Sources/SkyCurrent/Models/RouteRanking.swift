import Foundation

enum RouteRanking {
    struct Options: Sendable {
        let sortFavoritesFirst: Bool
        let hideSimilar: Bool
        let pinnedIP: String?
        let activeBrowserIPs: Set<String>
    }

    static func visibleResults(
        from results: [ProbeResult],
        sortOrder: [KeyPathComparator<ProbeResult>],
        options: Options
    ) -> [ProbeResult] {
        var effectiveOrder = sortOrder
        effectiveOrder.append(KeyPathComparator(\ProbeResult.sortOriginKey, order: .forward))

        let sorted: [ProbeResult]
        if options.sortFavoritesFirst {
            let favs = results.filter(\.isFavorite).sorted(using: effectiveOrder)
            let rest = results.filter { !$0.isFavorite }.sorted(using: effectiveOrder)
            sorted = favs + rest
        } else {
            sorted = results.sorted(using: effectiveOrder)
        }

        guard options.hideSimilar else { return sorted }

        // Keep the fastest node per /24 whatever the sort order, plus any the user is using or tracking.
        var fastest: [String: ProbeResult] = [:]
        for item in results {
            if let kept = fastest[item.subnetPrefix], kept.sortOriginKey <= item.sortOriginKey { continue }
            fastest[item.subnetPrefix] = item
        }
        return sorted.filter { item in
            fastest[item.subnetPrefix]?.ip == item.ip
                || item.ip == options.pinnedIP
                || item.isFavorite
                || item.isCurrent
                || options.activeBrowserIPs.contains(item.ip)
        }
    }
}

enum RouteHealthEvaluator {
    struct WatchedRoute: Sendable {
        let name: String
        let ip: String
    }

    static let slowerThresholdMs = 35.0

    static func isSlower(_ fresh: ProbeResult, than previous: ProbeResult?) -> Bool {
        guard let previous, previous.error == nil, previous.originTtfbMs > 0, fresh.error == nil else { return false }
        return fresh.originTtfbMs - previous.originTtfbMs >= slowerThresholdMs
    }

    /// Tests a node, and tests it again if it looks slower, so one slow moment doesn't raise a warning.
    @MainActor
    static func confirmedTest(
        against previous: ProbeResult?,
        retryAfter: Duration = .seconds(5),
        test: () async -> ProbeResult
    ) async -> ProbeResult {
        let first = await test()
        guard isSlower(first, than: previous) else { return first }
        try? await Task.sleep(for: retryAfter)
        return await test()
    }

    static func evaluate(
        results: [ProbeResult],
        pinnedIP: String?,
        pinnedAgeLabel: String?,
        activeRoutes: [WatchedRoute]
    ) -> RouteHealthAlert? {
        let best = results
            .filter { $0.error == nil && $0.originTtfbMs > 0 }
            .min(by: { $0.originTtfbMs < $1.originTtfbMs })

        if let pinned = pinnedIP, let pinnedRes = results.first(where: { $0.ip == pinned }) {
            if pinnedRes.error != nil {
                return RouteHealthAlert(
                    ip: pinned,
                    severity: .critical,
                    pillText: "Unreachable",
                    message: "Pinned hosts IP \(pinned) is unreachable — unpin or switch node",
                    isHostsPin: true
                )
            }
            if let best, best.ip != pinned, (pinnedRes.originTtfbMs - best.originTtfbMs) >= 45 {
                let ageNote = pinnedAgeLabel.map { " (\($0.lowercased()))" } ?? ""
                let diff = pinnedRes.originTtfbMs - best.originTtfbMs
                return RouteHealthAlert(
                    ip: pinned,
                    severity: .warning,
                    pillText: String(format: "%.0f ms slower than best", diff),
                    message: String(format: "Pinned %@%@ is %.0f ms slower than %@", pinned, ageNote, diff, best.ip),
                    isHostsPin: true
                )
            }
        }

        for route in activeRoutes {
            guard let res = results.first(where: { $0.ip == route.ip }) else { continue }
            if res.error != nil {
                return RouteHealthAlert(
                    ip: route.ip,
                    severity: .critical,
                    pillText: "Unreachable",
                    message: "\(route.name)'s node (\(route.ip)) stopped responding",
                    isHostsPin: false
                )
            }
            if let best, best.ip != route.ip, (res.originTtfbMs - best.originTtfbMs) >= 45 {
                let diff = res.originTtfbMs - best.originTtfbMs
                return RouteHealthAlert(
                    ip: route.ip,
                    severity: .warning,
                    pillText: String(format: "%.0f ms slower than best", diff),
                    message: String(format: "%@ (%@) is %.0f ms slower than %@", route.name, route.ip, diff, best.ip),
                    isHostsPin: false
                )
            }
        }

        return nil
    }
}
