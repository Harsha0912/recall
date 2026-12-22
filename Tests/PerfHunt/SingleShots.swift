import AppKit
import CoreMedia
import CoreVideo
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallScreen

struct Shot: Sendable {
    var asked: Date
    var kind: String
    var colours: Colours?
    var problem = ""
}

enum SingleShots {
    static let kinds = ["child windows off", "default", "unfiltered"]

    static func shot(
        _ kind: String, filter: SCContentFilter, configuration: SCStreamConfiguration,
        display: CGRect, diary: WindowDiary
    ) async -> Shot {
        let asked = Date()
        return await withCheckedContinuation { reply in
            SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: configuration
            ) { buffer, error in
                var shot = Shot(asked: asked, kind: kind)
                if let image = buffer.flatMap(CMSampleBufferGetImageBuffer) {
                    let regions = RealWatch.regions(at: asked, on: display, diary: diary)
                    shot.colours = RealWatch.colours(in: image, display: display, regions: regions)
                } else {
                    let problem = error as NSError?
                    shot.problem = "\(problem?.domain ?? "none") \(problem?.code ?? 0)"
                }
                reply.resume(returning: shot)
            }
        }
    }

    static func run(label: String, bundleID: String, stopFile: String) async throws -> Bool {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(),
            let browser = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first
        else {
            say("shots \(label): NOT ALLOWED OR NO BROWSER")
            return false
        }
        let survey = CaptureSurvey(exclusions: .defaults, checkedBrowserWindows: true)
        var found: (SCShareableContent, CaptureFilterPlan)?
        for _ in 0..<60 where found == nil {
            let (content, plan) = try await survey.take()
            if plan.isWindowByWindow, plan.shownWindows.count == 1 { found = (content, plan) }
            if found == nil { try await Task.sleep(for: .milliseconds(500)) }
        }
        guard let (content, plan) = found, let display = content.displays.first else {
            say("shots \(label): THE NEW WAY NEVER NAMED JUST ONE WINDOW")
            return false
        }
        let settings = FrameSourceSettings(
            resolutionScale: 0.5, maxFramesPerSecond: 1, exclusions: .defaults
        )
        let filter = content.filter(for: display, plan: plan)
        let everything = SCContentFilter(display: display, excludingWindows: [])
        let scale = Double(filter.pointPixelScale) * settings.resolutionScale
        let width = Int(Double(display.width) * scale)
        let height = Int(Double(display.height) * scale)
        let off = DisplayStream.configuration(
            width: width, height: height, settings: settings, childWindows: false
        )
        let usual = DisplayStream.configuration(
            width: width, height: height, settings: settings, childWindows: true
        )
        guard #available(macOS 14.2, *), !off.includeChildWindows, usual.includeChildWindows
        else {
            say("shots \(label): THE SETTING IS NOT AS EXPECTED")
            return false
        }
        let diary = WindowDiary(processID: browser.processIdentifier)
        say(
            "shots \(label) READY, filter names \(plan.streamProcessIDs.count) apps and window "
                + "\(plan.shownWindows.keys.sorted())"
        )
        var shots: [Shot] = []
        let began = Date()
        while !FileManager.default.fileExists(atPath: stopFile),
            Date().timeIntervalSince(began) < 240
        {
            for (kind, wanted, configuration) in [
                (kinds[0], filter, off), (kinds[1], filter, usual),
                (kinds[2], everything, usual),
            ] {
                shots.append(
                    await shot(
                        kind, filter: wanted, configuration: configuration,
                        display: display.frame, diary: diary
                    )
                )
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        diary.stop()
        return report(label, shots: shots)
    }

    static func report(_ label: String, shots: [Shot]) -> Bool {
        let marks = Marks.read().filter { $0.name.hasPrefix("step-") }
        var leaks = 0
        var controls = 0
        for (index, mark) in marks.enumerated() {
            let end = index + 1 < marks.count ? marks[index + 1].at : Date.distantFuture
            let mine = shots.filter { $0.asked >= mark.at && $0.asked < end }
            var parts: [String] = []
            for kind in kinds {
                let all = mine.filter { $0.kind == kind }
                let good = all.compactMap(\.colours)
                let small = good.filter { !$0.covered.isEmpty }
                let covered = small.count { $0.covered.values.contains { $0 > 0.4 } }
                let green = good.count { $0.newWindow >= Marker.enough }
                let page = good.count { $0.page >= 2_000 }
                if kind == kinds[0] { leaks += covered + green }
                if kind == kinds[1] { controls += covered + green }
                parts.append(
                    "\(kind) \(good.count) of \(all.count) shots, page in \(page), small window "
                        + "open in \(small.count), shown in \(covered), new window in \(green)"
                )
            }
            say("shots \(label) \(mark.name.dropFirst(5)): \(parts.joined(separator: " | "))")
        }
        let failed = Set(shots.filter { $0.colours == nil }.map(\.problem)).sorted()
        say(
            "shots \(label) RESULT single screenshots \(shots.count), hits with child windows off "
                + "\(leaks), hits with the default \(controls), "
                + "\(controls > 0 ? "control works" : "CONTROL SHOWED NOTHING, PROVES NOTHING"), "
                + "failed \(shots.count { $0.colours == nil }) \(failed.joined(separator: ", "))"
        )
        return controls > 0
    }
}
