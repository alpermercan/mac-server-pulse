import Foundation

/// One server to watch. Only `name` and `host` are required; everything else falls back to
/// whatever `ssh` would do on its own, so `~/.ssh/config` aliases work as-is.
struct ServerConfig: Codable, Hashable, Identifiable {
    var name: String
    var host: String
    var user: String?
    var port: Int?
    var identityFile: String?
    /// Collect container counts and the busiest containers. Defaults to `true`.
    var docker: Bool?

    /// Identifies the connection, not the label: renaming a server keeps its live session.
    var id: String { "\(user ?? "")@\(host):\(port ?? 22)|\(identityFile ?? "")|\(collectDocker)" }
    var collectDocker: Bool { docker ?? true }
}

extension ServerConfig {
    /// Arguments for `/usr/bin/ssh`. `BatchMode` means ssh never prompts: no passwords, and unknown
    /// host keys are refused unless `acceptNewHostKey` is set by an explicit user action.
    func sshArguments(remoteCommand: String, connectTimeout: Int = 10, acceptNewHostKey: Bool = false) -> [String] {
        var args = [
            "-T",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(connectTimeout)",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "LogLevel=ERROR",
        ]
        if acceptNewHostKey { args += ["-o", "StrictHostKeyChecking=accept-new"] }
        if let port { args += ["-p", String(port)] }
        if let identity = identityFile, !identity.isEmpty {
            args += ["-i", (identity as NSString).expandingTildeInPath, "-o", "IdentitiesOnly=yes"]
        }
        if let user, !user.isEmpty { args += ["-l", user] }
        args += [host, remoteCommand]
        return args
    }
}

struct AppConfig: Codable, Equatable {
    /// Seconds between samples. Clamped to 2…300.
    var refreshSeconds: Double?
    var servers: [ServerConfig]

    var interval: Int { Int(min(max(refreshSeconds ?? 10, 2), 300)) }
}

enum ConfigStore {
    /// `~/.config/server-pulse`, or `$SERVER_PULSE_CONFIG_DIR` when set (handy for testing).
    static var directory: URL {
        if let custom = ProcessInfo.processInfo.environment["SERVER_PULSE_CONFIG_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/server-pulse", isDirectory: true)
    }

    static var fileURL: URL { directory.appendingPathComponent("servers.json") }

    enum LoadError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self {
            case .invalid(let message): return message
            }
        }
    }

    /// Reads the config, creating it on first launch from the hosts in `~/.ssh/config`.
    static func load() throws -> AppConfig {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try save(AppConfig(refreshSeconds: 10, servers: hostsFromSSHConfig()))
        }
        let data = try Data(contentsOf: fileURL)
        do {
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch let DecodingError.dataCorrupted(context) {
            throw LoadError.invalid("servers.json is not valid JSON: \(context.debugDescription)")
        } catch let DecodingError.keyNotFound(key, _) {
            throw LoadError.invalid("servers.json: every server needs a \"\(key.stringValue)\".")
        } catch {
            throw LoadError.invalid("servers.json could not be read: \(error.localizedDescription)")
        }
    }

    static func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(config).write(to: fileURL, options: .atomic)
    }

    /// Concrete `Host` entries from `~/.ssh/config` (wildcard patterns are skipped).
    static func hostsFromSSHConfig() -> [ServerConfig] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var seen = Set<String>()
        var result: [ServerConfig] = []
        for line in text.components(separatedBy: .newlines) {
            let parts = line.trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
                .map(String.init)
            guard parts.count >= 2, parts[0].lowercased() == "host" else { continue }
            for alias in parts.dropFirst()
            where !alias.contains("*") && !alias.contains("?") && !alias.hasPrefix("!") {
                if seen.insert(alias).inserted {
                    result.append(ServerConfig(name: alias, host: alias))
                }
            }
        }
        return result
    }
}
