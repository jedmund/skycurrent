import SwiftUI

struct BottomStatusBar: View {
    let store: SkyCurrentStore
    let windAccentColor: Color

    var body: some View {
        let mode = store.resolvedBottomPillMode
        let canCycle = store.availableBottomPillModes.count > 1
        let tint = pillTintColor(for: mode)

        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    if store.isScanning {
                        ProgressView(value: store.scanProgressFraction)
                            .progressViewStyle(.linear)
                            .frame(width: 68)
                    }

                    pillContent(for: mode)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Capsule())
                .onTapGesture {
                    if canCycle {
                        store.cycleBottomPillMode()
                    }
                }
                .glassEffect(
                    pillGlass(tint: tint, interactive: canCycle),
                    in: .capsule
                )
                .help(pillTooltip(for: mode, canCycle: canCycle))

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func pillGlass(tint: Color?, interactive: Bool) -> Glass {
        let base: Glass = tint.map { .regular.tint($0.opacity(0.2)) } ?? .regular
        return interactive ? base.interactive() : base
    }

    private func pillTintColor(for mode: BottomPillMode) -> Color? {
        guard !store.statusIsError && !store.statusIsPositive && store.retestingIP == nil else { return nil }
        switch mode {
        case .browser(let id):
            guard let route = store.activeBrowserRoutes[id],
                  let res = store.results.first(where: { $0.ip == route.ip })
            else { return nil }
            if res.error != nil { return .red }
            if let best = store.bestResult, best.ip != route.ip, (res.originTtfbMs - best.originTtfbMs) >= 45 {
                return .orange
            }
            return nil
        case .hostsPin:
            guard let pinned = store.pinnedIP else { return nil }
            if let res = store.results.first(where: { $0.ip == pinned }), res.error != nil {
                return .red
            }
            return .orange
        case .systemDNS, .automatic:
            return nil
        }
    }

    private func pillTooltip(for mode: BottomPillMode, canCycle: Bool) -> String {
        let suffix = canCycle ? " · Click to switch view" : ""
        switch mode {
        case .browser(let id):
            if let route = store.activeBrowserRoutes[id] {
                return "\(route.browser.name) is routed to \(route.ip)\(suffix)"
            }
            return "Active browser route\(suffix)"
        case .hostsPin:
            if let pinned = store.pinnedIP {
                return "Pinned to \(pinned) in /etc/hosts\(suffix)"
            }
            return "/etc/hosts pin\(suffix)"
        case .systemDNS, .automatic:
            return canCycle ? "Showing System DNS comparison · Click to switch view" : ""
        }
    }

    @ViewBuilder
    private func pillContent(for mode: BottomPillMode) -> some View {
        if let ip = store.retestingIP, !store.isScanning {
            Text("Re-testing \(ip)…").foregroundStyle(.secondary)
        } else if store.statusIsError {
            Text(store.statusText).foregroundStyle(.red)
        } else if store.statusIsPositive {
            Text(store.statusText).foregroundStyle(windAccentColor)
        } else if store.isScanning && store.bestResult == nil {
            Text(store.scanPhaseMessage).foregroundStyle(.secondary)
        } else {
            switch mode {
            case .browser(let id):
                if let route = store.activeBrowserRoutes[id] {
                    browserRouteContent(route)
                } else {
                    systemDNSContent
                }
            case .hostsPin:
                if let pinned = store.pinnedIP {
                    hostsPinContent(pinned)
                } else {
                    systemDNSContent
                }
            case .systemDNS, .automatic:
                systemDNSContent
            }
        }
    }

    @ViewBuilder
    private func browserRouteContent(_ route: ActiveBrowserRoute) -> some View {
        let res = store.results.first(where: { $0.ip == route.ip })
        let best = store.bestResult

        HStack(spacing: 6) {
            Image(nsImage: route.browser.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 15, height: 15)

            if let res, res.error != nil {
                Text(route.ip)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(.red)
                Text("is unreachable")
                    .fontWeight(.medium)
                    .foregroundStyle(.red)
            } else if let res, let best, best.ip != route.ip, (res.originTtfbMs - best.originTtfbMs) >= 8 {
                let diff = res.originTtfbMs - best.originTtfbMs
                let isDegraded = diff >= 45
                Text(route.ip)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(isDegraded ? .orange : .primary)
                Text("is")
                    .foregroundStyle(isDegraded ? Color.orange.opacity(0.85) : .secondary)
                Text(String(format: "%.0f ms slower", diff))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(isDegraded ? .orange : .primary)
                Text("than best")
                    .foregroundStyle(isDegraded ? Color.orange.opacity(0.85) : .secondary)
            } else if let res, res.originTtfbMs > 0 {
                Text(route.ip)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                Text(String(format: "(%.0f ms)", res.originTtfbMs))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Text("is optimal")
                    .fontWeight(.semibold)
                    .foregroundStyle(windAccentColor)
            } else {
                Text(route.ip)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
            }
        }
    }

    @ViewBuilder
    private func hostsPinContent(_ pinned: String) -> some View {
        let res = store.results.first(where: { $0.ip == pinned })
        let best = store.bestResult
        let isUnreachable = res?.error != nil
        let color: Color = isUnreachable ? .red : .orange

        HStack(spacing: 6) {
            Image(systemName: "pin.fill")
                .font(.callout)
            Text(pinned)
                .font(.system(.callout, design: .monospaced).weight(.semibold))

            if isUnreachable {
                Text("is unreachable")
                    .fontWeight(.medium)
            } else if let res, let best, best.ip != pinned, (res.originTtfbMs - best.originTtfbMs) >= 8 {
                Text(String(format: "· %.0f ms slower than best", res.originTtfbMs - best.originTtfbMs))
                    .monospacedDigit()
            } else if let res, res.originTtfbMs > 0 {
                Text(String(format: "(%.0f ms)", res.originTtfbMs))
                    .monospacedDigit()
            }

            Button("Unpin") {
                store.unpinHosts()
            }
            .buttonStyle(.plain)
            .fontWeight(.semibold)
            .underline()
        }
        .foregroundStyle(color)
    }

    @ViewBuilder
    private var systemDNSContent: some View {
        if let best = store.bestResult, let cur = store.currentResult, cur.error == nil {
            let gain = cur.originTtfbMs - best.originTtfbMs
            if best.ip != cur.ip && gain >= 8 {
                HStack(spacing: 6) {
                    Image(systemName: "globe.asia.australia.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text(best.ip)
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                        Text("is")
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.0f ms faster", gain))
                            .fontWeight(.semibold)
                            .foregroundStyle(windAccentColor)
                        Text(String(format: "than System DNS (%.0f ms)", cur.originTtfbMs))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                let over = (store.baseline?.ttfbMs ?? 0) > 0 ? cur.originTtfbMs - (store.baseline?.ttfbMs ?? 0) : 0
                HStack(spacing: 6) {
                    Image(systemName: "globe.asia.australia.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text("System DNS")
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.0f ms", cur.originTtfbMs))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                        Text("is already optimal")
                            .fontWeight(.semibold)
                            .foregroundStyle(windAccentColor)
                        if over > 0 {
                            Text(String(format: "(+%.0f ms over Tokyo)", over))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "globe.asia.australia.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(store.statusText).foregroundStyle(.secondary)
            }
        }
    }
}
