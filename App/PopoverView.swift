import AppKit
import SwiftUI

struct PopoverView: View {
    @EnvironmentObject private var monitor: Monitor
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 360)
    }

    private var header: some View {
        HStack {
            Text("Server Pulse").font(.headline)
            Spacer()
            updateControl
            Text("every \(monitor.config.interval)s")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                monitor.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reconnect to every server")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Appears only when there is something to do: a newer release, or an update in progress.
    @ViewBuilder
    private var updateControl: some View {
        switch updater.phase {
        case .downloading, .installing:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(updater.phase == .downloading ? "Downloading…" : "Installing…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        default:
            if let release = updater.available {
                Button {
                    Task { await updater.install() }
                } label: {
                    Label("Update to \(release.version)", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help(release.notes.isEmpty ? "A new version is available." : release.notes)
            } else if case .failed(let message) = updater.phase, message.hasPrefix("Update failed") {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .help(message)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = monitor.configError {
            MessageView(symbol: "exclamationmark.triangle",
                        title: "Could not read servers.json",
                        detail: error,
                        action: ("Open servers.json", { NSWorkspace.shared.open(ConfigStore.fileURL) }))
        } else if monitor.statuses.isEmpty {
            MessageView(symbol: "server.rack",
                        title: "No servers yet",
                        detail: "Add a server you can already reach with ssh, and its CPU, memory and disk show up here.",
                        action: ("Add a Server…", { openSettings() }))
        } else {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(monitor.statuses) { status in
                        ServerCard(status: status)
                            .contextMenu {
                                Button("Edit “\(status.name)”…") { openSettings(select: status.id) }
                                Button("Copy Host") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(status.host, forType: .string)
                                }
                            }
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 620)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Settings…") { openSettings() }
                .keyboardShortcut(",", modifiers: .command)
            Toggle("Open at Login", isOn: Binding(
                get: { monitor.launchAtLogin },
                set: { monitor.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func openSettings(select serverID: String? = nil) {
        // Close the menu first so the settings window comes to the front.
        NSApp.windows.filter { $0.isVisible && $0.level.rawValue > NSWindow.Level.normal.rawValue }
            .forEach { $0.orderOut(nil) }
        SettingsWindowController.shared.show(monitor: monitor, select: serverID)
    }
}

private struct MessageView: View {
    var symbol: String
    var title: String
    var detail: String
    var action: (String, () -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let action {
                Button(action.0, action: action.1).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }
}

struct ServerCard: View {
    var status: ServerStatus
    @State private var showContainers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StatusDot(status: status)
                Text(status.name).font(.system(.body, weight: .semibold))
                Text(status.host)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(Format.uptime(status.uptime))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if status.reachable {
                metrics
            } else if status.cpuPercent != nil || status.memTotal != nil {
                // Last figures, dimmed, while reconnecting or after a failure.
                if let error = status.error {
                    Label(error, systemImage: "bolt.horizontal.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Reconnecting…").font(.caption).foregroundStyle(.secondary)
                    }
                }
                metrics.opacity(0.45)
            } else if let error = status.error {
                Label(error, systemImage: "bolt.horizontal.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6)))
    }

    @ViewBuilder
    private var metrics: some View {
        VStack(spacing: 6) {
            MetricRow(label: "CPU", percent: status.cpuPercent,
                      detail: cpuDetail)
            MetricRow(label: "RAM", percent: status.memPercent,
                      detail: Format.pair(status.memUsed, status.memTotal))
            if let total = status.swapTotal, total > 0 {
                MetricRow(label: "Swap", percent: status.swapPercent,
                          detail: Format.pair(status.swapUsed, status.swapTotal))
            }
            MetricRow(label: "Disk", percent: status.diskPercent,
                      detail: Format.pair(status.diskUsed, status.diskTotal))
        }

        if let count = status.containerCount {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showContainers.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(showContainers ? 90 : 0))
                            .font(.caption2)
                        Text("\(count) containers")
                        Spacer()
                        if !showContainers, let top = status.topContainers?.first {
                            Text("top: \(top.name) \(Format.bytes(top.memoryBytes))")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showContainers, let top = status.topContainers {
                    ForEach(top) { container in
                        HStack {
                            Text(container.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(String(format: "%.1f%%", container.cpuPercent))
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .trailing)
                            Text(Format.bytes(container.memoryBytes))
                                .frame(width: 64, alignment: .trailing)
                        }
                        .font(.caption.monospacedDigit())
                        .padding(.leading, 14)
                    }
                }
            }
        }
    }

    private var cpuDetail: String {
        var parts: [String] = []
        if let cores = status.cores { parts.append("\(cores) cores") }
        if let load = status.load?.first { parts.append(String(format: "load %.2f", load)) }
        return parts.joined(separator: " · ")
    }
}

private struct MetricRow: View {
    var label: String
    var percent: Double?
    var detail: String

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            MeterBar(percent: percent)
            Text(Format.percent(percent))
                .font(.caption.monospacedDigit().weight(.semibold))
                .frame(width: 36, alignment: .trailing)
            Text(detail)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 118, alignment: .trailing)
                .lineLimit(1)
        }
    }
}
