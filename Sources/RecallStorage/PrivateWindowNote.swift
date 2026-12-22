import Foundation

package struct PrivateWindowNote: Sendable {
    package static let fileName = "private-windows-off-since"
    static let earliest = Date(timeIntervalSince1970: 1_797_897_600)

    private let url: URL

    package init(dataDirectory: URL) {
        url = dataDirectory.appendingPathComponent(Self.fileName)
    }

    package var offSince: Date? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let parts = String(decoding: data, as: UTF8.self).split(separator: " ")
        guard parts.count == 4, let seconds = Double(parts[1]), seconds.isFinite else { return nil }
        let since = Date(timeIntervalSince1970: seconds)
        return since >= Self.earliest && Self.data(for: since) == data ? since : nil
    }

    static func data(for since: Date) -> Data {
        let seconds = since.timeIntervalSince1970
        return Data("\(fileName) \(seconds) \(seconds) end\n".utf8)
    }

    package func clear() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
        }
    }

    package func recordingStarts(
        privateWindows: Bool,
        at now: Date,
        in database: RecallDatabase
    ) throws {
        if privateWindows { return try clear() }
        guard offSince == nil,
            let newest = try? database.video.frame(nearest: .distantFuture)?.capturedAt
                ?? .distantPast
        else { return }
        let since = max(now, newest.addingTimeInterval(1), Self.earliest)
        guard (try? Self.data(for: since).write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
