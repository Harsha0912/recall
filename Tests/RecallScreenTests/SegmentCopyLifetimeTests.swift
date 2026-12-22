import Foundation
import RecallStorage
import Testing

@testable import RecallScreen

private struct Segments {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-copy-lifetime-tests-\(UUID().uuidString)")
    let store: EncryptedFileStore

    init() throws {
        store = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    func add(_ name: String, bytes: Int = 10_000) throws -> String {
        let path = "media/video/\(name).mp4.enc"
        try store.write(Data(repeating: 7, count: bytes), at: path)
        return path
    }

    func copies() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: store.playbackFolder.path)) ?? []
    }

    func waitUntilNoCopies() async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !copies().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return copies().isEmpty
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

private func removeInAnotherProcess(_ url: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/rm")
    process.arguments = [url.path]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}

@Test(arguments: [false, true])
func anIdleCopyLastsOnlyAsLongAsItsRecording(anotherProcess: Bool) async throws {
    let segments = try Segments()
    defer { segments.remove() }
    let path = try segments.add("one")
    let cache = DecryptedSegmentCache(idleLifetime: .seconds(600))
    let lease = await cache.acquire(path, from: segments.store)
    _ = try await lease.plaintext.value
    await cache.release(lease, failed: false)
    #expect(segments.copies().count == 1)

    if anotherProcess {
        try removeInAnotherProcess(segments.store.folder.url(for: path))
    } else {
        try segments.store.folder.delete(path)
    }

    #expect(try await segments.waitUntilNoCopies())
    #expect(await cache.plaintextCount == 0)
    let retry = await cache.acquire(path, from: segments.store)
    await #expect(throws: (any Error).self) { try await retry.plaintext.value }
    await cache.release(retry, failed: true)
    #expect(segments.copies().isEmpty)
    #expect(await cache.plaintextCount == 0)
}

@Test func aCopyBeingReadGoesWithItsRecordingAndLateReleasesAreHarmless() async throws {
    let segments = try Segments()
    defer { segments.remove() }
    let first = try segments.add("first")
    let second = try segments.add("second")
    let cache = DecryptedSegmentCache()
    let old = await cache.acquire(first, from: segments.store)
    _ = try await old.plaintext.value
    let current = await cache.acquire(second, from: segments.store)
    let kept = try await current.plaintext.value

    try segments.store.folder.delete(first)

    let deadline = ContinuousClock.now + .seconds(10)
    while segments.copies().count > 1, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(segments.copies() == [kept.lastPathComponent])
    await cache.release(old, failed: true)
    let again = await cache.acquire(second, from: segments.store)
    #expect(try await again.plaintext.value == kept)
    await cache.release(again, failed: false)
    await cache.release(current, failed: false)
    await cache.clear()
    #expect(segments.copies().isEmpty)
}

@Test func deletingAnotherRecordingKeepsTheCopyInUse() async throws {
    let segments = try Segments()
    defer { segments.remove() }
    let shown = try segments.add("shown")
    let other = try segments.add("other")
    let cache = DecryptedSegmentCache()
    let lease = await cache.acquire(shown, from: segments.store)
    let copy = try await lease.plaintext.value
    await cache.release(lease, failed: false)

    try segments.store.folder.delete(other)
    try await Task.sleep(for: .milliseconds(200))

    #expect(segments.copies() == [copy.lastPathComponent])
    let again = await cache.acquire(shown, from: segments.store)
    #expect(try await again.plaintext.value == copy)
    await cache.release(again, failed: false)
    await cache.clear()
}

@Test func aRecordingDeletedAtAnyPointOfARequestLeavesNoCopy() async throws {
    let segments = try Segments()
    defer { segments.remove() }
    let cache = DecryptedSegmentCache(idleLifetime: .seconds(600))
    for round in 0..<150 {
        let path = try segments.add("round-\(round)", bytes: 400_000)
        let store = segments.store
        let deletion = Task.detached {
            try await Task.sleep(for: .microseconds(round * 20))
            try store.folder.delete(path)
        }
        let lease = await cache.acquire(path, from: store)
        let read = await lease.plaintext.result
        await cache.release(lease, failed: (try? read.get()) == nil)
        try await deletion.value
        try #require(try await segments.waitUntilNoCopies(), "round \(round)")
        #expect(await cache.plaintextCount == 0, "round \(round)")
    }
}

@Test func stoppingWaitsForACopyWhoseRecordingWasJustDeleted() async throws {
    let segments = try Segments()
    defer { segments.remove() }
    for round in 0..<16 {
        let path = try segments.add("round-\(round)", bytes: 60_000_000)
        let cache = DecryptedSegmentCache()
        let lease = await cache.acquire(path, from: segments.store)
        let deadline = ContinuousClock.now + .seconds(10)
        while segments.copies().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try segments.store.folder.delete(path)
        try await Task.sleep(for: .milliseconds(3))

        await cache.deleteAll()

        #expect(segments.copies().isEmpty, "round \(round)")
        _ = await lease.plaintext.result
        await cache.release(lease, failed: true)
        #expect(await cache.plaintextCount == 0)
        #expect(segments.copies().isEmpty)
    }
}

@Test func watchingARecordingEndsWithItsCopy() async throws {
    let segments = try Segments()
    defer { segments.remove() }
    let path = try segments.add("one")
    let url = try segments.store.folder.url(for: path).resolvingSymlinksInPath().path
    func openDescriptors() -> Int {
        (0..<getdtablesize()).count { descriptor in
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return false }
            return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
                == url
        }
    }
    let cache = DecryptedSegmentCache()
    for _ in 0..<5 {
        let lease = await cache.acquire(path, from: segments.store)
        _ = try await lease.plaintext.value
        await cache.release(lease, failed: false)
        await cache.clear()
    }

    let deadline = ContinuousClock.now + .seconds(10)
    while openDescriptors() > 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(openDescriptors() == 0)
}
