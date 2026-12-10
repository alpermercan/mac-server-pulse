import Foundation

/// One-off connection test used by the settings window.
enum SSHProbe {
    struct Result {
        var ok: Bool
        var message: String
        /// The failure is an unknown host key, which the user may choose to trust.
        var hostKeyUnknown = false
    }

    static func test(_ server: ServerConfig, acceptNewHostKey: Bool = false) async -> Result {
        let command = #"echo "os=$(uname -sr)"; echo "cores=$(nproc 2>/dev/null)"; if command -v docker >/dev/null 2>&1 && docker ps -q >/dev/null 2>&1; then echo docker=yes; else echo docker=no; fi"#
        let arguments = server.sshArguments(remoteCommand: command, connectTimeout: 8,
                                            acceptNewHostKey: acceptNewHostKey)

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                process.arguments = arguments
                let stdout = Pipe(), stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                process.standardInput = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: Result(ok: false, message: error.localizedDescription))
                    return
                }
                let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)

                // Read stderr in parallel so a chatty stderr can never block stdout.
                var errorData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errorData = stderr.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()
                killer.cancel()

                let output = String(decoding: outputData, as: UTF8.self)
                let errorText = String(decoding: errorData, as: UTF8.self)

                guard process.terminationStatus == 0 else {
                    let message = ServerStream.describe(stderr: errorText, exitCode: process.terminationStatus)
                    continuation.resume(returning: Result(
                        ok: false,
                        message: message,
                        hostKeyUnknown: errorText.contains("Host key verification failed")
                            || errorText.contains("No ED25519 host key is known")
                            || errorText.contains("No RSA host key is known")
                            || errorText.contains("No ECDSA host key is known")))
                    return
                }

                var values: [String: String] = [:]
                for line in output.split(separator: "\n") {
                    let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2 { values[parts[0]] = parts[1] }
                }
                var summary = ["Connected"]
                if let os = values["os"], !os.isEmpty { summary.append(os) }
                if let cores = values["cores"], !cores.isEmpty { summary.append("\(cores) cores") }
                if server.collectDocker {
                    summary.append(values["docker"] == "yes" ? "Docker available" : "no Docker access")
                }
                continuation.resume(returning: Result(ok: true, message: summary.joined(separator: " · ")))
            }
        }
    }
}
