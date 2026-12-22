import CoreGraphics
import CoreVideo
import Foundation
import RecallCore
import RecallScreen
import RecallStorage
import Testing

struct VisualTestFolder {
    let folder: URL
    let key = DatabaseKey.random()
    let context: CaptureContext

    init(visualRecord: VisualRecordSettings = VisualRecordSettings()) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-visual-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        let key = key
        context = CaptureContext(
            config: RecallConfig(dataDirectory: folder, visualRecord: visualRecord),
            hardware: .heavy,
            database: try RecallDatabase(
                databaseURL: folder.appendingPathComponent("recall.db"),
                keyStore: InMemoryKeyStore()
            ),
            mediaFiles: LazyMediaFiles {
                try EncryptedFileStore(
                    dataDirectory: folder,
                    key: key,
                    playbackFolder: folder.appendingPathComponent("playback")
                )
            }
        )
    }

    func files() throws -> EncryptedFileStore {
        try EncryptedFileStore(
            dataDirectory: folder,
            key: key,
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    func allFiles() -> [String] {
        let walker = FileManager.default.enumerator(atPath: folder.path)
        var paths: [String] = []
        while let path = walker?.nextObject() as? String {
            var isFolder: ObjCBool = false
            let full = folder.appendingPathComponent(path).path
            if FileManager.default.fileExists(atPath: full, isDirectory: &isFolder),
                !isFolder.boolValue
            {
                paths.append(path)
            }
        }
        return paths.sorted()
    }
}

func moment(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000 + seconds)
}

func squareFrame(x: Int, at seconds: TimeInterval, displayID: UInt32 = 1) -> ScreenFrame {
    let buffer = PixelBuffers.make(width: 320, height: 192) { context in
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: x, y: 40, width: 96, height: 96))
    }
    // swift-format-ignore: NeverForceUnwrap
    return ScreenFrame(pixelBuffer: buffer!, capturedAt: moment(seconds), displayID: displayID)
}

actor FakeFrameSource: FrameSource {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var settings: FrameSourceSettings?
    private var onFrame: (@Sendable (ScreenFrame) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    private var note: String?

    func setLeftOutNote(_ note: String?) {
        self.note = note
    }

    func leftOutNote() -> String? {
        note
    }

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        startCount += 1
        self.settings = settings
        self.onFrame = onFrame
        self.onStop = onStop
    }

    func stopByItself(_ reason: String) {
        onStop?(reason)
    }

    func stop() async {
        stopCount += 1
        onFrame = nil
    }

    func send(_ frame: ScreenFrame) {
        onFrame?(frame)
    }
}

final class FakeFrontWindow: FrontWindowCheck, @unchecked Sendable {
    private let lock = NSLock()
    private var reason: ExclusionReason?

    func set(_ reason: ExclusionReason?) {
        lock.lock()
        defer { lock.unlock() }
        self.reason = reason
    }

    func block(for frame: ScreenFrame) -> FrontWindowBlock? {
        lock.lock()
        defer { lock.unlock() }
        return reason.map { FrontWindowBlock(reason: $0, app: "Google Chrome") }
    }
}

func ledgerWhereNoTimePasses() -> FrameLedger {
    let start = ContinuousClock.now
    return FrameLedger(now: { start }, write: { _ in })
}

struct WaitRanOut: Error {}

func waitUntil(
    within seconds: Double = 180,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if await condition() { return }
    Issue.record("Still waiting after \(seconds) seconds", sourceLocation: sourceLocation)
    throw WaitRanOut()
}
