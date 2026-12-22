import Foundation
import RecallStorage

public struct EarlierRecordingsNote: Equatable, Sendable {
    public static let menuDays = 7

    public let count: Int
    public let since: Date
    public let isDriveOn: Bool

    public init(count: Int, since: Date, isDriveOn: Bool = false) {
        self.count = count
        self.since = since
        self.isDriveOn = isDriveOn
    }

    public static func find(in database: RecallDatabase, dataDirectory: URL) -> Self? {
        let earlier = EarlierHistory(
            database: database,
            folder: MediaFolder(dataDirectory: dataDirectory)
        )
        guard let since = earlier.startedAt, let recordings = try? earlier.recordings() else {
            return nil
        }
        let count = recordings.count(where: \.isPlayable)
        guard count > 0 else { return nil }
        return Self(
            count: count,
            since: since,
            isDriveOn: GoogleDriveSwitch.isOn(in: dataDirectory)
        )
    }

    public var text: String {
        let recordings = count == 1 ? "1 recording" : "\(count) recordings"
        let start = since.formatted(date: .abbreviated, time: .shortened)
        return "\(recordings) from before \(start) \(count == 1 ? "isn’t" : "aren’t") in this "
            + "history, so Recall can’t show \(count == 1 ? "it" : "them"). This happens when "
            + "Recall’s database goes missing and a new one begins."
    }

    public var advice: String {
        let limit =
            isDriveOn
            ? "While Google Drive is on, they stay on this Mac. "
            : "Recall keeps them until your time limit for sound and video. "
        return limit + "If you put back an older recall.db from a backup, Recall deletes the sound "
            + "and video recorded after that backup, so copy the whole data folder first."
    }

    func keepsBackup(from date: Date, now: Date = Date()) -> Bool {
        EarlierHistory.keepsBackup(from: date, startedAt: since, now: now)
    }

    public func showsInMenu(at now: Date = Date()) -> Bool {
        now.timeIntervalSince(since) < Double(Self.menuDays) * 24 * 60 * 60
    }
}
