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

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { monitor?.shutdown() }
    }
}

/// Server icon plus the busiest figure across all servers, e.g. "43%".
struct MenuBarLabel: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if let peak = monitor.peakPercent {
                Text(Format.percent(peak)).monospacedDigit()
            }
        }
    }

    private var symbol: String {
        if monitor.configError != nil || monitor.anyUnreachable { return "exclamationmark.triangle" }
        if Level(percent: monitor.peakPercent) == .critical { return "flame" }
        return "server.rack"
    }
}
