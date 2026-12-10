import AppIntents
import SwiftUI
import WidgetKit

/// Readings older than this are shown greyed out: the app is probably not running.
private let staleAfter: TimeInterval = 20 * 60

/// Tapping the refresh button runs this in the widget; WidgetKit then reloads the timeline
/// straight away, outside the daily reload budget, and the widget reads the newest snapshot.
struct RefreshPulseIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Server Pulse"
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult { .result() }
}

struct PulseEntry: TimelineEntry {
    var date: Date
    var snapshot: Snapshot?
}

struct PulseProvider: TimelineProvider {
    func placeholder(in context: Context) -> PulseEntry {
        PulseEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (PulseEntry) -> Void) {
        let stored = SharedStore.read()
        completion(PulseEntry(date: Date(), snapshot: context.isPreview && stored == nil ? .preview : stored))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PulseEntry>) -> Void) {
        let now = Date()
        let snapshot = SharedStore.read()
        var entries = [PulseEntry(date: now, snapshot: snapshot)]
        // A second entry greys the readings out on time if no reload comes before then.
        if let updated = snapshot?.updatedAt, updated.addingTimeInterval(staleAfter) > now {
            entries.append(PulseEntry(date: updated.addingTimeInterval(staleAfter + 1), snapshot: snapshot))
        }
        // The app pushes reloads while it runs; this is only the fallback.
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(30 * 60))))
    }
}

@main
struct ServerPulseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ServerPulseWidget", provider: PulseProvider()) { entry in
            PulseWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Server Pulse")
        .description("CPU, memory and disk for the servers you watch.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct PulseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: PulseEntry

    private var servers: [ServerStatus] { entry.snapshot?.servers ?? [] }

    private var isStale: Bool {
        guard let updated = entry.snapshot?.updatedAt else { return true }
        return entry.date.timeIntervalSince(updated) > staleAfter
    }

    var body: some View {
        if servers.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "server.rack").font(.title2)
                Text("Open Server Pulse to start watching your servers.")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: family == .systemSmall ? 8 : 10) {
                switch family {
                case .systemSmall:
                    ForEach(servers.prefix(2)) { CompactServer(status: $0, stale: isStale) }
                case .systemLarge:
                    ForEach(servers.prefix(6)) {
                        RowServer(status: $0, stale: isStale, showSwap: true, containerLines: largeContainerLines)
                    }
                default:
                    ForEach(servers.prefix(3)) { RowServer(status: $0, stale: isStale, showSwap: false) }
                }
                Spacer(minLength: 0)
                footer
            }
            .opacity(isStale ? 0.55 : 1)
        }
    }

    private var footer: some View {
        HStack(spacing: 3) {
            Button(intent: RefreshPulseIntent()) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                    if let updated = entry.snapshot?.updatedAt {
                        Text(updated, style: .relative)
                        Text("ago")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Refresh now")
            Spacer()
            if family != .systemSmall, servers.count > visibleCount {
                Text("+\(servers.count - visibleCount) more")
            }
        }
        .font(.system(size: 9))
        .foregroundStyle(.secondary)
    }

    /// Fill the large widget with each server's busiest containers when there is room for them.
    private var largeContainerLines: Int {
        switch servers.count {
        case ...2: return 5
        case 3: return 3
        case 4: return 2
        default: return 0
        }
    }

    private var visibleCount: Int {
        switch family {
        case .systemSmall: return 2
        case .systemLarge: return 6
        default: return 3
        }
    }
}

/// Small widget: name and three stacked bars.
private struct CompactServer: View {
    var status: ServerStatus
    var stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                StatusDot(status: status, stale: stale, size: 6)
                Text(status.name).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                StateBadge(status: status)
            }
            if status.hasReadings {
                Group {
                    MiniMeter(label: "CPU", percent: status.cpuPercent)
                    MiniMeter(label: "RAM", percent: status.memPercent)
                    MiniMeter(label: "DSK", percent: status.diskPercent)
                }
                .opacity(status.reachable ? 1 : 0.45)
            }
        }
    }
}

