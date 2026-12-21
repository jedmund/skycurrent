import Foundation
import Testing
@testable import SkyCurrent

@Suite("SkyCurrent Native macOS Engine")
struct SkyCurrentTests {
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
