import SwiftUI

struct BottomStatusBar: View {
    let store: SkyCurrentStore
    let windAccentColor: Color

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    if store.isScanning {
                        ProgressView(value: store.scanProgressFraction)
                            .progressViewStyle(.linear)
                            .frame(width: 68)
                    }

                    verdictText
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 8)

                if let alert = store.routeAlert {
                    let color: Color = alert.severity == .critical ? .red : .orange
                    Button {
                        store.userPickedIP = true
                        store.selectedIP = alert.ip
                        store.isInspectorPresented = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                            Text(alert.message)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(color)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(color.opacity(0.2)).interactive(), in: .capsule)
                }

                if let activeRoute = store.sortedActiveRoutes.first {
                    Button {
                        store.userPickedIP = true
                        store.selectedIP = activeRoute.ip
                        store.isInspectorPresented = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(nsImage: activeRoute.browser.icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 14, height: 14)
                            Text(activeRoute.ip)
                                .font(.system(.caption, design: .monospaced))
                            if store.sortedActiveRoutes.count > 1 {
                                Text("+\(store.sortedActiveRoutes.count - 1)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .help("\(activeRoute.browser.name) is currently routed to \(activeRoute.ip) — click to select")
                }

                if let pinned = store.pinnedIP {
                    HStack(spacing: 6) {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                        Text(pinned)
                            .font(.system(.caption, design: .monospaced))
                        Button("Unpin") {
                            store.unpinHosts()
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .underline()
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassEffect(.regular.tint(.orange.opacity(0.22)).interactive(), in: .capsule)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private var verdictText: some View {
        if store.statusIsError {
            Text(store.statusText).foregroundStyle(.red)
        } else if store.statusIsPositive {
            Text(store.statusText).foregroundStyle(windAccentColor)
        } else if store.isScanning && store.bestResult == nil {
            Text(store.scanPhaseMessage).foregroundStyle(.secondary)
        } else if let best = store.bestResult, let cur = store.currentResult, cur.error == nil {
            let gain = cur.originTtfbMs - best.originTtfbMs
            if best.ip != cur.ip && gain >= 8 {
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
            } else {
                let over = (store.baseline?.ttfbMs ?? 0) > 0 ? cur.originTtfbMs - (store.baseline?.ttfbMs ?? 0) : 0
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
        } else {
            Text(store.statusText).foregroundStyle(.secondary)
        }
    }
}
