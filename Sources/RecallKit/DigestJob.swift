import Foundation
import RecallStorage

public struct DigestJob: Sendable {
    public struct Report: Equatable, Sendable {
        public var written: [String] = []
        public var kept: [String] = []
        public var empty: [String] = []
        public var dropped: [String] = []
        public var failed: [String: String] = [:]
        public var stoppedEarly = false
        public var problem: String?

        public var summary: String {
            var parts: [String] = []
            if let problem { parts.append(problem) }
            if !written.isEmpty { parts.append("wrote \(written.joined(separator: ", "))") }
            if !kept.isEmpty {
                parts.append("kept existing digest for \(kept.joined(separator: ", "))")
            }
            if !empty.isEmpty {
                parts.append("nothing recorded on \(empty.joined(separator: ", "))")
            }
            if !dropped.isEmpty {
                parts.append("dropped after a delete: \(dropped.joined(separator: ", "))")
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
        folder: DigestFolder,
        generator: any DigestGenerating,
        schedule: DigestSchedule,
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) {
        self.dataDirectory = dataDirectory
        self.folder = folder
        writer = DigestWriter(database: database, folder: folder, generator: generator)
        self.generator = generator
        self.schedule = schedule
        self.shouldStop = shouldStop
    }

    public func dueDays(now: Date) throws -> [String] {
        let state = try DigestStateFile.read(in: dataDirectory)
        return schedule.dueDays(now: now, written: Set(folder.days()), state: state)
    }

    public func run(now: Date) async -> Report {
        var report = Report()
        let due: [String]
        let held: ProcessLock.Held?
        do {
            due = try dueDays(now: now)
            held = try ProcessLock.digestWorker.tryAcquire(in: dataDirectory)
        } catch {
            report.problem = String(describing: error)
            return report
        }
        guard let held else {
            report.problem = DigestFailure.busy.description
            return report
        }
        defer {
            folder.removeLeftovers()
            held.release()
        }
        for day in due {
            if shouldStop() {
                report.stoppedEarly = true
                break
            }
            let early = (try? DigestStateFile.read(in: dataDirectory))?.writtenEarly ?? []
            do {
                try DigestStateFile.update(in: dataDirectory) {
                    $0.attempts[day, default: 0] += 1
                    $0.prune(before: schedule.oldestKeptDay(now: now))
                }
            } catch {
                report.problem = DigestFailure.stateNotSaved(String(describing: error)).description
                break
            }
            do {
                let outcome = try await writer.write(
                    day: day,
                    force: early.contains(day),
                    now: now,
                    shouldStop: shouldStop
                )
                switch outcome {
                case .written:
                    report.written.append(day)
                case .alreadyWritten:
                    report.kept.append(day)
                case .nothingRecorded:
                    report.empty.append(day)
                    _ = try? DigestStateFile.update(in: dataDirectory) {
                        if !$0.isDeleted(day) { $0.skipped[day] = .nothingRecorded }
                    }
                }
            } catch DigestFailure.deletedMeanwhile, DigestFailure.dayDeleted {
                report.dropped.append(day)
            } catch {
                let failure = error as? DigestFailure
                if shouldStop() || failure == .stopped || failure == .settingsChanged {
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
