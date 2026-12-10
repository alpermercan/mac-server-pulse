import AppKit
import SwiftUI

@main
struct ServerPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var monitor = Monitor()

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(monitor)
                .onAppear { appDelegate.monitor = monitor }
        } label: {
            MenuBarLabel()
                .environmentObject(monitor)
                .onAppear { appDelegate.monitor = monitor }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var monitor: Monitor?

    /// First launch with nothing configured: open the settings window instead of an empty menu.
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { _ = Updater.shared } // starts the periodic update check
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let monitor = self?.monitor else { return }
                let forced = CommandLine.arguments.contains("--open-settings")
                guard forced || (monitor.configError == nil && monitor.config.servers.isEmpty) else { return }
                SettingsWindowController.shared.show(monitor: monitor)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { monitor?.shutdown() }
    }
}

/// Icon only, to stay small: a server rack, a flame when something runs hot, a warning triangle when
/// a server is unreachable. The figures live in the menu and the desktop widget.
struct MenuBarLabel: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        Image(systemName: symbol)
            .help(helpText)
    }

    private var helpText: String {
        guard let peak = monitor.peakPercent else { return "Server Pulse" }
        return "Server Pulse: busiest resource at \(Format.percent(peak))"
    }

    private var symbol: String {
        if monitor.configError != nil || monitor.anyUnreachable { return "exclamationmark.triangle" }
        if Level(percent: monitor.peakPercent) == .critical { return "flame" }
        return "server.rack"
    }
}
