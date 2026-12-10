import RecallCore
import RecallKit
import Testing

@Test func captureIntervalAcceptsTheMinimumAndAbove() {
    #expect(CaptureInterval.isValid(UserSettings.minimumCaptureInterval))
    #expect(CaptureInterval.isValid(5))
    #expect(CaptureInterval.isValid(.greatestFiniteMagnitude))
}

@Test func captureIntervalRejectsTooShort() {
    #expect(!CaptureInterval.isValid(UserSettings.minimumCaptureInterval.nextDown))
    #expect(!CaptureInterval.isValid(0))
    #expect(!CaptureInterval.isValid(-1))
}

@Test func captureIntervalRejectsNaNAndInfinity() {
    #expect(!CaptureInterval.isValid(.nan))
    #expect(!CaptureInterval.isValid(-.nan))
    #expect(!CaptureInterval.isValid(.infinity))
    #expect(!CaptureInterval.isValid(-.infinity))
}