private struct MiniMeter: View {
    var label: String
    var percent: Double?

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .leading)
            MeterBar(percent: percent, height: 4)
            Text(Format.percent(percent))
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .frame(width: 26, alignment: .trailing)
        }
    }
}

/// Medium and large widgets: one row per server with a column per resource.
private struct RowServer: View {
    var status: ServerStatus
    var stale: Bool
    var showSwap: Bool
    var containerLines = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                StatusDot(status: status, stale: stale, size: 6)
                Text(status.name).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if status.reachable {
                    Text(detail)
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    StateBadge(status: status)
                }
            }
            if status.hasReadings {
                VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Column(label: "CPU", percent: status.cpuPercent)
                    Column(label: "RAM", percent: status.memPercent)
                    if showSwap, let total = status.swapTotal, total > 0 {
                        Column(label: "Swap", percent: status.swapPercent)
                    }
                    Column(label: "Disk", percent: status.diskPercent)
                }
                if containerLines > 0, let top = status.topContainers, !top.isEmpty {
                    VStack(spacing: 1) {
                        ForEach(top.prefix(containerLines)) { container in
                            HStack(spacing: 6) {
                                Text(container.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(String(format: "%.1f%%", container.cpuPercent))
                                    .foregroundStyle(.secondary)
                                Text(Format.bytes(container.memoryBytes))
                                    .frame(width: 50, alignment: .trailing)
                            }
                            .font(.system(size: 9).monospacedDigit())
                        }
                    }
                    .padding(.top, 2)
                }
                }
                .opacity(status.reachable ? 1 : 0.45)
            }
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let used = status.memUsed, let total = status.memTotal {
            parts.append("\(Format.bytes(used)) / \(Format.bytes(total))")
        }
        if let count = status.containerCount { parts.append("\(count) ctr") }
        return parts.joined(separator: " · ")
    }
}

private struct Column: View {
    var label: String
    var percent: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(Format.percent(percent)).fontWeight(.semibold).monospacedDigit()
            }
            .font(.system(size: 9))
            MeterBar(percent: percent, height: 4)
        }
    }
}

extension ServerStatus {
    /// Has at least one reading to draw, even if it is from before a reconnect.
    var hasReadings: Bool { cpuPercent != nil || memTotal != nil || diskTotal != nil }

    /// Short state shown next to the name when the server is not live.
    var stateLabel: String? {
        if reachable { return nil }
        return error == nil ? "connecting…" : "offline"
    }
}

/// Grey "connecting…" while a session is being re-established, red "offline" after a failure.
private struct StateBadge: View {
    var status: ServerStatus

    var body: some View {
        if let label = status.stateLabel {
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(status.error == nil ? Color.secondary : Color.red)
                .lineLimit(1)
        }
    }
}

extension Snapshot {
    static var preview: Snapshot {
        func server(_ name: String, cpu: Double, mem: Double, disk: Double) -> ServerStatus {
            var status = ServerStatus(id: name, name: name, host: "203.0.113.10", reachable: true)
            status.cpuPercent = cpu
            status.memTotal = 8 * 1_073_741_824
            status.memAvailable = status.memTotal! * (1 - mem / 100)
            status.swapTotal = 4 * 1_073_741_824
            status.swapFree = status.swapTotal! * 0.8
            status.diskTotal = 100 * 1_073_741_824
            status.diskUsed = status.diskTotal! * disk / 100
            status.containerCount = 12
            return status
        }
        return Snapshot(servers: [
            server("Web", cpu: 12, mem: 43, disk: 32),
            server("Media", cpu: 74, mem: 61, disk: 21),
            server("Backup", cpu: 3, mem: 28, disk: 91),
        ], updatedAt: Date())
    }
}
