import Foundation
import Testing

@testable import RecallApp

struct CallReadAgainTests {
    private typealias User = MeetingSignalHardware.SoundUser

    private func sample(_ readings: [[User]?]) -> (snapshot: MeetingSignalSnapshot?, reads: Int) {
        var reads = 0
        let snapshot = MeetingSignalHardware.sample(
            enabled: [.teams],
            access: { nil },
            users: {
                defer { reads += 1 }
                return reads < readings.count ? readings[reads] : nil
            },
            held: { [:] }
        )
        return (snapshot, reads)
    }

    @Test func aReadingThatFailsOnceIsTakenAgain() {
        let player = User(pid: 9, bundle: "com.example.music", input: false, output: true)
        let (snapshot, reads) = sample([nil, [player]])
        #expect(snapshot?.processes.isEmpty == true)
        #expect(reads == 2)
    }

    @Test func aReadingThatFailsTwiceStaysUnclear() {
        let (snapshot, reads) = sample([nil, nil, []])
        #expect(snapshot == nil)
        #expect(reads == 2)
    }

    @Test func anotherProgramWithAnOpenInputIsNotAFailedReading() {
        let caller = User(pid: 9, bundle: "com.example.call", input: true, output: true)
        let first = sample([[caller], []])
        #expect(first.snapshot == nil)
        #expect(first.reads == 1)
        let second = sample([nil, [caller], []])
        #expect(second.snapshot == nil)
        #expect(second.reads == 2)
    }

    @Test func aGoodReadingIsTakenOnce() {
        let (snapshot, reads) = sample([[], nil])
        #expect(snapshot?.processes.isEmpty == true)
        #expect(reads == 1)
    }
}
