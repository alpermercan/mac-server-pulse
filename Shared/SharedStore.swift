import Foundation

/// Hands the latest snapshot from the app to the widget through the shared App Group container.
enum SharedStore {
    /// Filled in at build time from the `APP_GROUP_ID` build setting (see Config/Base.xcconfig).
    static var groupIdentifier: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "ServerPulseAppGroup") as? String,
              !value.isEmpty, !value.hasPrefix(".") else { return nil }
        return value
    }

    static var snapshotURL: URL? {
        guard let group = groupIdentifier,
              let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group) else { return nil }
        return container.appendingPathComponent("snapshot.json")
    }

    static func write(_ snapshot: Snapshot) {
        guard let url = snapshotURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func read() -> Snapshot? {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(Snapshot.self, from: data)
    }
}
