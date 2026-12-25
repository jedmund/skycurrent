import Foundation
import Testing
@testable import SkyCurrent

@Suite("SkyCurrent Native macOS Engine")
struct SkyCurrentTests {
    private func sampleResult(
        ip: String,
        originMs: Double,
        edgeMs: Double = 10,
        isCurrent: Bool = false,
        isPinned: Bool = false,
        isFavorite: Bool = false,
        error: String? = nil
    ) -> ProbeResult {
        ProbeResult(
            ip: ip,
            sources: ["Quad9"],
            isCurrent: isCurrent,
            isPinned: isPinned,
            isFavorite: isFavorite,
            edgePingMs: edgeMs,
            tlsMs: 12,
            originTtfbMs: originMs,
            minTtfbMs: originMs,
            maxTtfbMs: originMs,
            jitterMs: 0,
            deltaVsBaselineMs: originMs - 105,
            originVerified: error == nil,
            statusCode: error == nil ? 200 : 0,
            akamaiGrn: "",
            samples: error == nil ? [originMs] : [],
            error: error
        )
    }

    @Test("Hosts file pin, replace, and remove preserves Unix line endings")
    func hostsBlockRoundTrip() {
        let initial = "127.0.0.1 localhost\n::1 localhost\n"
        let pinned = SystemIntegration.buildUpdatedHostsContent(existing: initial, newIP: "23.214.22.228")
        #expect(pinned.contains("# SkyCurrent start\n23.214.22.228 game.granbluefantasy.jp\n# SkyCurrent end\n"))

        let replaced = SystemIntegration.buildUpdatedHostsContent(existing: pinned, newIP: "23.46.216.197")
        #expect(!replaced.contains("23.214.22.228"))
        #expect(replaced.contains("23.46.216.197 game.granbluefantasy.jp"))

        let removed = SystemIntegration.buildUpdatedHostsContent(existing: replaced, newIP: nil)
        #expect(removed == initial)
    }

    @Test("IPv4 validation accepts valid addresses and rejects garbage")
    func ipv4Validation() {
        #expect(ProbeEngine.isValidIPv4("23.214.22.228"))
        #expect(ProbeEngine.isValidIPv4("1.1.1.1"))
        #expect(!ProbeEngine.isValidIPv4("999.1.1.1"))
        #expect(!ProbeEngine.isValidIPv4("game.granbluefantasy.jp"))
        #expect(!ProbeEngine.isValidIPv4(""))
    }

    @Test("Sorting favorites first and hiding similar nodes preserve pinned, favorite, and active IPs")
    func rankingFavoritesAndSimilarNodes() {
        let rows = [
            sampleResult(ip: "23.10.1.1", originMs: 115),
            sampleResult(ip: "23.10.1.2", originMs: 145, isFavorite: true),
            sampleResult(ip: "23.10.1.3", originMs: 160),
            sampleResult(ip: "23.10.1.4", originMs: 170),
            sampleResult(ip: "23.10.2.1", originMs: 120, isPinned: true),
        ]

        let favFirst = RouteRanking.visibleResults(
            from: rows,
            sortOrder: [KeyPathComparator(\ProbeResult.sortOriginKey, order: .forward)],
            options: RouteRanking.Options(
                sortFavoritesFirst: true,
                hideSimilar: false,
                pinnedIP: "23.10.2.1",
                activeBrowserIPs: ["23.10.1.4"]
            )
        )
        #expect(favFirst.first?.ip == "23.10.1.2")
        #expect(favFirst[1].ip == "23.10.1.1")

        let withoutSimilar = RouteRanking.visibleResults(
            from: rows,
            sortOrder: [KeyPathComparator(\ProbeResult.sortOriginKey, order: .forward)],
            options: RouteRanking.Options(
                sortFavoritesFirst: false,
                hideSimilar: true,
                pinnedIP: "23.10.2.1",
                activeBrowserIPs: ["23.10.1.4"]
            )
        )
        let keptIPs = Set(withoutSimilar.map(\.ip))
        #expect(keptIPs == Set(["23.10.1.1", "23.10.1.2", "23.10.1.4", "23.10.2.1"]))
        #expect(!keptIPs.contains("23.10.1.3"))

        let slowestFirst = RouteRanking.visibleResults(
            from: rows,
            sortOrder: [KeyPathComparator(\ProbeResult.sortOriginKey, order: .reverse)],
            options: RouteRanking.Options(
                sortFavoritesFirst: false,
                hideSimilar: true,
                pinnedIP: nil,
                activeBrowserIPs: []
            )
        )
        #expect(slowestFirst.map(\.ip) == ["23.10.1.2", "23.10.2.1", "23.10.1.1"])
    }

