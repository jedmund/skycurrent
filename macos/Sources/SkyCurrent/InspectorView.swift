import AppKit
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

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    heroHeader(sel: sel, displayMs: displayMs, baseMs: baseMs, isLive: isLive)

                    if sel.error == nil {
                        InspectorRouteCard(
                            result: sel,
                            displayMs: displayMs,
                            baselineMs: baseMs,
                            isFast: isFast,
                            accentColor: windAccentColor
                        )
                    }

                    InspectorSamplesCard(
                        result: sel,
                        isLive: isLive,
                        liveSamples: store.liveSamples,
                        baselineMs: baseMs,
                        isFast: isFast,
                        accentColor: windAccentColor
                    )

                    detailsCard(for: sel)

                    if let alert = store.routeAlert, alert.ip == sel.ip {
                        routeAlertBanner(alert)
                    }
                }
                .padding(14)
            }

            Divider()

            browserLaunchControl
                .padding(14)
        }
    }

    // MARK: - Hero Header

    private func heroHeader(
        sel: ProbeResult,
        displayMs: Double,
        baseMs: Double,
        isLive: Bool
    ) -> some View {
        let isFast = store.isOptimal(sel)
        let isPinned = store.pinnedIP == sel.ip

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(sel.ip)
                    .font(.system(.headline, design: .monospaced))
                    .foregroundStyle(.primary)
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
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(windAccentColor)
                    }
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text(sel.error != nil ? "Error" : String(format: "%.1f ms", displayMs))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(sel.error != nil ? Color.red : (isFast ? windAccentColor : Color.primary))
                    .contentTransition(.numericText())

                Spacer()

                heroDeltaView(sel: sel, displayMs: displayMs, baseMs: baseMs)
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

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
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(fg)
            .background(bg, in: Capsule())
    }

    @ViewBuilder
    private func heroDeltaView(sel: ProbeResult, displayMs: Double, baseMs: Double) -> some View {
        if let err = sel.error {
            Text(err)
                .font(.subheadline)
                .foregroundStyle(.red)
        } else if let cur = store.currentResult, cur.error == nil, sel.ip != cur.ip {
            let diff = displayMs - cur.originTtfbMs
            Text(formatDelta(diff) + " vs System DNS")
                .font(.subheadline.weight(diff <= -5 ? .medium : .regular))
                .monospacedDigit()
                .foregroundStyle(diff <= -5 ? windAccentColor : .secondary)
        } else if baseMs > 0 {
            Text(formatDelta(displayMs - baseMs) + " over Tokyo")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Details & Alerts

    private func detailsCard(for sel: ProbeResult) -> some View {
        let rows = detailRows(for: sel)
        return VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(row.monospaced ? .system(.subheadline, design: .monospaced) : .subheadline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                if idx < rows.count - 1 {
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            InspectorPalette.cardFill(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func detailRows(for sel: ProbeResult) -> [(label: String, value: String, monospaced: Bool)] {
        var rows: [(String, String, Bool)] = []

        if !sel.location.isEmpty {
            rows.append(("Location", sel.location, false))
        }

        rows.append(("Subnet", "\(sel.subnetPrefix).0/24", true))

        let dnsSources = sel.sources.filter {
            $0 != "Hosts Pin" && $0 != "Active Browser" && $0 != "Custom" && $0 != "Favorite"
        }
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
                .font(.subheadline)
                .foregroundStyle(color)
            Text(alert.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if alert.isHostsPin {
                Button("Unpin") {
                    store.unpinHosts()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            color.opacity(colorScheme == .dark ? 0.16 : 0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    // MARK: - Launch Footer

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
                        alternateBrowserMenu(others: others, activeRoutes: activeRoutes, ip: ip)
                    }
                }
            }
        }
    }

    private func alternateBrowserMenu(
        others: [BrowserApp],
        activeRoutes: [ActiveBrowserRoute],
        ip: String
    ) -> some View {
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
