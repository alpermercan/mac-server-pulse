import Foundation
import ServiceManagement
import WidgetKit

/// Owns one `ServerStream` per configured server, publishes their readings to the menu bar UI and
/// mirrors them into the shared container for the widget.
@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var statuses: [ServerStatus] = []
    @Published private(set) var configError: String?
    @Published private(set) var config = AppConfig(refreshSeconds: 10, servers: [])
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var streams: [String: ServerStream] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var reloadWork: DispatchWorkItem?
    private var lastWidgetReload = Date.distantPast
    private var pendingWidgetReload: DispatchWorkItem?

    static let widgetKind = "ServerPulseWidget"

    init() {
        Task { @MainActor [weak self] in
            self?.loadConfig()
            self?.watchConfigDirectory()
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
            if loaded != config || streams.isEmpty { apply(loaded) }
        } catch {
            configError = error.localizedDescription
        }
    }

    private func apply(_ newConfig: AppConfig) {
        streams.values.forEach { $0.stop() }
        streams.removeAll()
        config = newConfig

        var seen = Set<String>()
        let servers = newConfig.servers.filter { seen.insert($0.id).inserted }
        statuses = servers.map { .placeholder(id: $0.id, name: $0.name, host: $0.host) }

        for server in servers {
            // ServerStream always calls back on the main thread.
            let stream = ServerStream(config: server, interval: newConfig.interval) { [weak self] status in
                MainActor.assumeIsolated { self?.receive(status) }
            }
            streams[server.id] = stream
            stream.start()
        }
        publishSnapshot(force: true)
    }

    /// Editors usually save by replacing the file, so watch the folder rather than the file.
    private func watchConfigDirectory() {
        let path = ConfigStore.directory.path
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.reloadWork?.cancel()
                let work = DispatchWorkItem { MainActor.assumeIsolated { self?.loadConfig() } }
                self?.reloadWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    func refreshAll() {
        streams.values.forEach { $0.restart() }
    }

    // MARK: - Readings

    private func receive(_ status: ServerStatus) {
        guard let index = statuses.firstIndex(where: { $0.id == status.id }) else { return }
        statuses[index] = status
        publishSnapshot(force: false)
    }

    /// Writes the snapshot every time, but asks WidgetKit to reload at most once a minute: the
    /// system budgets widget reloads, and the widget shows its own "updated" time anyway.
    private func publishSnapshot(force: Bool) {
        SharedStore.write(Snapshot(servers: statuses, updatedAt: Date()))

        let minimumGap: TimeInterval = 60
        let elapsed = Date().timeIntervalSince(lastWidgetReload)
        if force || elapsed >= minimumGap {
            reloadWidget()
        } else if pendingWidgetReload == nil {
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.reloadWidget() } }
            pendingWidgetReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + minimumGap - elapsed, execute: work)
        }
    }

    private func reloadWidget() {
        pendingWidgetReload?.cancel()
        pendingWidgetReload = nil
        lastWidgetReload = Date()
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
        streams.values.forEach { $0.stop() }
    }
}