    @Test("Route health evaluator detects unreachable pins, degraded routes, and healthy routes")
    func routeHealthEvaluation() {
        let rows = [
            sampleResult(ip: "23.1.1.1", originMs: 118),
            sampleResult(ip: "23.1.1.2", originMs: 170),
            sampleResult(ip: "23.1.1.3", originMs: 132),
            sampleResult(ip: "23.1.1.4", originMs: 0, error: "Timed out"),
        ]

        let criticalPin = RouteHealthEvaluator.evaluate(
            results: rows,
            pinnedIP: "23.1.1.4",
            pinnedAgeLabel: "Pinned 2h ago",
            activeRoutes: []
        )
        #expect(criticalPin?.severity == .critical)
        #expect(criticalPin?.isHostsPin == true)

        let degradedBrowser = RouteHealthEvaluator.evaluate(
            results: rows,
            pinnedIP: nil,
            pinnedAgeLabel: nil,
            activeRoutes: [RouteHealthEvaluator.WatchedRoute(name: "Vivaldi", ip: "23.1.1.2")]
        )
        #expect(degradedBrowser?.severity == .warning)
        #expect(degradedBrowser?.isHostsPin == false)

        let healthy = RouteHealthEvaluator.evaluate(
            results: rows,
            pinnedIP: nil,
            pinnedAgeLabel: nil,
            activeRoutes: [RouteHealthEvaluator.WatchedRoute(name: "Vivaldi", ip: "23.1.1.3")]
        )
        #expect(healthy == nil)
    }

    @Test("A failed re-test keeps the last good result")
    func mergeKeepsGoodResult() {
        var results = [sampleResult(ip: "23.10.1.1", originMs: 115)]

        results.merge(sampleResult(ip: "23.10.1.1", originMs: 0, error: "Timed out"))
        #expect(results.map(\.originTtfbMs) == [115])

        results.merge(sampleResult(ip: "23.10.1.1", originMs: 121))
        results.merge(sampleResult(ip: "23.10.1.2", originMs: 0, error: "Timed out"))
        #expect(results.map(\.originTtfbMs) == [121, 0])

        results.merge(sampleResult(ip: "23.10.1.2", originMs: 130))
        #expect(results.map(\.originTtfbMs) == [121, 130])
    }

    @Test("A scan shows a node that went down")
    func replaceShowsFailure() {
        var results = [sampleResult(ip: "23.10.1.1", originMs: 115)]
        results.replace(sampleResult(ip: "23.10.1.1", originMs: 0, error: "Timed out"))
        results.replace(sampleResult(ip: "23.10.1.2", originMs: 130))
        #expect(results.map(\.error) == ["Timed out", nil])
    }

    @MainActor
    @Test("A slower warning needs a second test to agree", arguments: [
        ([120.0], 120.0, false), // normal, tested once
        ([160.0, 122.0], 122.0, false), // one slow moment
        ([160.0, 158.0], 158.0, true) // still slow
    ])
    func slowerNeedsConfirmation(times: [Double], final: Double, warns: Bool) async {
        let previous = sampleResult(ip: "23.10.1.1", originMs: 115)
        var remaining = times
        let result = await RouteHealthEvaluator.confirmedTest(against: previous, retryAfter: .zero) {
            sampleResult(ip: "23.10.1.1", originMs: remaining.removeFirst())
        }
        #expect(remaining.isEmpty)
        #expect(result.originTtfbMs == final)
        #expect(RouteHealthEvaluator.isSlower(result, than: previous) == warns)
    }

    @Test("Math helpers compute median and round to tenths")
    func mathHelpers() {
        #expect(ProbeEngine.medianValue([30, 10, 20]) == 20)
        #expect(ProbeEngine.medianValue([40, 10, 30, 20]) == 25)
        #expect(ProbeEngine.round1(123.456) == 123.5)
    }

    @Test("Live AWS Tokyo baseline and Akamai edge discovery work via Network.framework")
    func liveProbe() async {
        let baseline = await ProbeEngine.probeAWSBaseline()
        #expect(baseline.error == nil)
        #expect(baseline.ttfbMs > 10)

        let (candidates, _) = await ProbeEngine.discoverCandidates(pinnedIP: nil, customIPs: [])
        #expect(!candidates.isEmpty)

        if let first = candidates.first {
            let res = await ProbeEngine.probeEdgeIP(candidate: first, baselineMs: baseline.ttfbMs, warmCount: 2)
            #expect(res.error == nil)
            #expect(res.originVerified)
            #expect(res.originTtfbMs > 10)
            #expect(res.edgePingMs > 0)
        }
    }
}
