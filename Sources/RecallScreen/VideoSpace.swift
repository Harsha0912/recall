import Foundation
import RecallCore
import RecallStorage

struct VideoSpace: Sendable {
    static let stop: Int64 = 5_000_000_000
    static let resume: Int64 = 6_000_000_000
    static let reserve: Int64 = 1_000_000_000
    static let ancillaryBytes: Int64 = 16 * 1_024 * 1_024

    var interval: Duration = .seconds(5)
    var available: @Sendable (URL) -> Int64? = { folder in
        let values = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    enum Hold: Error, Sendable {
        case low, unknown

        var message: String {
            switch self {
            case .low: "low disk space, video resumes at 6 GB free"
            case .unknown: "cannot check disk space, video resumes after confirming 6 GB free"
            }
        }
    }

    func hold(in directory: URL, recovering: Bool) -> Hold? {
        guard let free = available(directory), free >= 0 else { return .unknown }
        return free < (recovering ? Self.resume : Self.stop) ? .low : nil
    }

    func checkWrite(movieBytes: Int, files: EncryptedFileStore) throws -> Hold? {
        guard let free = available(files.folder.dataDirectory), free >= 0 else {
            throw Hold.unknown
        }
        guard let bytes = files.encryptedBytes(for: movieBytes),
            free - Self.reserve - Self.ancillaryBytes >= bytes
        else { throw Hold.low }
        return free - bytes < Self.stop ? .low : nil
    }

    static func failure(_ error: any Error) -> Hold? {
        if let hold = error as? Hold { return hold }
        if (error as? StorageError)?.isDiskFull == true { return .low }
        let failure = error as NSError
        if failure.domain == NSPOSIXErrorDomain, failure.code == Int(ENOSPC) { return .low }
        if failure.domain == NSCocoaErrorDomain,
            failure.code == CocoaError.fileWriteOutOfSpace.rawValue
        {
            return .low
        }
        return nil
    }
}

struct VideoGap {
    private(set) var hold: VideoSpace.Hold?
    private var since: Date?
    private var ended: Date?
    var unsavedFrames = 0

    mutating func stop(_ reason: VideoSpace.Hold, at now: Date) {
        if hold == nil {
            since = now
            ended = nil
        } else if let since, now < since {
            self.since = now
        }
        hold = reason
    }

    mutating func recovered(at now: Date) {
        if hold != nil { ended = now }
        hold = nil
    }

    var summary: String {
        guard let since else { return "" }
        var line = ", disk space gap from \(since.ISO8601Format())"
        if let ended { line += " to \(ended.ISO8601Format())" }
        if unsavedFrames > 0 {
            let noun = unsavedFrames == 1 ? "frame" : "frames"
            line += ", \(unsavedFrames) buffered \(noun) not saved this session"
        }
        return line
    }
}
