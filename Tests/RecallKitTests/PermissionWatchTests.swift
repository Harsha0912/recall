import Testing

@testable import RecallKit

@MainActor
@Test func aPermissionIsReportedOnceEachTimeItArrives() {
    var report = PermissionReport(
        accessibility: .granted,
        screenRecording: .denied,
        microphone: .notAsked
    )
    let watch = PermissionWatch(read: { report })
    var granted: [Set<Permission>] = []
    watch.onGranted = { granted.append($0) }

    #expect(watch.current() == report)
    #expect(watch.current() == report)
    #expect(granted.isEmpty)

    report.microphone = .granted
    #expect(watch.current().microphone == .granted)
    _ = watch.current()
    #expect(granted == [[.microphone]])

    report.microphone = .denied
    _ = watch.current()
    #expect(granted == [[.microphone]])

    report.microphone = .granted
    report.screenRecording = .granted
    _ = watch.current()
    #expect(granted == [[.microphone], [.microphone, .screenRecording]])
}
