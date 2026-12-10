import AppKit
import SwiftUI

/// Hosts the settings window with AppKit so it opens reliably from a menu bar-only app.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show(monitor: Monitor, select serverID: String? = nil) {
        monitor.settingsSelection = serverID
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView().environmentObject(monitor))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Server Pulse Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 680, height: 460))
            window.contentMinSize = NSSize(width: 620, height: 420)
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// An editable copy of one server. Fields are strings so half-typed values never get lost.
struct DraftServer: Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var host = ""
    var user = ""
    var port = ""
    var identityFile = ""
    var docker = true

    init() {}

    init(_ config: ServerConfig) {
        name = config.name
        host = config.host
        user = config.user ?? ""
        port = config.port.map(String.init) ?? ""
        identityFile = config.identityFile ?? ""
        docker = config.collectDocker
    }

    var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the server a name." }
        if host.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter a host or IP address." }
        if host.contains(" ") { return "The host cannot contain spaces." }
        let trimmedPort = port.trimmingCharacters(in: .whitespaces)
        if !trimmedPort.isEmpty, Int(trimmedPort).map({ (1...65_535).contains($0) }) != true {
            return "The port must be a number between 1 and 65535."
        }
        return nil
    }

    var config: ServerConfig {
        func clean(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : trimmed
        }
        return ServerConfig(name: name.trimmingCharacters(in: .whitespaces),
                            host: host.trimmingCharacters(in: .whitespaces),
                            user: clean(user),
                            port: clean(port).flatMap { Int($0) },
                            identityFile: clean(identityFile),
                            docker: docker ? nil : false)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var monitor: Monitor
    @ObservedObject private var updater = Updater.shared
    @State private var manualCheck = false

    @State private var drafts: [DraftServer] = []
    @State private var refreshSeconds = 10
    @State private var selection: UUID?
    @State private var tests: [UUID: SSHProbe.Result] = [:]
    @State private var testing: Set<UUID> = []
    @State private var saveError: String?
    @State private var loaded = false

    private static let intervals = [2, 5, 10, 15, 30, 60, 120, 300]

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                sidebar.frame(minWidth: 190, idealWidth: 210, maxWidth: 260)
                detail.frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            bottomBar
        }
        .onAppear(perform: loadFromMonitor)
        .onChange(of: monitor.settingsSelection) { _, newValue in
            if let newValue { select(serverID: newValue) }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(drafts) { draft in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(draft.problem == nil ? Color.green.opacity(0.0) : Color.orange)
                            .frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(draft.name.isEmpty ? "Untitled" : draft.name)
                                .lineLimit(1)
                            Text(draft.host.isEmpty ? "no host" : draft.host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .tag(draft.id)
                    .padding(.vertical, 2)
                }
                .onMove { drafts.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.sidebar)

            Divider()
            HStack(spacing: 2) {
                Button {
                    var draft = DraftServer()
                    draft.name = "Server \(drafts.count + 1)"
                    draft.user = "root"
                    drafts.append(draft)
                    selection = draft.id
                } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                .help("Add a server")

                Button {
                    guard let selection, let index = drafts.firstIndex(where: { $0.id == selection }) else { return }
                    drafts.remove(at: index)
                    self.selection = drafts.indices.contains(index) ? drafts[index].id : drafts.last?.id
                } label: { Image(systemName: "minus").frame(width: 22, height: 18) }
                .disabled(selection == nil)
                .help("Remove the selected server")

                Spacer()

                Text("v\(updater.currentVersion)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 4)

                Menu {
                    Button("Check for Updates") {
                        manualCheck = true
                        Task { await updater.check() }
                    }
                    Toggle("Check for Updates Automatically", isOn: $updater.automaticChecks)
                    Divider()
                    Button("Import Hosts from ~/.ssh/config", action: importFromSSHConfig)
                    Button("Open servers.json") { NSWorkspace.shared.open(ConfigStore.fileURL) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.fileURL]) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .padding(6)
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let index = drafts.firstIndex(where: { $0.id == selection }) {
            ServerForm(draft: $drafts[index],
                       test: tests[drafts[index].id],
                       isTesting: testing.contains(drafts[index].id),
                       runTest: { trust in runTest(drafts[index], trustHostKey: trust) })
                .id(drafts[index].id)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "server.rack").font(.system(size: 34)).foregroundStyle(.secondary)
                Text(drafts.isEmpty ? "Add your first server" : "Select a server")
                    .font(.title3.weight(.semibold))
                Text("Server Pulse connects with your existing SSH setup. If `ssh user@host` works in Terminal without a password, it works here.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 340)
                HStack {
                    Button("Add Server") {
                        var draft = DraftServer()
                        draft.name = "Server \(drafts.count + 1)"
                        draft.user = "root"
                        drafts.append(draft)
                        selection = draft.id
                    }
                    .keyboardShortcut(.defaultAction)
                    Button("Import from ~/.ssh/config", action: importFromSSHConfig)
                }
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Picker("Refresh every", selection: $refreshSeconds) {
                ForEach(Self.intervals, id: \.self) { seconds in
                    Text(seconds < 60 ? "\(seconds) seconds" : "\(seconds / 60) min").tag(seconds)
                }
            }
            .fixedSize()

            Toggle("Open at Login", isOn: Binding(
                get: { monitor.launchAtLogin },
                set: { monitor.setLaunchAtLogin($0) }
            ))

            Spacer()

            if let saveError {
                Text(saveError).font(.caption).foregroundStyle(.red).lineLimit(2)
            } else if let release = updater.available {
                Button("Update to \(release.version)") { Task { await updater.install() } }
                    .controlSize(.small)
            } else if manualCheck, let message = updateMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            } else if let problem = firstProblem {
                Text(problem).font(.caption).foregroundStyle(.orange).lineLimit(2)
            }

            Button("Revert", action: loadFromMonitor)
                .disabled(!isDirty)
            Button("Save", action: save)
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!isDirty || firstProblem != nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - State

    private var updateMessage: String? {
        switch updater.phase {
        case .checking: return "Checking for updates…"
        case .upToDate: return "Server Pulse \(updater.currentVersion) is up to date."
        case .failed(let message): return message
        default: return nil
        }
    }

    private var editedConfig: AppConfig {
        AppConfig(refreshSeconds: Double(refreshSeconds), servers: drafts.map(\.config))
    }

    private var isDirty: Bool {
        loaded && (editedConfig.servers != monitor.config.servers
            || refreshSeconds != monitor.config.interval)
    }

    private var firstProblem: String? {
        for draft in drafts {
            if let problem = draft.problem {
                return draft.name.isEmpty ? problem : "\(draft.name): \(problem)"
            }
        }
        return nil
    }

    private func loadFromMonitor() {
        drafts = monitor.config.servers.map(DraftServer.init)
        let interval = monitor.config.interval
        refreshSeconds = Self.intervals.min(by: { abs($0 - interval) < abs($1 - interval) }) ?? 10
        saveError = nil
        loaded = true
        if let wanted = monitor.settingsSelection {
            select(serverID: wanted)
        } else if selection == nil || !drafts.contains(where: { $0.id == selection }) {
            selection = drafts.first?.id
        }
    }

    private func select(serverID: String) {
        if let match = drafts.first(where: { $0.config.id == serverID }) {
            selection = match.id
        }
        monitor.settingsSelection = nil
    }

    private func save() {
        saveError = monitor.save(editedConfig)
    }

    private func importFromSSHConfig() {
        let existing = Set(drafts.map { $0.host.lowercased() })
        let found = ConfigStore.hostsFromSSHConfig().filter { !existing.contains($0.host.lowercased()) }
        guard !found.isEmpty else {
            saveError = "No new hosts found in ~/.ssh/config."
            return
        }
        saveError = nil
        let added = found.map(DraftServer.init)
        drafts.append(contentsOf: added)
        selection = added.first?.id
    }

    private func runTest(_ draft: DraftServer, trustHostKey: Bool) {
        guard draft.problem == nil else { return }
        let id = draft.id
        testing.insert(id)
        tests[id] = nil
        Task {
            let result = await SSHProbe.test(draft.config, acceptNewHostKey: trustHostKey)
            testing.remove(id)
            tests[id] = result
        }
    }
}

/// The form on the right-hand side for one server.
private struct ServerForm: View {
    @Binding var draft: DraftServer
    var test: SSHProbe.Result?
    var isTesting: Bool
    var runTest: (_ trustHostKey: Bool) -> Void

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name, prompt: Text("Shown in the menu and the widget"))
                TextField("Host", text: $draft.host, prompt: Text("IP, hostname or ~/.ssh/config alias"))
                TextField("User", text: $draft.user, prompt: Text("Default from ssh"))
                TextField("Port", text: $draft.port, prompt: Text("22"))
                LabeledContent("SSH key") {
                    HStack {
                        Text(draft.identityFile.isEmpty ? "Default keys" : abbreviated(draft.identityFile))
                            .foregroundStyle(draft.identityFile.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if !draft.identityFile.isEmpty {
                            Button("Clear") { draft.identityFile = "" }
                        }
                        Button("Choose…", action: chooseKey)
                    }
                }
                Toggle("Show Docker containers", isOn: $draft.docker)
            }

            Section {
                HStack(spacing: 10) {
                    Button("Test Connection") { runTest(false) }
                        .disabled(draft.problem != nil || isTesting)
                    if isTesting {
                        ProgressView().controlSize(.small)
                    }
                    if let test, !isTesting {
                        Label(test.message, systemImage: test.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(test.ok ? .green : .red)
                            .font(.callout)
                            .textSelection(.enabled)
                            .lineLimit(3)
                    }
                }
                if let test, test.hostKeyUnknown, !isTesting {
                    HStack {
                        Text("This server's host key is not in ~/.ssh/known_hosts yet. Trust it only if this is a server you control.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Trust Host Key and Retry") { runTest(true) }
                    }
                }
            } footer: {
                Text("Uses /usr/bin/ssh with your keys and ~/.ssh/config. Server Pulse never asks for passwords.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.title = "Choose an SSH private key"
        panel.prompt = "Use Key"
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url {
            draft.identityFile = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }
}
