import Foundation
import RecallCore
import RecallKit

enum OnboardingChoice {
    static func start(
        skipped: [Permission],
        isRelease: Bool = false,
        in dataDirectory: URL
    ) throws {
        let before = OnboardingRecord.load(from: dataDirectory)
        try OnboardingRecord(skipped: skipped, isRelease: isRelease ? true : nil)
            .save(in: dataDirectory)
        do {
            try RecordingControl(dataDirectory: dataDirectory).update {
                if before == nil, $0.videoIsUnknown { $0.visualRecordEnabled = true }
                $0.paused = false
            }
        } catch {
            if let before {
                try? before.save(in: dataDirectory)
            } else {
                try? FileManager.default.removeItem(at: OnboardingRecord.url(in: dataDirectory))
            }
            throw error
        }
    }

    static func skip(
        skipped: [Permission],
        firstPauseSaved: Bool,
        in dataDirectory: URL
    ) throws {
        try skip(
            leaving: OnboardingRecord(skipped: skipped),
            firstPauseSaved: firstPauseSaved,
            in: dataDirectory
        )
    }

    static func skip(
        leaving record: OnboardingRecord?,
        firstPauseSaved: Bool,
        in dataDirectory: URL
    ) throws {
        if !firstPauseSaved || OnboardingRecord.load(from: dataDirectory) == nil {
            let control = RecordingControl(dataDirectory: dataDirectory)
            let state = try control.read()
            if !firstPauseSaved || state.pauseIsUnknown || state.pauseIsUnsaved {
                let saved = try control.update { $0.paused = true }
                if saved.videoIsUnknown {
                    _ = try? control.update { $0.visualRecordEnabled = true }
                }
            }
        }
        try? record?.save(in: dataDirectory)
    }
}
