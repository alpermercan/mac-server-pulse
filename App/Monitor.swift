import AppKit
import Foundation
import ServiceManagement
import WidgetKit

/// Something that produces readings for one server: a live SSH stream, or simulated data in demo mode.
protocol StatusSource: AnyObject {
    func start()
    func stop()
    func restart()
}

extension ServerStream: StatusSource {}

/// Owns one status source per configured server, publishes their readings to the menu bar UI and
/// mirrors them into the shared container for the widget.
@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var statuses: [ServerStatus] = []
    @Published private(set) var configError: String?
    @Published private(set) var config = AppConfig(refreshSeconds: 10, servers: [])
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// Server the settings window should select when it opens (set from a card's context menu).
    @Published var settingsSelection: String?

    /// `--demo`: simulated servers, no SSH, nothing written for the widget. Used for screenshots.
    let isDemo = CommandLine.arguments.contains("--demo")

    private var sources: [String: StatusSource] = [:]
    private var names: [String: String] = [:]
    private var configWatchTimer: Timer?
    private var configModifiedAt: Date?
    private var lastWidgetReload = Date.distantPast
    private var pendingWidgetReload: DispatchWorkItem?
    private var pendingWidgetReloadDue: Date?
    /// What the widget last showed, keyed by server: tells a real change from a routine new sample.
    private var lastWidgetShape: [String: String] = [:]
    /// Last good reading per server, so a reconnect or relaunch shows old figures, not blanks.
    private var lastKnown: [String: ServerStatus] = [:]
    private var wakeObserver: NSObjectProtocol?

    static let widgetKind = "ServerPulseWidget"

    init() {
        if !isDemo, let previous = SharedStore.read() {
            for status in previous.servers where status.sampledAt != nil {
                lastKnown[status.id] = status
            }
        }
        Task { @MainActor [weak self] in
            self?.loadConfig()
            self?.watchConfigFile()
            self?.observeWake()
        }
    }

    // MARK: - Summary for the menu bar

    var anyUnreachable: Bool {
        statuses.contains { !$0.reachable && $0.error != nil }
    }

    /// The busiest resource across all reachable servers.
    var peakPercent: Double? {
        statuses.filter(\.reachable).compactMap(\.peakPercent).max()
    }

    // MARK: - Configuration

    func loadConfig() {
        do {
            let loaded = try ConfigStore.load()
            configError = nil
            if loaded != config || sources.isEmpty { apply(loaded) }
        } catch {
            configError = error.localizedDescription
        }
    }

    /// Saves settings and applies them straight away. Returns an error message on failure.
    @discardableResult
    func save(_ newConfig: AppConfig) -> String? {
        do {
            try ConfigStore.save(newConfig)
            configError = nil
            apply(newConfig)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Reconnects only what changed: renaming or reordering a server keeps its live session.
    private func apply(_ newConfig: AppConfig) {
        let intervalChanged = newConfig.interval != config.interval
        config = newConfig

        var seen = Set<String>()
        let servers = newConfig.servers.filter { seen.insert($0.id).inserted }
        let wanted = Set(servers.map(\.id))

        for (id, source) in sources where intervalChanged || !wanted.contains(id) {
            source.stop()
            sources[id] = nil
        }

        names = Dictionary(servers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let previous = Dictionary(statuses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        statuses = servers.map { server in
            var status: ServerStatus
            if sources[server.id] != nil, let current = previous[server.id] {
                status = current
            } else if var known = lastKnown[server.id] {
                // Show the last figures while connecting rather than an empty card.
                known.reachable = false
                known.error = nil
                status = known
            } else {
                status = .placeholder(id: server.id, name: server.name, host: server.host)
            }
            status.name = server.name
            status.host = server.host
            return status
        }

        for server in servers where sources[server.id] == nil {
            let source: StatusSource
            if isDemo {
                source = DemoSource(config: server, interval: newConfig.interval) { [weak self] status in
                    MainActor.assumeIsolated { self?.receive(status) }
                }
            } else {
                // ServerStream always calls back on the main thread.
                source = ServerStream(config: server, interval: newConfig.interval) { [weak self] status in
                    MainActor.assumeIsolated { self?.receive(status) }
                }
            }
            sources[server.id] = source
            source.start()
        }
        publishSnapshot()
    }

    /// Polls the file's modification date: catches both in-place edits and editors that save by
    /// replacing the file, which a single file-system watcher does not.
    private func watchConfigFile() {
        configModifiedAt = Self.modificationDate()
        configWatchTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let current = Self.modificationDate()
                if current != self.configModifiedAt {
                    self.configModifiedAt = current
                    self.loadConfig()
                }
            }
        }
    }

    private static func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: ConfigStore.fileURL.path))?[.modificationDate] as? Date
    }

    /// SSH sessions do not survive sleep. Reconnect as soon as the Mac wakes instead of waiting for
    /// the stall watchdog.
    private func observeWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Give Wi-Fi a moment to come back.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    MainActor.assumeIsolated { self.refreshAll() }
                }
            }
        }
    }

    func refreshAll() {
        sources.values.forEach { $0.restart() }
    }

    // MARK: - Readings

    private func receive(_ status: ServerStatus) {
        guard let index = statuses.firstIndex(where: { $0.id == status.id }) else { return }
        var status = status
        status.name = names[status.id] ?? status.name
        if status.reachable, status.sampledAt != nil {
            lastKnown[status.id] = status
        } else if status.cpuPercent == nil, var known = lastKnown[status.id] {
            // A failure before the first sample of this session: keep showing the last figures.
            known.reachable = false
            known.error = status.error
            known.name = status.name
            status = known
        }
        statuses[index] = status
        publishSnapshot()
    }

    /// Writes the snapshot every time, but asks WidgetKit to redraw sparingly: an app that is not
    /// in the foreground gets a small daily budget of widget reloads, and once it is spent the
    /// system ignores further requests for hours. A change of state (a server comes up, drops, is
    /// added or crosses a threshold) redraws within a few minutes; otherwise every quarter hour.
    /// The widget's own refresh button is not budgeted and always shows the latest readings.
    private func publishSnapshot() {
        guard !isDemo else { return }
        SharedStore.write(Snapshot(servers: statuses, updatedAt: Date()))

        let shape = widgetShape()
        // "Connecting" is transient: not worth spending a reload on.
        let changed = shape != lastWidgetShape && !shape.values.contains { $0.contains("|connecting|") }
        let gap: TimeInterval = changed ? 5 * 60 : 15 * 60
        let due = lastWidgetReload.addingTimeInterval(gap)

        if due <= Date() {
            reloadWidget()
        } else if pendingWidgetReloadDue.map({ $0 > due }) ?? true {
            pendingWidgetReload?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.reloadWidget() } }
            pendingWidgetReload = work
            pendingWidgetReloadDue = due
            DispatchQueue.main.asyncAfter(deadline: .now() + due.timeIntervalSinceNow, execute: work)
        }
    }

    private func widgetShape() -> [String: String] {
        Dictionary(statuses.map { status -> (String, String) in
            let state = status.reachable ? "up" : (status.error == nil ? "connecting" : "down")
            let level = status.reachable ? "\(Level(percent: status.peakPercent))" : ""
            return (status.id, "\(status.name)|\(state)|\(level)")
        }, uniquingKeysWith: { first, _ in first })
    }

    private func reloadWidget() {
        pendingWidgetReload?.cancel()
        pendingWidgetReload = nil
        pendingWidgetReloadDue = nil
        lastWidgetReload = Date()
        lastWidgetShape = widgetShape()
        WidgetCenter.shared.reloadTimelines(ofKind: Self.widgetKind)
    }

    // MARK: - Launch at login

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Server Pulse: could not change login item: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func shutdown() {
        sources.values.forEach { $0.stop() }
        configWatchTimer?.invalidate()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }
}

