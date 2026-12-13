import Foundation

public enum DriveForgetList {
    static let fileName = "google-drive-forget"

    public static func add(_ files: [String], in dataDirectory: URL) throws {
        guard !files.isEmpty else { return }
        let url = dataDirectory.appendingPathComponent(fileName)
        let lines = Data(files.map { $0 + "\n" }.joined().utf8)
        guard FileManager.default.fileExists(atPath: url.path) else {
            try lines.write(to: url, options: .atomic)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: lines)
    }

    public static func pending(in dataDirectory: URL) -> Set<String> {
        let url = dataDirectory.appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(text.split(separator: "\n").map(String.init))
    }

    public static func remove(_ handled: Set<String>, in dataDirectory: URL) throws {
        guard !handled.isEmpty else { return }
        let url = dataDirectory.appendingPathComponent(fileName)
        let left = pending(in: dataDirectory).subtracting(handled)
        guard left.isEmpty else {
            try Data(left.sorted().map { $0 + "\n" }.joined().utf8).write(to: url, options: .atomic)
            return
        }
        try? FileManager.default.removeItem(at: url)
    }
}
