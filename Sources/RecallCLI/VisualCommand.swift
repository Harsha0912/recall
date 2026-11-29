import ArgumentParser
import CoreGraphics
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage

/// `recall visual spike` measures what the visual record costs.
struct VisualCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "visual",
        abstract: "Tools for the visual record.",
        subcommands: [VisualSpikeCommand.self, VisualCheckExclusionCommand.self]
    )
}

/// Records for a few minutes into a throwaway folder with a throwaway key,
/// prints frames, bytes and CPU, reads one frame back, then deletes it all.
///
/// It never touches ~/Recall or the Keychain. Without the Screen Recording
/// permission (or with `--synthetic`) it records `SyntheticScreen` instead
/// and says so.
struct VisualSpikeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "spike",
        abstract: "Measure disk and CPU of the visual record in a throwaway folder."
    )

    @Option(help: "How many minutes of screen to record.")
    var minutes: Double = 10

    @Option(help: "Resolution scale: 1.0 for the heavy tier, 0.5 for the light tier.")
    var scale: Double = 1.0

    @Option(help: "Frame rate cap: 1 for the heavy tier, 0.5 for the light tier.")
    var fps: Double = 1.0

    @Flag(help: "Use the synthetic screen even when Screen Recording is allowed.")
    var synthetic = false

    @Flag(help: "Also time Vision text recognition on synthetic frames.")
    var ocr = false

    @Flag(help: "Keep the throwaway folder instead of deleting it.")
    var keep = false

    func validate() throws {
        guard SettingLimits.resolutionScale.contains(scale) else {
            throw ValidationError("--scale must be between 0.1 and 1.")
        }
        guard SettingLimits.maxFramesPerSecond.contains(fps) else {
            throw ValidationError("--fps must be between 0.1 and 5.")
        }
        guard minutes > 0 && minutes <= 120 else {
            throw ValidationError("--minutes must be more than 0 and at most 120.")
        }
    }

    func run() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-visual-spike-\(UUID().uuidString)")
        defer {
            if keep {
                print("Kept \(folder.path)")
            } else {
                try? FileManager.default.removeItem(at: folder)
                print("Deleted \(folder.path)")
            }
        }
        let key = DatabaseKey.random()
        let context = try makeContext(folder: folder, key: key)
        let live = !synthetic && CGPreflightScreenCaptureAccess()
        if !live && !synthetic {
            print("Screen Recording is not allowed for this process, so this run is synthetic.")
        }
        let screen = Self.syntheticScreen(scale: scale)
        let minutes = self.minutes
        let report = try RunLoopWait.run {
            live
                ? try await VisualSpike.runLive(context: context, minutes: minutes)
                : await VisualSpike.runSynthetic(context: context, minutes: minutes, screen: screen)
        }
        report.lines.forEach { print($0) }
        try readOneFrameBack(context: context, key: key, folder: folder)
        if ocr {
            try printOCRCost(screen: screen)
        }
    }

    private func makeContext(folder: URL, key: Data) throws -> CaptureContext {
        let config = RecallConfig(
            dataDirectory: folder,
            visualRecord: VisualRecordSettings(
                enabled: true,
                resolutionScale: scale,
                maxFramesPerSecond: fps
            )
        )
        return CaptureContext(
            config: config,
            hardware: HardwareTier.current(),
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key) }
        )
    }

    /// Proves the read path: decrypt a segment and pull out one frame.
    private func readOneFrameBack(context: CaptureContext, key: Data, folder: URL) throws {
        let reader = FrameReader(
            database: context.database,
            files: try EncryptedFileStore(dataDirectory: folder, key: key)
        )
        guard
            let frame = try context.database.video.frames(from: .distantPast, to: .distantFuture)
                .dropFirst(5).first
        else {
            print("Read back:           no frames to read")
            return
        }
        let image = try RunLoopWait.run { try await reader.image(of: frame) }
        let output = folder.appendingPathComponent("frame.png")
        try FrameReader.writePNG(image, to: output)
        print("Read back:           frame \(frame.id ?? 0) as \(image.width)x\(image.height) PNG")
    }

    private func printOCRCost(screen: SyntheticScreen) throws {
        let frames = (0..<5).compactMap { screen.frame(at: Double($0) * 13, start: Date()) }
        for level in OCRCostProbe.Level.allCases {
            let result = try OCRCostProbe.measure(frames: frames, level: level)
            let average = result.milliseconds.reduce(0, +) / Double(max(1, frames.count))
            print(
                "OCR \(level.rawValue): \(VisualSpikeReport.format(average)) ms per frame, "
                    + "\(result.linesFound) lines, \(result.linesToBlur) to blur"
            )
        }
    }

    /// The main display's pixel size times `scale`.
    static func syntheticScreen(scale: Double) -> SyntheticScreen {
        let mode = CGDisplayCopyDisplayMode(CGMainDisplayID())
        let width = Double(mode?.pixelWidth ?? 3_456) * scale
        let height = Double(mode?.pixelHeight ?? 2_234) * scale
        return SyntheticScreen(width: Int(width) / 2 * 2, height: Int(height) / 2 * 2)
    }
}