/// Plausible, slowly drifting readings for `--demo`.
final class DemoSource: StatusSource {
    private let config: ServerConfig
    private let interval: Int
    private let onUpdate: (ServerStatus) -> Void
    private var timer: Timer?
    private var cpu: Double
    private var mem: Double
    private let disk: Double
    private let started = Date()

    init(config: ServerConfig, interval: Int, onUpdate: @escaping (ServerStatus) -> Void) {
        self.config = config
        self.interval = interval
        self.onUpdate = onUpdate
        var seed = UInt64(abs(config.name.hashValue % 1000))
        func next() -> Double { seed = seed &* 6364136223846793005 &+ 1; return Double(seed % 1000) / 1000 }
        cpu = 5 + next() * 40
        mem = 25 + next() * 45
        disk = 15 + next() * 60
    }

    func start() {
        emit()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(interval), repeats: true) { [weak self] _ in
            self?.emit()
        }
    }

    func stop() { timer?.invalidate(); timer = nil }
    func restart() { emit() }

    private func emit() {
        cpu = min(max(cpu + Double.random(in: -6...6), 1), 95)
        mem = min(max(mem + Double.random(in: -1...1), 10), 92)
        let gib = 1_073_741_824.0
        var status = ServerStatus(id: config.id, name: config.name, host: config.host, reachable: true)
        status.cpuPercent = cpu
        status.cores = 4
        status.load = [cpu / 25, cpu / 28, cpu / 30]
        status.memTotal = 8 * gib
        status.memAvailable = 8 * gib * (1 - mem / 100)
        status.swapTotal = 2 * gib
        status.swapFree = 2 * gib * 0.9
        status.diskTotal = 80 * gib
        status.diskUsed = 80 * gib * disk / 100
        status.uptime = 86_400 * 23 + Date().timeIntervalSince(started)
        status.containerCount = config.collectDocker ? 6 : nil
        status.topContainers = config.collectDocker ? [
            ContainerStat(name: "web", cpuPercent: cpu / 3, memoryBytes: 0.42 * gib),
            ContainerStat(name: "postgres", cpuPercent: 1.2, memoryBytes: 0.21 * gib),
            ContainerStat(name: "redis", cpuPercent: 0.4, memoryBytes: 0.03 * gib),
        ] : nil
        status.sampledAt = Date()
        onUpdate(status)
    }
}
