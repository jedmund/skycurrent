import SwiftUI

/// Resolves a semantic foreground style against a `Table` row's `backgroundProminence`,
/// switching to a high-contrast system foreground style when the row has an emphasized
/// selection highlight (`.increased`).
struct AdaptiveRowForeground: ShapeStyle {
    let standard: AnyShapeStyle
    let increased: AnyShapeStyle

    init<S: ShapeStyle, I: ShapeStyle>(_ standard: S, onSelected increased: I = .primary) {
        self.standard = AnyShapeStyle(standard)
        self.increased = AnyShapeStyle(increased)
    }

    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        environment.backgroundProminence == .increased ? increased : standard
    }
}

/// Capsule status badge inside a `Table` row (`Pinned`, `Best`, `System`) that adapts
/// its foreground and background when the row has an emphasized selection highlight.
struct TableRowBadge: View {
    let text: String
    let color: Color

    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        let isEmphasized = backgroundProminence == .increased
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(isEmphasized ? AnyShapeStyle(.primary) : AnyShapeStyle(color))
            .background(
                isEmphasized
                    ? AnyShapeStyle(.primary.opacity(0.22))
                    : AnyShapeStyle(color.opacity(0.15)),
                in: Capsule()
            )
    }
}

struct FavoriteStarCell: View {
    let isFavorite: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: 12))
                .foregroundStyle(
                    isFavorite
                        ? AdaptiveRowForeground(Color.yellow)
                        : AdaptiveRowForeground(Color.secondary.opacity(0.42), onSelected: .secondary)
                )
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .buttonStyle(.plain)
        .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
    }
}

struct EdgeAddressCell: View {
    let row: ProbeResult
    let isSlow: Bool
    let isBest: Bool
    let activeBrowsers: [BrowserApp]
    let windAccentColor: Color

    var body: some View {
        HStack(spacing: 7) {
            Text(row.ip)
                .font(.system(.body, design: .monospaced))
                .fontWeight(.medium)
                .foregroundStyle(isSlow ? .secondary : .primary)

            if !activeBrowsers.isEmpty {
                HStack(spacing: 3) {
                    ForEach(activeBrowsers) { browser in
                        Image(nsImage: browser.icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 14, height: 14)
                            .help("\(browser.name) is currently routed to \(row.ip)")
                    }
                }
            }

            if row.isPinned {
                TableRowBadge(text: "Pinned", color: .orange)
            } else if isBest {
                TableRowBadge(text: "Best", color: windAccentColor)
            } else if row.isCurrent {
                TableRowBadge(text: "System", color: .blue)
            }
        }
    }
}

struct EdgePingCell: View {
    let row: ProbeResult
    let isRetesting: Bool

    var body: some View {
        Group {
            if isRetesting {
                ProgressView().controlSize(.mini)
            } else if row.error != nil {
                Text("—").foregroundStyle(.tertiary)
            } else {
                Text(String(format: "%.1f ms", row.edgePingMs))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct OriginTTFBCell: View {
    let row: ProbeResult
    let isOptimal: Bool
    let isSlow: Bool
    let windAccentColor: Color

    var body: some View {
        Group {
            if let err = row.error {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(AdaptiveRowForeground(Color.red))
                    .help(err)
            } else {
                Text(String(format: "%.1f ms", row.originTtfbMs))
                    .monospacedDigit()
                    .fontWeight(isOptimal ? .bold : (isSlow ? .regular : .semibold))
                    .foregroundStyle(latencyStyle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var latencyStyle: AnyShapeStyle {
        if isOptimal {
            return AnyShapeStyle(AdaptiveRowForeground(windAccentColor))
        }
        return isSlow ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }
}

struct DeltaCell: View {
    let row: ProbeResult
    let baselineMs: Double

    var body: some View {
        Group {
            if row.error != nil || baselineMs <= 0 {
                Text("—").foregroundStyle(.tertiary)
            } else {
                let delta = row.originTtfbMs - baselineMs
                Text(formatDelta(delta))
                    .monospacedDigit()
                    .foregroundStyle(
                        delta >= 110
                            ? AnyShapeStyle(AdaptiveRowForeground(Color.orange))
                            : AnyShapeStyle(.secondary)
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func formatDelta(_ value: Double) -> String {
        let sign = value > 0 ? "+" : "−"
        return String(format: "%@%.1f ms", sign, abs(value))
    }
}
