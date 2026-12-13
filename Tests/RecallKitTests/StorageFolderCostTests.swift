import Darwin
import Foundation
import Testing

@testable import RecallKit

private enum FolderFailure: Error {
    case interrupted
    case setup
    case measurement
}

private func withGeneratedFolder(_ body: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do {
        try manager.createDirectory(
            at: root,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
    } catch {
        throw FolderFailure.setup
    }
    defer {
        do {
            try manager.removeItem(at: root)
            if manager.fileExists(atPath: root.path) {
                Issue.record("Synthetic media folder still exists")
            }
        } catch {
            Issue.record("Could not remove synthetic media folder")
        }
    }
    do {
        try body(root)
    } catch FolderFailure.interrupted {
        throw FolderFailure.interrupted
    } catch {
        throw FolderFailure.measurement
    }
}

private func addMedia(to root: URL, indices: Range<Int>) throws {
    let video = Data(repeating: 7, count: 8192)
    let audio = Data(repeating: 3, count: 1024)
    for index in indices {
        let day = String(format: "2026-01-%02d", index / 500 + 1)
        let isVideo = index.isMultiple(of: 5)
        let kind = isVideo ? "video" : "audio"
        let folder = root.appendingPathComponent("media/\(kind)/\(day)")
        if index % 500 < 2 {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let suffix = isVideo ? "mp4.enc" : "m4a.enc"
        let file = folder.appendingPathComponent("\(index).\(suffix)")
        try (isVideo ? video : audio).write(to: file, options: .withoutOverwriting)
    }
}

private func measureFolder(_ root: URL, count: Int, video: Int64, audio: Int64) throws {
    let expected = StoreSizes(video: video, audio: audio)
    let total = video + audio
    let timer = ContinuousClock()
    var elapsed: [Double] = []
    var cpu: [Double] = []
    for _ in 0..<3 {
        try Task.checkCancellation()
        let start = timer.now
        let before = Darwin.clock()
        let usage = try StorageUsage.measure(dataDirectory: root, database: nil)
        let after = Darwin.clock()
        elapsed.append((timer.now - start) / .seconds(1))
        cpu.append(Double(after - before) / Double(CLOCKS_PER_SEC))
        try #require(usage.sizes == expected)
        try #require(usage.sizes.total == total)
        #expect(usage.perDay == nil)
        var plan = BudgetPlan(
            budget: total,
            sizes: usage.sizes,
            deletesOldText: false,
            textCutoff: .distantPast
        )
        #expect(!plan.isOver)
        plan.budget = total + 1
        #expect(!plan.isOver)
        if total > 0 {
            plan.budget = total - 1
            #expect(plan.isOver)
        }
    }
    print(
        "synthetic files=\(count) videoBytes=\(video) audioBytes=\(audio) totalBytes=\(total)"
            + " elapsedSeconds=\(elapsed) processCPUSeconds=\(cpu)"
    )
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_FOLDER_COST"] == "1"))
func syntheticMediaFolderCostAndBudgetBoundary() throws {
    do {
        try withGeneratedFolder { root in
            try addMedia(to: root, indices: 0..<5)
            throw FolderFailure.interrupted
        }
        Issue.record("Expected an interrupted fixture")
    } catch FolderFailure.interrupted {}

    try withGeneratedFolder { root in
        try measureFolder(root, count: 0, video: 0, audio: 0)
        try addMedia(to: root, indices: 0..<1000)
        try measureFolder(root, count: 1000, video: 1_638_400, audio: 819_200)
        try addMedia(to: root, indices: 1000..<10_000)
        try measureFolder(root, count: 10_000, video: 16_384_000, audio: 8_192_000)
    }
}
