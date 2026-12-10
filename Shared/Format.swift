import Foundation

enum Format {
    static func percent(_ value: Double?) -> String {
        guard let value else { return "–" }
        return "\(Int(value.rounded()))%"
    }

    /// Binary units, matching what `free -h` and `docker stats` show.
    static func bytes(_ value: Double?) -> String {
        guard let value else { return "–" }
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var amount = value
        var index = 0
        while amount >= 1024, index < units.count - 1 {
            amount /= 1024
            index += 1
        }
        if index >= 3 {
            return String(format: amount >= 100 ? "%.0f %@" : "%.1f %@", amount, units[index])
        }
        return String(format: "%.0f %@", amount, units[index])
    }

    static func pair(_ used: Double?, _ total: Double?) -> String {
        "\(bytes(used)) / \(bytes(total))"
    }

    static func uptime(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "" }
        let days = Int(seconds / 86_400)
        let hours = Int(seconds.truncatingRemainder(dividingBy: 86_400) / 3_600)
        if days > 0 { return "up \(days)d \(hours)h" }
        let minutes = Int(seconds.truncatingRemainder(dividingBy: 3_600) / 60)
        return hours > 0 ? "up \(hours)h \(minutes)m" : "up \(minutes)m"
    }

    static func load(_ load: [Double]?) -> String {
        guard let load, !load.isEmpty else { return "" }
        return load.map { String(format: "%.2f", $0) }.joined(separator: " ")
    }
}
