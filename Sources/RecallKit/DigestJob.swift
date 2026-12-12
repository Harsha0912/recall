import Foundation
import RecallStorage

public struct DigestJob: Sendable {
    public struct Report: Equatable, Sendable {
        public var written: [String] = []
        public var empty: [String] = []
        public var failed: [String: String] = [:]
        public var stoppedEarly = false

        public var summary: String {
            var parts: [String] = []
            if !written.isEmpty { parts.append("wrote \(written.joined(separator: ", "))") }
            if !empty.isEmpty {
                parts.append("nothing recorded on \(empty.joined(separator: ", "))")
            }
            for (day, message) in failed.sorted(by: { $0.key < $1.key }) {
                parts.append("\(day) failed: \(message)")
            }
            if stoppedEarly { parts.append("stopped early") }
            return parts.isEmpty ? "nothing to do" : parts.joined(separator: "; ")
        }
    }

    private let dataDirectory: URL
    private let writer: DigestWriter
    private let folder: DigestFolder
    private let generator: any DigestGenerating
    private let schedule: DigestSchedule
    private let shouldStop: @Sendable () -> Bool

    public init(
        dataDirectory: URL,
        database: RecallDatabase,
        generator: any DigestGenerating,
        schedule: DigestSchedule,
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) {
        self.dataDirectory = dataDirectory
        folder = DigestFolder(dataDirectory: dataDirectory, calendar: schedule.calendar)
        writer = DigestWriter(database: database, folder: folder, generator: generator)
        self.generator = generator
        self.schedule = schedule
        self.shouldStop = shouldStop
    }

    public func dueDays(now: Date) -> [String] {
        let state = (try? DigestStateFile.read(in: dataDirectory)) ?? DigestState()
        return schedule.dueDays(now: now, written: Set(folder.days()), state: state)
    }

    public func run(now: Date) async -> Report {
        var report = Report()
        for day in dueDays(now: now) {
            if shouldStop() {
                report.stoppedEarly = true
                break
            }
            _ = try? DigestStateFile.update(in: dataDirectory) {
                $0.attempts[day, default: 0] += 1
                $0.prune(before: schedule.oldestKeptDay(now: now))
            }
            do {
                switch try await writer.write(day: day) {
                case .written, .alreadyWritten:
                    report.written.append(day)
                    _ = try? DigestStateFile.update(in: dataDirectory) {
                        $0.written(day: day, at: now)
                    }
                case .nothingRecorded:
                    report.empty.append(day)
                    _ = try? DigestStateFile.update(in: dataDirectory) {
                        $0.skipped[day] = .nothingRecorded
                    }
                }
            } catch {
                if shouldStop() {
                    report.stoppedEarly = true
                    _ = try? DigestStateFile.update(in: dataDirectory) {
                        $0.attempts[day, default: 1] -= 1
                    }
                    break
                }
                let message = String(describing: error)
                report.failed[day] = message
                _ = try? DigestStateFile.update(in: dataDirectory) {
                    $0.failed(day: day, message: message, at: now)
                }
            }
        }
        await generator.stop()
        return report
    }
}
