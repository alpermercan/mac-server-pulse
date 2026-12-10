import Foundation

/// One running container, as reported by `docker stats`.
struct ContainerStat: Codable, Hashable, Identifiable {
    var id: String { name }
    var name: String
    var cpuPercent: Double
    var memoryBytes: Double
}

/// The latest reading for one server. Shared between the menu bar app and the widget.
struct ServerStatus: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var host: String

    /// `true` while the SSH stream is delivering samples.
    var reachable: Bool
    /// Last error reported by `ssh`, shown when the server is unreachable.
    var error: String?

    var hostname: String?
    var cores: Int?
    var cpuPercent: Double?
    var load: [Double]?
    var memTotal: Double?
    var memAvailable: Double?
    var swapTotal: Double?
    var swapFree: Double?
    var diskTotal: Double?
    var diskUsed: Double?
    var uptime: TimeInterval?
    var containerCount: Int?
    var topContainers: [ContainerStat]?

    /// When this reading was taken (on this Mac's clock).
    var sampledAt: Date?

    var memUsed: Double? {
        guard let total = memTotal, let available = memAvailable else { return nil }
        return max(0, total - available)
    }

    var memPercent: Double? {
        guard let used = memUsed, let total = memTotal, total > 0 else { return nil }
        return used / total * 100
    }

    var swapUsed: Double? {
        guard let total = swapTotal, let free = swapFree else { return nil }
        return max(0, total - free)
    }

    var swapPercent: Double? {
        guard let used = swapUsed, let total = swapTotal, total > 0 else { return nil }
        return used / total * 100
    }

    var diskPercent: Double? {
        guard let used = diskUsed, let total = diskTotal, total > 0 else { return nil }
        return used / total * 100
    }

    /// The busiest of CPU, memory and disk: drives the status colour and the menu bar figure.
    var peakPercent: Double? {
        [cpuPercent, memPercent, diskPercent].compactMap { $0 }.max()
    }

    static func placeholder(id: String, name: String, host: String) -> ServerStatus {
        ServerStatus(id: id, name: name, host: host, reachable: false)
    }
}

/// Everything the widget needs, written by the app after every sample.
struct Snapshot: Codable {
    var servers: [ServerStatus]
    var updatedAt: Date
}

enum Level {
    case ok, warning, critical

    init(percent: Double?) {
        switch percent ?? 0 {
        case ..<70: self = .ok
        case ..<88: self = .warning
        default: self = .critical
        }
    }
}
