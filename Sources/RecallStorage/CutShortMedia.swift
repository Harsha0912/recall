import Foundation

public struct CutShortMediaReport: Equatable, Sendable {
    public var audioSegments: [Int64] = []
    public var videoSegments: [Int64] = []
    public var errors: [String] = []

    public init() {}

    public var total: Int { audioSegments.count + videoSegments.count }
}

public struct CutShortMedia: Sendable {
    public static let lookBack: TimeInterval = 48 * 60 * 60

    let database: RecallDatabase
    let folder: MediaFolder

    public init(database: RecallDatabase, folder: MediaFolder) {
        self.database = database
        self.folder = folder
    }

    public func discard(now: Date = Date()) throws -> CutShortMediaReport {
        let from = now.addingTimeInterval(-Self.lookBack)
        let farFuture = now.addingTimeInterval(Self.lookBack)
        var report = CutShortMediaReport()
        for segment in try database.audioSegments.segments(from: from, to: farFuture) {
            guard let id = segment.id, isCutShort(segment.file, expected: segment.bytes) else {
                continue
            }
            if try database.audioSegments.delete(id: id) != nil {
                report.audioSegments.append(id)
                remove(segment.file, &report)
            }
        }
        for segment in try database.video.segments(from: from, to: farFuture) {
            guard let id = segment.id, isCutShort(segment.file, expected: segment.bytes) else {
                continue
            }
            if try database.video.deleteSegment(id: id) != nil {
                report.videoSegments.append(id)
                remove(segment.file, &report)
            }
        }
        return report
    }

    func isCutShort(_ relativePath: String, expected: Int) -> Bool {
        guard expected > 0, let url = try? folder.url(for: relativePath),
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size]
                as? Int
        else { return false }
        return size < expected
    }

    private func remove(_ relativePath: String, _ report: inout CutShortMediaReport) {
        do {
            try folder.delete(relativePath)
        } catch {
            report.errors.append("\(relativePath): \(error)")
        }
    }
}
