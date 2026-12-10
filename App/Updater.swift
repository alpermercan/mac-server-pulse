import AppKit
import Foundation

/// Checks GitHub Releases for a newer version and, when the user clicks Update, swaps the app in
/// place and relaunches it.
///
/// Safety: a downloaded build is only installed if it passes `codesign --verify` and is signed by
/// the same team as the running app. Builds signed by someone else (or ad-hoc builds from source)
/// fall back to opening the release page.
@MainActor
final class Updater: ObservableObject {
    struct Release: Equatable {
        var version: String
        var notes: String
        var page: URL
        var asset: URL?
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case downloading
        case installing
        case failed(String)
    }

    @Published private(set) var available: Release?
    @Published private(set) var phase: Phase = .idle
    @Published var automaticChecks: Bool {
        didSet {
            UserDefaults.standard.set(automaticChecks, forKey: Self.automaticKey)
            scheduleChecks()
        }
    }

    static let shared = Updater()
    static let repository = "alpermercan/mac-server-pulse"
    private static let automaticKey = "checkForUpdatesAutomatically"
    private var timer: Timer?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private init() {
        automaticChecks = UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true
        scheduleChecks()
    }

    private func scheduleChecks() {
        timer?.invalidate()
        timer = nil
        guard automaticChecks, !CommandLine.arguments.contains("--demo") else { return }
        Task { await check() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3_600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.check() }
            }
        }
    }

    // MARK: - Checking

    func check() async {
        guard phase != .downloading, phase != .installing else { return }
        phase = .checking
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("ServerPulse/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                available = nil
                phase = .upToDate // no releases published yet
                return
            }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let version = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            if Self.isNewer(version, than: currentVersion) {
                available = Release(
                    version: version,
                    notes: release.body ?? "",
                    page: release.htmlURL,
                    asset: release.assets.first { $0.name.hasSuffix(".zip") }?.downloadURL)
                phase = .idle
            } else {
                available = nil
                phase = .upToDate
            }
        } catch {
            phase = .failed("Could not check for updates: \(error.localizedDescription)")
        }
    }

    /// Numeric, dot-separated comparison: 0.10.0 is newer than 0.9.2.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Installing

    func install() async {
        guard let release = available else { return }
        guard let asset = release.asset else {
            NSWorkspace.shared.open(release.page)
            return
        }
        let destination = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: destination.deletingLastPathComponent().path) else {
            phase = .failed("No permission to replace \(destination.path). Download the update manually.")
            NSWorkspace.shared.open(release.page)
            return
        }

        phase = .downloading
        do {
            let (zip, _) = try await URLSession.shared.download(from: asset)
            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("ServerPulse-update-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])

            guard let newApp = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }) else {
                throw UpdateError("The download did not contain an app.")
            }

            phase = .installing
            try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
            let currentTeam = Self.teamIdentifier(of: destination)
            let newTeam = Self.teamIdentifier(of: newApp)
            guard let currentTeam, currentTeam == newTeam else {
                // A build from source, or a release signed by someone else: let the user decide.
                phase = .idle
                NSWorkspace.shared.open(release.page)
                return
            }

            try relaunch(replacing: destination, with: newApp)
        } catch {
            phase = .failed("Update failed: \(error.localizedDescription)")
        }
    }

    /// Hands over to a small shell script that waits for this process to quit, swaps the bundles
    /// (restoring the old one if anything fails) and opens the new version.
    private func relaunch(replacing destination: URL, with newApp: URL) throws {
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$2.previous"
        if mv "$2" "$2.previous"; then
          if mv "$3" "$2"; then rm -rf "$2.previous"; else mv "$2.previous" "$2"; fi
        fi
        xattr -dr com.apple.quarantine "$2" 2>/dev/null
        open "$2"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier),
                             destination.path, newApp.path]
        try process.run()
        NSApp.terminate(nil)
    }

    private static func teamIdentifier(of app: URL) -> String? {
        guard let output = try? run("/usr/bin/codesign", ["-dv", "--verbose=2", app.path]) else { return nil }
        for line in output.split(separator: "\n") where line.hasPrefix("TeamIdentifier=") {
            let team = String(line.dropFirst("TeamIdentifier=".count))
            return team == "not set" ? nil : team
        }
        return nil
    }

    /// Runs a tool and returns stdout plus stderr (codesign writes its details to stderr).
    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw UpdateError(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output
    }

    struct UpdateError: LocalizedError {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message.isEmpty ? "Unknown error" : message }
    }
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        var name: String
        var downloadURL: URL
        enum CodingKeys: String, CodingKey {
            case name
            case downloadURL = "browser_download_url"
        }
    }

    var tagName: String
    var body: String?
    var htmlURL: URL
    var assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case body
        case htmlURL = "html_url"
        case assets
    }
}
