import AppKit
import Charts
import SwiftUI

struct InspectorView: View {
    @Bindable var store: SkyCurrentStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let sel = store.selectedResult {
                inspectorContent(for: sel)
            } else {
                ContentUnavailableView(
                    "No Akamai Edge Selected",
                    systemImage: "network",
                    description: Text("Select an edge IP to inspect its two-hop route to AWS Tokyo or launch your browser.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func inspectorContent(for sel: ProbeResult) -> some View {
        let baseMs = store.baseline?.ttfbMs ?? 0
        let isLive = store.isLiveActive && store.liveIP == sel.ip
        let validLive = isLive ? store.liveSamples.filter { $0.error == nil && $0.ttfbMs > 0 } : []
        let displayMs = validLive.last?.ttfbMs ?? sel.originTtfbMs
        let isFast = store.isOptimal(sel)
        let isPinned = store.pinnedIP == sel.ip

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Selected IP + Hero latency + status tag
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(sel.ip)
                                .font(.system(.title3, design: .monospaced).weight(.semibold))
                                .textSelection(.enabled)

                            statusTag(for: sel, isPinned: isPinned)

                            Spacer()

                            Button {
                                store.toggleFavorite(sel.ip)
                            } label: {
                                Image(systemName: sel.isFavorite ? "star.fill" : "star")
                                    .font(.system(size: 13))
                                    .foregroundStyle(sel.isFavorite ? Color.yellow : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(sel.isFavorite ? "Remove from Favorites" : "Add to Favorites")

                            if isLive {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(windAccentColor)
                                        .frame(width: 6, height: 6)
                                    Text("Live")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(windAccentColor)
                                }
                            }
                        }

                        HStack(alignment: .firstTextBaseline) {
                            Text(sel.error != nil ? "Error" : String(format: "%.1f ms", displayMs))
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(sel.error != nil ? Color.red : (isFast ? windAccentColor : Color.primary))
                                .contentTransition(.numericText())

                            Spacer()

                            heroDeltaView(sel: sel, displayMs: displayMs, baseMs: baseMs)
                        }
                    }

                    // Visual Two-Hop Route Breakdown
                    if sel.error == nil {
                        routeBreakdownCard(sel: sel, displayMs: displayMs, baseMs: baseMs, isFast: isFast)
                    }

                    // Native Swift Charts: Warm Samples or Live Monitor Sparkline
                    samplesChartCard(sel: sel, isLive: isLive, baseMs: baseMs, isFast: isFast)

                    // Structured Edge Metadata
                    detailsCard(for: sel)

                    // Show route health alert if this IP is degraded or unreachable
                    if let alert = store.routeAlert, alert.ip == sel.ip {
                        routeAlertBanner(alert)
                    }
                }
                .padding(16)
            }

            Divider()

            // Clean bottom launch bar (Retest, Copy Flag & Hosts Pin live in the built-in toolbar well)
            browserLaunchControl
                .padding(14)
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func statusTag(for sel: ProbeResult, isPinned: Bool) -> some View {
        if isPinned {
            tagPill("Pinned", fg: .orange, bg: .orange.opacity(0.16))
        } else if store.bestResult?.ip == sel.ip {
            tagPill("Best", fg: windAccentColor, bg: windAccentColor.opacity(0.16))
        } else if sel.isCurrent {
            tagPill("System", fg: .blue, bg: .blue.opacity(0.16))
        }
    }

