import Foundation

extension RetentionJob {
    var onlyRecordingsByAge: RetentionJob {
        var job = self
        job.isEarly = false
        job.policy.budgetBytes = nil
        job.policy.textDays = nil
        job.keepsDatabaseCopies = true
        return job
    }

    public static func freeSpace(in folder: URL) -> Int64? {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value
    }
}
