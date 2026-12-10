import Foundation
import RecallCore
import RecallScreen
import RecallStorage
import Testing

@Test func placeholderFrameRecorderIsASource() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-frames-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .heavy,
        database: try RecallDatabase(
            databaseURL: folder.appendingPathComponent("recall.db"),
            keyStore: InMemoryKeyStore()
        ),
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
        }
    )
    let recorder = FrameRecorder(context: context)

    try await recorder.start()
    await recorder.apply(RecordingState(visualRecordEnabled: false))
    await recorder.stop()

    #expect(recorder.name == "Visual record")
    #expect(context.visualRecord.maxFramesPerSecond == 1.0)
}
