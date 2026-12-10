import Foundation

/// Keeps one long-lived SSH session open to a server. The remote shell loops forever and prints a
/// block of `key=value` lines every interval, so watching a server costs one login, not one per
/// sample, and nothing has to be installed on the server.
///
/// All state is touched on the main thread only.
final class ServerStream {
    let config: ServerConfig
    let interval: Int

    private let onUpdate: (ServerStatus) -> Void
    private var status: ServerStatus
    private var process: Process?
    private var stdoutBuffer = Data()
    private var stderrText = ""
    private var previousCPU: (busy: Double, total: Double)?
    private var lastBlockAt = Date()
    private var startedAt = Date()
    private var retryDelay: TimeInterval = 3
    private var retryWork: DispatchWorkItem?
    private var watchdog: Timer?
    private var stopped = false

    private static let blockMarker = Data("---END---\n".utf8)

    init(config: ServerConfig, interval: Int, onUpdate: @escaping (ServerStatus) -> Void) {
        self.config = config
        self.interval = interval
        self.onUpdate = onUpdate
        self.status = .placeholder(id: config.id, name: config.name, host: config.host)
    }

    func start() {
        stopped = false
        connect()
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.checkStalled()
        }
    }

    func stop() {
        stopped = true
        watchdog?.invalidate()
        watchdog = nil
        retryWork?.cancel()
        retryWork = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    /// Drops the current session and reconnects straight away.
    func restart() {
        retryWork?.cancel()
        retryDelay = 3
        if let process, process.isRunning {
            process.terminate() // the termination handler reconnects
        } else {
            connect()
        }
    }

    // MARK: - Connection

    private func connect() {
        guard !stopped else { return }
        retryWork = nil
        stdoutBuffer.removeAll()
        stderrText = ""
        previousCPU = nil
        startedAt = Date()
        lastBlockAt = Date()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = sshArguments()

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.stderrText = String(((self?.stderrText ?? "") + text).suffix(2_000)) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.didTerminate(process) }
        }

        do {
            try process.run()
        } catch {
            fail("Could not start ssh: \(error.localizedDescription)")
            scheduleRetry()
            return
        }
        self.process = process

        let script = Self.remoteScript(interval: interval, docker: config.collectDocker)
        let writer = stdin.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            try? writer.write(contentsOf: Data(script.utf8))
            try? writer.close()
        }
    }

    private func sshArguments() -> [String] {
        var args = [
            "-T",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "LogLevel=ERROR",
        ]
        if let port = config.port { args += ["-p", String(port)] }
        if let identity = config.identityFile, !identity.isEmpty {
            args += ["-i", (identity as NSString).expandingTildeInPath, "-o", "IdentitiesOnly=yes"]
        }
        if let user = config.user, !user.isEmpty { args += ["-l", user] }
        args += [config.host, "sh -s"]
        return args
    }

    private func didTerminate(_ ended: Process) {
        guard ended === process else { return }
        process = nil
        guard !stopped else { return }
        let message = Self.describe(stderr: stderrText, exitCode: ended.terminationStatus)
        fail(message)
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard !stopped else { return }
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, 60)
    }

    private func checkStalled() {
        guard let process, process.isRunning else { return }
        // Allow time for the first login, then expect a block every interval (docker stats can be slow).
        let grace = Double(interval) * 3 + 20
        if Date().timeIntervalSince(lastBlockAt) > grace {
            stderrText = "No data for \(Int(grace)) seconds."
            process.terminate()
        }
    }

    private func fail(_ message: String) {
        status.reachable = false
        status.error = message
        onUpdate(status)
    }

    // MARK: - Parsing

    private func receive(_ data: Data) {
        stdoutBuffer.append(data)
        while let range = stdoutBuffer.range(of: Self.blockMarker) {
            let block = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<range.lowerBound)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex..<range.upperBound)
            apply(block: String(decoding: block, as: UTF8.self))
        }
        if stdoutBuffer.count > 1_000_000 { stdoutBuffer.removeAll() } // never let a bad stream grow
    }

    private func apply(block: String) {
        var values: [String: String] = [:]
        var displayNames: [String: String] = [:]
        var stats: [String] = []

        for line in block.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            let value = String(line[line.index(after: eq)...])
            switch key {
            case "dname":
                let parts = value.components(separatedBy: "|")
                if let name = parts.first {
                    displayNames[name] = Self.displayName(container: name, labels: Array(parts.dropFirst()))
                }
            case "dstat": stats.append(value)
            default: values[key] = value
            }
        }

        var next = status
        next.reachable = true
        next.error = nil
        next.sampledAt = Date()
        next.hostname = values["host"].flatMap { $0.isEmpty ? nil : $0 }
        next.cores = values["cores"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        next.load = values["load"].map { $0.split(separator: " ").compactMap { Double($0) } }
        next.uptime = values["uptime"].flatMap { Double($0) }

        if let cpu = values["cpu"].flatMap(Self.cpuCounters) {
            if let previous = previousCPU, cpu.total > previous.total {
                let percent = (cpu.busy - previous.busy) / (cpu.total - previous.total) * 100
                next.cpuPercent = min(max(percent, 0), 100)
            }
            previousCPU = cpu
        }

        func kibibytes(_ key: String) -> Double? { values[key].flatMap { Double($0) }.map { $0 * 1024 } }
        next.memTotal = kibibytes("mem_MemTotal")
        next.memAvailable = kibibytes("mem_MemAvailable")
        next.swapTotal = kibibytes("mem_SwapTotal")
        next.swapFree = kibibytes("mem_SwapFree")

        if let disk = values["disk"]?.split(separator: " ").compactMap({ Double($0) }), disk.count >= 3 {
            next.diskUsed = disk[1] * 1024
            next.diskTotal = (disk[1] + disk[2]) * 1024 // what df's Use% is based on
        }

        next.containerCount = values["containers"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if !stats.isEmpty {
            next.topContainers = stats.compactMap { Self.container(from: $0, names: displayNames) }
                .sorted { $0.memoryBytes > $1.memoryBytes }
                .prefix(8)
                .map { $0 }
        }
        if !config.collectDocker || next.containerCount == nil {
            next.topContainers = nil
        }

        lastBlockAt = Date()
        retryDelay = 3
        stderrText = ""
        status = next
        onUpdate(next)
    }

    /// `cpu  user nice system idle iowait irq softirq steal …` → busy and total jiffies.
    static func cpuCounters(_ line: String) -> (busy: Double, total: Double)? {
        let fields = line.split(separator: " ").dropFirst().prefix(8).compactMap { Double($0) }
        guard fields.count >= 5 else { return nil }
        let total = fields.reduce(0, +)
        let idle = fields[3] + fields[4]
        return (total - idle, total)
    }

    /// `name|12.5%|520.7MiB / 7.755GiB`
    static func container(from line: String, names: [String: String]) -> ContainerStat? {
        let parts = line.components(separatedBy: "|")
        guard parts.count >= 3 else { return nil }
        let cpu = Double(parts[1].replacingOccurrences(of: "%", with: "")) ?? 0
        let used = parts[2].components(separatedBy: "/").first ?? ""
        guard let memory = parseSize(used) else { return nil }
        return ContainerStat(name: names[parts[0]] ?? parts[0], cpuPercent: cpu, memoryBytes: memory)
    }

    static func parseSize(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let split = trimmed.firstIndex(where: { $0.isLetter }),
              let number = Double(trimmed[..<split]) else { return nil }
        let multipliers: [String: Double] = [
            "B": 1,
            "KiB": 1_024, "MiB": 1_048_576, "GiB": 1_073_741_824, "TiB": 1_099_511_627_776,
            "kB": 1_000, "KB": 1_000, "MB": 1_000_000, "GB": 1_000_000_000, "TB": 1_000_000_000_000,
        ]
        return multipliers[String(trimmed[split...])].map { number * $0 }
    }

    /// Prefers a readable label (Coolify resource, Compose service) over generated container names.
    static func displayName(container: String, labels: [String]) -> String {
        for label in labels where !label.isEmpty && label != "<no value>" {
            // Coolify appends the resource UUID: "my-site-main-j04s8s04wcckcgg8ko0g8g8w".
            return label.replacingOccurrences(of: #"-[a-z0-9]{20,}$"#, with: "", options: .regularExpression)
        }
        return container
    }

    static func describe(stderr: String, exitCode: Int32) -> String {
        let lines = stderr.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Warning: Permanently added") }
        guard let last = lines.last else { return "ssh exited (code \(exitCode))." }
        if last.contains("Host key verification failed") {
            return "Host key not trusted yet. Run ssh once in Terminal to accept it."
        }
        if last.contains("Permission denied") {
            return "Permission denied: check the user and SSH key."
        }
        return last
    }

    // MARK: - Remote side

    /// POSIX `sh` that runs on the server. Reads only /proc and `df` (plus `docker` when enabled),
    /// so it works on any Linux box without installing anything.
    static func remoteScript(interval: Int, docker: Bool) -> String {
        let dockerEvery = max(1, 30 / max(interval, 1))
        return #"""
        N=__INTERVAL__; D=__DOCKER__; DE=__DOCKER_EVERY__; i=0
        command -v docker >/dev/null 2>&1 || D=0
        while :; do
          echo "host=$(hostname 2>/dev/null)"
          echo "cores=$(nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo)"
          echo "load=$(cut -d' ' -f1-3 /proc/loadavg)"
          echo "cpu=$(head -n1 /proc/stat)"
          awk '/^(MemTotal|MemAvailable|SwapTotal|SwapFree):/ { sub(":", "", $1); print "mem_" $1 "=" $2 }' /proc/meminfo
          df -kP / | awk 'NR==2 { print "disk=" $2 " " $3 " " $4 }'
          echo "uptime=$(cut -d' ' -f1 /proc/uptime)"
          if [ "$D" = 1 ]; then
            c=$(docker ps -q 2>/dev/null | wc -l | tr -d ' ')
            [ -n "$c" ] && echo "containers=$c"
            if [ $((i % DE)) -eq 0 ]; then
              docker ps --format '{{.Names}}|{{.Label "coolify.resourceName"}}|{{.Label "com.docker.compose.service"}}' 2>/dev/null | sed 's/^/dname=/'
              docker stats --no-stream --format '{{.Name}}|{{.CPUPerc}}|{{.MemUsage}}' 2>/dev/null | sed 's/^/dstat=/'
            fi
          fi
          echo "---END---"
          if [ "$i" -eq 0 ]; then sleep 1; else sleep "$N"; fi
          i=$((i + 1))
        done

        """#
        .replacingOccurrences(of: "__INTERVAL__", with: String(interval))
        .replacingOccurrences(of: "__DOCKER__", with: docker ? "1" : "0")
        .replacingOccurrences(of: "__DOCKER_EVERY__", with: String(dockerEvery))
    }
}
