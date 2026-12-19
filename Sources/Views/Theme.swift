import SwiftUI

enum RSTheme {
    static let bgPrimary = Color(red: 0.039, green: 0.051, blue: 0.071)   // #0A0D12
    static let bgCard = Color(red: 0.075, green: 0.094, blue: 0.133)      // #131822
    static let bgElevated = Color(red: 0.110, green: 0.137, blue: 0.192)  // #1C2331
    static let borderSubtle = Color.white.opacity(0.08)

    static let rsYellow = Color(red: 0.961, green: 0.769, blue: 0.000)    // #F5C400
    static let accentBlue = Color(red: 0.220, green: 0.741, blue: 0.973)  // #38BDF8
    static let okGreen = Color(red: 0.133, green: 0.773, blue: 0.369)     // #22C55E
    static let warnOrange = Color(red: 0.976, green: 0.451, blue: 0.086)  // #F97316
    static let dangerRed = Color(red: 0.937, green: 0.267, blue: 0.267)   // #EF4444
    static let textPrimary = Color.white
    static let textSecondary = Color(white: 0.65)
    static let textMuted = Color(white: 0.44)

    static func color(for severity: AlertSeverity) -> Color {
        switch severity {
        case .info: return accentBlue
        case .warning: return warnOrange
        case .critical: return dangerRed
        }
    }

    static func scoreColor(_ score: Int) -> Color {
        if score >= 85 { return okGreen }
        if score >= 65 { return warnOrange }
        return dangerRed
    }
}

struct RSCard<Content: View>: View {
    var padding: CGFloat = 14
    var spacing: CGFloat = 10
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(RSTheme.bgCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(RSTheme.borderSubtle, lineWidth: 1)
        )
    }
}

struct SectionHeaderRow: View {
    let title: String
    let icon: String
    var accent: Color = RSTheme.rsYellow
    var trailingText: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(accent)
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundColor(RSTheme.textPrimary)
            Spacer()
            if let trailingText {
                Text(trailingText)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(RSTheme.textSecondary)
            }
        }
    }
}

struct MetricTile: View {
    let title: String
    let valueText: String
    let unit: String
    var accent: Color = RSTheme.textPrimary
    var subtitle: String? = nil
    var isStale: Bool = false
    var compact: Bool = false
    var valueFontSize: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(RSTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                Text(valueText)
                    .font(.system(size: valueFontSize ?? (compact ? 19 : 20), weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(RSTheme.textMuted)
                }
            }
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundColor(RSTheme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(compact ? EdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9) : EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: compact ? 10 : 12, style: .continuous)
                .fill(RSTheme.bgElevated)
        )
        .opacity(isStale ? 0.55 : 1.0)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(color.opacity(0.16))
            )
            .overlay(
                Capsule()
                    .strokeBorder(color.opacity(0.35), lineWidth: 1)
            )
    }
}

struct ArcGaugeView: View {
    let title: String
    let value: Double
    let minValue: Double
    let maxValue: Double
    let unit: String
    let formattedValue: String
    var accent: Color = RSTheme.rsYellow
    var redlineFraction: Double? = nil
    var isStale: Bool = false
    var lineWidth: CGFloat = 12
    var valueFontSize: CGFloat = 28

    private var progress: Double {
        guard maxValue > minValue else { return 0 }
        return min(1.0, max(0.0, (value - minValue) / (maxValue - minValue)))
    }

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0.14, to: 0.86)
                .stroke(RSTheme.bgElevated, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(90))

            if let red = redlineFraction {
                Circle()
                    .trim(from: 0.14 + (0.72 * red), to: 0.86)
                    .stroke(RSTheme.dangerRed.opacity(0.32), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(90))
            }

            Circle()
                .trim(from: 0.14, to: 0.14 + (0.72 * progress))
                .stroke(
                    (redlineFraction != nil && progress >= (redlineFraction ?? 1.0)) ? RSTheme.dangerRed : accent,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(90))
                .animation(.easeOut(duration: 0.18), value: progress)

            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: valueFontSize <= 22 ? 9 : 11, weight: .bold))
                    .foregroundColor(RSTheme.textSecondary)
                Text(formattedValue)
                    .font(.system(size: valueFontSize, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundColor(.white)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                Text(unit)
                    .font(.system(size: valueFontSize <= 22 ? 9 : 11, weight: .semibold))
                    .foregroundColor(RSTheme.textMuted)
            }
            .padding(.horizontal, valueFontSize <= 22 ? 8 : 12)
        }
        .aspectRatio(1, contentMode: .fit)
        .opacity(isStale ? 0.55 : 1.0)
    }
}

struct GForceRadarView: View {
    let latG: Double
    let longMS2: Double

    private var longG: Double { longMS2 / 9.81 }

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2.0
            let maxG = 1.0
            let normX = max(-1.0, min(1.0, latG / maxG))
            let normY = max(-1.0, min(1.0, -longG / maxG))

            ZStack {
                Circle()
                    .fill(RSTheme.bgElevated)
                Circle()
                    .stroke(RSTheme.borderSubtle, lineWidth: 1)
                Circle()
                    .stroke(RSTheme.borderSubtle, lineWidth: 1)
                    .frame(width: size * 0.52, height: size * 0.52)

                Path { p in
                    p.move(to: CGPoint(x: radius, y: 4))
                    p.addLine(to: CGPoint(x: radius, y: size - 4))
                    p.move(to: CGPoint(x: 4, y: radius))
                    p.addLine(to: CGPoint(x: size - 4, y: radius))
                }
                .stroke(RSTheme.borderSubtle, lineWidth: 1)

                Circle()
                    .fill(RSTheme.rsYellow)
                    .frame(width: 12, height: 12)
                    .shadow(color: RSTheme.rsYellow.opacity(0.6), radius: 5)
                    .offset(x: normX * (radius - 10), y: normY * (radius - 10))
                    .animation(.easeOut(duration: 0.15), value: normX)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
