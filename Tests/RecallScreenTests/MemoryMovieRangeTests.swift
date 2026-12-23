import Testing

@testable import RecallScreen

private struct Asked: Sendable {
    var from: Int64
    var current: Int64 = 0
    var length: Int
    var toEnd = false
    var size = 100

    var bytes: Range<Int>? {
        MemoryMovieFrame.bytes(
            from: from,
            current: current,
            length: length,
            toEnd: toEnd,
            of: size
        )
    }
}

@Test(arguments: [false, true])
func theLargestLengthReadsToTheEndOfTheMovie(toEnd: Bool) {
    #expect(Asked(from: 0, length: .max, toEnd: toEnd).bytes == 0..<100)
    #expect(Asked(from: 1, length: .max, toEnd: toEnd).bytes == 1..<100)
    #expect(Asked(from: 100, length: .max, toEnd: toEnd).bytes == 100..<100)
    #expect(Asked(from: 1, current: 40, length: .max, toEnd: toEnd).bytes == 40..<100)
}

@Test(arguments: [0, 1, .max], [false, true])
func aPlaceOutsideTheMovieIsRefused(length: Int, toEnd: Bool) {
    #expect(Asked(from: 101, length: length, toEnd: toEnd).bytes == nil)
    #expect(Asked(from: .max, length: length, toEnd: toEnd).bytes == nil)
    #expect(Asked(from: -1, length: length, toEnd: toEnd).bytes == nil)
    #expect(Asked(from: 0, current: 101, length: length, toEnd: toEnd).bytes == nil)
}

@Test func anEmptyMovieGivesNoBytes() {
    #expect(Asked(from: 0, length: 2, size: 0).bytes == 0..<0)
    #expect(Asked(from: 0, length: .max, toEnd: true, size: 0).bytes == 0..<0)
    #expect(Asked(from: 1, length: 2, size: 0).bytes == nil)
}

@Test func anOrdinaryRequestGetsTheBytesItAskedFor() {
    #expect(Asked(from: 0, length: 2).bytes == 0..<2)
    #expect(Asked(from: 10, length: 20).bytes == 10..<30)
    #expect(Asked(from: 10, current: 15, length: 20).bytes == 15..<30)
    #expect(Asked(from: 10, current: 40, length: 20).bytes == 40..<40)
    #expect(Asked(from: 90, length: 20).bytes == 90..<100)
    #expect(Asked(from: 10, length: 20, toEnd: true).bytes == 10..<100)
}
