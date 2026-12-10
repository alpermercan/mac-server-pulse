import SwiftUI

extension Level {
    var color: Color {
        switch self {
        case .ok: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

/// A thin capsule filled up to `percent`, coloured by how busy the resource is.
struct MeterBar: View {
    var percent: Double?
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let percent {
                    Capsule()
                        .fill(Level(percent: percent).color.gradient)
                        .frame(width: max(height, proxy.size.width * min(max(percent, 0), 100) / 100))
                }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(Format.percent(percent))
    }
}

/// Green, orange or red dot summarising a server; grey when it cannot be reached.
struct StatusDot: View {
    var status: ServerStatus
    var stale: Bool = false
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }

    private var color: Color {
        if !status.reachable || stale { return .gray }
        return Level(percent: status.peakPercent).color
    }
}
