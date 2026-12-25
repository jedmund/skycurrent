import Charts
import SwiftUI

enum InspectorPalette {
    static func cardFill(for scheme: ColorScheme) -> Color {
        Color.primary.opacity(scheme == .dark ? 0.06 : 0.04)
    }

    static let trackFill = Color.primary.opacity(0.09)
    static let neutralBar = Color.secondary.opacity(0.38)
    static let ruleStroke = Color.secondary.opacity(0.38)
}

struct InspectorRouteCard: View {
    let result: ProbeResult
    let displayMs: Double
    let baselineMs: Double
    let isFast: Bool
    let accentColor: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let edgeMs = max(0, result.edgePingMs)
        let originLegMs = max(0, displayMs - edgeMs)
        let scaleMax = max(displayMs, baselineMs, 160) * 1.06
        let originColor = isFast ? accentColor.opacity(0.8) : InspectorPalette.neutralBar
        let statusLabel = result.originVerified
            ? (result.location.isEmpty ? "AWS JP" : "\(result.location) · AWS JP")
            : "HTTP \(result.statusCode)"

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Route Breakdown")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(statusLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            GeometryReader { geo in
                let totalW = geo.size.width
                let edgeW = max(4, totalW * (edgeMs / scaleMax))
                let originW = max(4, min(totalW - edgeW, totalW * (originLegMs / scaleMax)))
                let baseX = baselineMs > 0 ? min(totalW - 2, totalW * (baselineMs / scaleMax)) : nil

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(InspectorPalette.trackFill)
                        .frame(height: 8)

                    HStack(spacing: 1.5) {
                        Capsule()
                            .fill(Color.cyan)
                            .frame(width: edgeW, height: 8)
                        Capsule()
                            .fill(originColor)
                            .frame(width: originW, height: 8)
                    }

                    if let baseX {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.primary.opacity(0.75))
                            .frame(width: 1.5, height: 14)
                            .offset(x: baseX)
                    }
                }
            }
            .frame(height: 14)
            .help(baselineMs > 0 ? String(format: "Vertical tick = AWS Tokyo direct floor (%.1f ms)", baselineMs) : "")

            HStack {
                HStack(spacing: 6) {
                    Circle().fill(Color.cyan).frame(width: 6, height: 6)
                    Text("Edge")
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f ms", edgeMs))
                        .foregroundStyle(.primary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(originColor).frame(width: 6, height: 6)
                    Text("Origin leg")
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f ms", originLegMs))
                        .foregroundStyle(.primary)
                }
            }
            .font(.subheadline)
            .monospacedDigit()
        }
        .padding(12)
        .background(
            InspectorPalette.cardFill(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

struct InspectorSamplesCard: View {
    let result: ProbeResult
    let isLive: Bool
    let liveSamples: [LiveSample]
    let baselineMs: Double
    let isFast: Bool
    let accentColor: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let chartAccent = isLive ? accentColor : (isFast ? accentColor : Color.cyan)

        VStack(alignment: .leading, spacing: 10) {
            if isLive {
                liveSection(accent: chartAccent)
            } else {
                staticSection(accent: chartAccent)
            }
        }
        .padding(12)
        .background(
            InspectorPalette.cardFill(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    @ViewBuilder
    private func liveSection(accent: Color) -> some View {
        let valid = liveSamples.filter { $0.error == nil && $0.ttfbMs > 0 }

        HStack(alignment: .firstTextBaseline) {
            Text(valid.isEmpty ? "Live Monitor · Connecting…" : "Live Monitor · \(valid.count) pings")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            if let last = valid.last {
                Text(String(format: "%.1f ms", last.ttfbMs))
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
        }

        if !valid.isEmpty {
            let values = valid.map(\.ttfbMs)
            let minV = values.min() ?? 0
            let maxV = values.max() ?? 100
            let avgV = values.reduce(0, +) / Double(values.count)
            let yMin = max(0, min(minV, baselineMs > 0 ? baselineMs : minV) * 0.85)
            let yMax = max(maxV * 1.1, yMin + 25)

            liveChart(valid: valid, yRange: yMin...yMax, accent: accent)

            statRow(
                ("Min", String(format: "%.0f ms", minV)),
                ("Avg", String(format: "%.0f ms", avgV)),
                ("Max", String(format: "%.0f ms", maxV))
            )
        } else {
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            }
            .frame(height: 54)
        }
    }

    private func liveChart(valid: [LiveSample], yRange: ClosedRange<Double>, accent: Color) -> some View {
        Chart {
            if baselineMs > 0 {
                RuleMark(y: .value("Tokyo", baselineMs))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(InspectorPalette.ruleStroke)
            }
            ForEach(valid) { sample in
                AreaMark(
                    x: .value("Ping", sample.id),
                    yStart: .value("Floor", yRange.lowerBound),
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
        .chartYScale(domain: yRange)
        .frame(height: 54)
    }

    @ViewBuilder
    private func staticSection(accent: Color) -> some View {
        let samples = result.samples

        HStack(alignment: .firstTextBaseline) {
            Text("Warm Samples (\(samples.count))")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Text(result.error != nil ? "—" : String(format: "±%.1f ms jitter", result.jitterMs))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }

        if !samples.isEmpty {
            let minV = samples.min() ?? 0
            let maxV = samples.max() ?? 100
            let yMin = max(0, min(minV, baselineMs > 0 ? baselineMs : minV) * 0.85)
            let yMax = max(maxV * 1.1, yMin + 25)

            Chart {
                if baselineMs > 0 {
                    RuleMark(y: .value("Tokyo", baselineMs))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(InspectorPalette.ruleStroke)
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

            statRow(
                ("Min", String(format: "%.0f ms", result.minTtfbMs)),
                ("Med", String(format: "%.0f ms", result.originTtfbMs)),
                ("Max", String(format: "%.0f ms", result.maxTtfbMs))
            )
        }
    }

    private func statRow(
        _ first: (String, String),
        _ second: (String, String),
        _ third: (String, String)
    ) -> some View {
        HStack {
            statPair(first.0, first.1)
            Spacer()
            statPair(second.0, second.1)
            Spacer()
            statPair(third.0, third.1)
        }
        .font(.subheadline)
        .monospacedDigit()
    }

    private func statPair(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).foregroundStyle(.primary)
        }
    }
}