    private func tagPill(_ label: String, fg: Color, bg: Color) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(fg)
            .background(bg, in: Capsule())
    }

    @ViewBuilder
    private func heroDeltaView(sel: ProbeResult, displayMs: Double, baseMs: Double) -> some View {
        if let err = sel.error {
            Text(err)
                .font(.caption)
                .foregroundStyle(.red)
        } else if let cur = store.currentResult, cur.error == nil, sel.ip != cur.ip {
            let diff = displayMs - cur.originTtfbMs
            Text(formatDelta(diff) + " vs System DNS")
                .font(.caption.weight(diff <= -5 ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(diff <= -5 ? windAccentColor : .secondary)
        } else if baseMs > 0 {
            Text(formatDelta(displayMs - baseMs) + " over Tokyo")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func routeBreakdownCard(sel: ProbeResult, displayMs: Double, baseMs: Double, isFast: Bool) -> some View {
        let edgeMs = max(0, sel.edgePingMs)
        let middleMileMs = max(0, displayMs - edgeMs)
        let scaleMax = max(displayMs, baseMs, 160) * 1.06

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Route Breakdown")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(sel.originVerified ? (sel.location.isEmpty ? "AWS JP verified" : "\(sel.location) · AWS JP") : "HTTP \(sel.statusCode)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            GeometryReader { geo in
                let totalW = geo.size.width
                let edgeW = max(4, totalW * (edgeMs / scaleMax))
                let originW = max(4, min(totalW - edgeW, totalW * (middleMileMs / scaleMax)))
                let baseX = baseMs > 0 ? min(totalW - 2, totalW * (baseMs / scaleMax)) : nil

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 8)

                    HStack(spacing: 1.5) {
                        Capsule()
                            .fill(Color.cyan)
                            .frame(width: edgeW, height: 8)
                        Capsule()
                            .fill(isFast ? windAccentColor.opacity(0.75) : Color.secondary.opacity(0.45))
                            .frame(width: originW, height: 8)
                    }

                    if let baseX {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.primary.opacity(0.8))
                            .frame(width: 1.5, height: 14)
                            .offset(x: baseX)
                    }
                }
            }
            .frame(height: 14)
            .help(baseMs > 0 ? String(format: "Vertical tick = AWS Tokyo direct floor (%.1f ms)", baseMs) : "")

            HStack {
                HStack(spacing: 5) {
                    Circle().fill(Color.cyan).frame(width: 6, height: 6)
                    Text(String(format: "Edge %.1f ms", edgeMs))
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(isFast ? windAccentColor.opacity(0.75) : Color.secondary.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text(String(format: "Origin leg %.1f ms", middleMileMs))
                }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func samplesChartCard(sel: ProbeResult, isLive: Bool, baseMs: Double, isFast: Bool) -> some View {
        let accent = isLive ? windAccentColor : (isFast ? windAccentColor : Color.cyan)

        VStack(alignment: .leading, spacing: 8) {
            if isLive {
                let valid = store.liveSamples.filter { $0.error == nil && $0.ttfbMs > 0 }
                HStack {
                    Text(valid.isEmpty ? "Live monitor · connecting…" : "Live monitor · \(valid.count) pings")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let last = valid.last {
                        Text(String(format: "%.1f ms", last.ttfbMs))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                    }
                }

                if !valid.isEmpty {
                    let values = valid.map(\.ttfbMs)
                    let minV = values.min() ?? 0
                    let maxV = values.max() ?? 100
                    let avgV = values.reduce(0, +) / Double(values.count)
                    let yMin = max(0, min(minV, baseMs > 0 ? baseMs : minV) * 0.85)
                    let yMax = max(maxV * 1.1, yMin + 25)

                    Chart {
                        if baseMs > 0 {
                            RuleMark(y: .value("Tokyo", baseMs))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .foregroundStyle(Color.secondary.opacity(0.45))
                        }
                        ForEach(valid) { sample in
                            AreaMark(
                                x: .value("Ping", sample.id),
                                yStart: .value("Floor", yMin),
                                yEnd: .value("TTFB", sample.ttfbMs)
                            )
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [accent.opacity(0.24), accent.opacity(0.02)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("Ping", sample.id),
                                y: .value("TTFB", sample.ttfbMs)
                            )
                            .foregroundStyle(accent)
                            .lineStyle(StrokeStyle(lineWidth: 1.8))
                            .interpolationMethod(.catmullRom)
                        }
                        if let last = valid.last {
                            PointMark(
                                x: .value("Ping", last.id),
                                y: .value("TTFB", last.ttfbMs)
                            )
                            .foregroundStyle(accent)
                            .symbolSize(34)
                        }
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartYScale(domain: yMin...yMax)
                    .frame(height: 54)

                    HStack {
                        Text(String(format: "Min %.0f ms", minV))
                        Spacer()
                        Text(String(format: "Avg %.0f ms", avgV))
                        Spacer()
                        Text(String(format: "Max %.0f ms", maxV))
                    }
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Spacer()
                    }
                    .frame(height: 54)
                }
            } else {
                let samples = sel.samples
                HStack {
                    Text("Warm samples (\(samples.count))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(sel.error != nil ? "—" : String(format: "±%.1f ms jitter", sel.jitterMs))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }

                if !samples.isEmpty {
                    let minV = samples.min() ?? 0
                    let maxV = samples.max() ?? 100
                    let yMin = max(0, min(minV, baseMs > 0 ? baseMs : minV) * 0.85)
                    let yMax = max(maxV * 1.1, yMin + 25)

                    Chart {
                        if baseMs > 0 {
                            RuleMark(y: .value("Tokyo", baseMs))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .foregroundStyle(Color.secondary.opacity(0.45))
                        }
                        ForEach(Array(samples.enumerated()), id: \.offset) { idx, val in
                            LineMark(
                                x: .value("Sample", idx + 1),
                                y: .value("TTFB", val)
                            )
                            .foregroundStyle(accent.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.75))

                            PointMark(
                                x: .value("Sample", idx + 1),
                                y: .value("TTFB", val)
                            )
                            .foregroundStyle(accent)
                            .symbolSize(34)
                        }
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartXScale(domain: 1...max(2, samples.count))
                    .chartYScale(domain: yMin...yMax)
                    .frame(height: 54)

                    HStack {
                        Text(String(format: "Min %.0f ms", sel.minTtfbMs))
                        Spacer()
                        Text(String(format: "Med %.0f ms", sel.originTtfbMs))
                        Spacer()
                        Text(String(format: "Max %.0f ms", sel.maxTtfbMs))
                    }
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func detailsCard(for sel: ProbeResult) -> some View {
        let rows = detailRows(for: sel)
        return VStack(spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(row.monospaced ? .system(.caption, design: .monospaced) : .caption)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                if idx < rows.count - 1 {
                    Divider().opacity(0.4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func detailRows(for sel: ProbeResult) -> [(label: String, value: String, monospaced: Bool)] {
        var rows: [(String, String, Bool)] = []

        if !sel.location.isEmpty {
            rows.append(("Location", sel.location, false))
        }

        rows.append(("Subnet", "\(sel.subnetPrefix).0/24", true))

        let dnsSources = sel.sources.filter { $0 != "Hosts Pin" && $0 != "Active Browser" && $0 != "Custom" && $0 != "Favorite" }
        let dnsValue: String
        if !dnsSources.isEmpty {
            let formatted = dnsSources.prefix(3).map { name -> String in
                if let addr = ResolverCatalog.metadata[name]?.address {
                    return "\(name) (\(addr))"
                }
                return name
            }
            let suffix = dnsSources.count > 3 ? " +\(dnsSources.count - 3)" : ""
            dnsValue = formatted.joined(separator: ", ") + suffix
        } else if sel.sources.contains("Active Browser") || sel.sources.contains("Favorite") {
            dnsValue = "Not in DNS scan"
        } else if sel.sources.contains("Custom") {
            dnsValue = "Custom"
        } else {
            dnsValue = "—"
        }
        rows.append(("DNS", dnsValue, false))

        var routeTags: [String] = []
        if sel.isFavorite { routeTags.append("Favorite") }
        if sel.isCurrent { routeTags.append("System DNS") }
        if sel.isPinned {
            routeTags.append(store.pinnedAgeLabel ?? "Hosts Pin")
        }
        let activeNames = store.activeBrowsers(for: sel.ip).map(\.name)
        if !activeNames.isEmpty {
            routeTags.append(activeNames.joined(separator: ", "))
        }
        if !routeTags.isEmpty {
            rows.append(("Active via", routeTags.joined(separator: " · "), false))
        }

        if sel.tlsMs > 0 {
            rows.append(("TLS", String(format: "%.1f ms", sel.tlsMs), true))
        }

        return rows
    }

    private func routeAlertBanner(_ alert: RouteHealthAlert) -> some View {
        let color: Color = alert.severity == .critical ? .red : .orange
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(color)
            Text(alert.message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if alert.isHostsPin {
                Button("Unpin") {
                    store.unpinHosts()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(color.opacity(colorScheme == .dark ? 0.16 : 0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var browserLaunchControl: some View {
        if let browser = store.defaultBrowser, let ip = store.selectedIP {
            let others = store.alternateBrowsers
            let activeRoutes = store.sortedActiveRoutes
            let isDefaultRoutedHere = store.activeBrowserRoutes[browser.id]?.ip == ip
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        store.requestLaunchDefaultBrowser()
                    } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: browser.icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 18, height: 18)
                            Text(isDefaultRoutedHere ? "Routed here" : "Launch in \(browser.name)")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(isDefaultRoutedHere)
                    .help(
                        isDefaultRoutedHere
                            ? "\(browser.name) is already routed to this edge IP"
                            : "Launches your default \(browser.name) profile routed to this edge IP"
                    )

                    if !others.isEmpty || !activeRoutes.isEmpty {
                        Menu {
                            ForEach(others) { other in
                                let otherRoutedHere = store.activeBrowserRoutes[other.id]?.ip == ip
                                Button {
                                    store.requestLaunchBrowser(other, ip: ip)
                                } label: {
                                    Label {
                                        Text(otherRoutedHere ? "\(other.name) (Routed here)" : "Open in \(other.name)")
                                    } icon: {
                                        Image(nsImage: other.menuIcon)
                                    }
                                }
                                .disabled(otherRoutedHere)
                            }

                            if !others.isEmpty && !activeRoutes.isEmpty {
                                Divider()
                            }

                            ForEach(activeRoutes) { route in
                                Button(role: .destructive) {
                                    store.requestClearBrowserOverride(route.browser)
                                } label: {
                                    Label {
                                        Text("Reset \(route.browser.name) Override")
                                    } icon: {
                                        Image(systemName: "arrow.uturn.backward")
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 34, height: 34)
                                .contentShape(Circle())
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .help("Open in another browser")
                    }
                }
            }
        }
    }

    private var windAccentColor: Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.89, blue: 0.54)
            : Color(red: 0.0, green: 0.45, blue: 0.28)
    }

    private func formatDelta(_ v: Double) -> String {
        let sign = v > 0 ? "+" : "−"
        return String(format: "%@%.1f ms", sign, abs(v))
    }
}
