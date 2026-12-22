import AppKit
import Foundation
import RecallCore

@testable import RecallScreen

enum FilterCountRuns {
    static func check() -> Bool {
        let app: Int32 = 10
        let browser: Int32 = 11
        let start = ContinuousClock.now
        func plan(
            left: Set<UInt32>, listed: [UInt32: Int32], apps: Set<Int32> = [10, 11],
            leftOut: Set<Int32> = []
        ) -> CaptureFilterPlan {
            var plan = CaptureFilterPlan(includedProcessIDs: apps, exceptedWindowIDs: left)
            plan.browserProcessIDs = apps.intersection([browser])
            plan.leftOutProcessIDs = leftOut
            plan.listing.owners = listed
            for app in apps.union(leftOut) { plan.listing.apps[app] = "app \(app)" }
            return plan
        }
        let base = plan(left: [1], listed: [1: app, 2: browser])
        let steps: [(String, CaptureFilterPlan, Set<FilterChangeCount.Reason>)] = [
            ("same", base, []),
            ("closed", plan(left: [], listed: [2: browser]), [.leftOutWindowClosed]),
            ("page hidden", plan(left: [2], listed: [2: browser]), [.pageHidden]),
            ("page allowed", plan(left: [], listed: [2: browser]), [.pageAllowed]),
            ("new app", plan(left: [], listed: [2: browser], apps: [10, 11, 12]), [.newApp]),
            ("app gone", plan(left: [], listed: [2: browser]), []),
            ("new window", plan(left: [3], listed: [2: browser, 3: app]), [.newWindowLeftOut]),
            ("window closed", plan(left: [], listed: [2: browser]), [.leftOutWindowClosed]),
            ("number back", plan(left: [], listed: [2: browser, 3: app]), []),
            ("short list", plan(left: [], listed: [2: browser, 3: app], apps: [11]), []),
            ("full list", plan(left: [], listed: [2: browser, 3: app]), [.appBack]),
        ]
        var good = true
        var previous = base
        var known = base.listing.apps
        for (name, next, expected) in steps {
            let changed = next.streamChange(from: previous) != .none
            let found =
                changed ? FilterChangeCount.reasons(from: previous, to: next, known: known) : []
            known.merge(next.listing.apps) { $1 }
            if found != expected {
                good = false
                say("countcheck WRONG \(name): \(found.map(\.rawValue).sorted())")
            }
            previous = next
        }
        let expected: [(Bool, Duration?, Bool, Int, Int, Int)] = [
            (false, nil, false, 7, 2, 0), (true, nil, false, 6, 2, 1),
            (true, .seconds(100), false, 2, 2, 1), (false, nil, true, 6, 2, 0),
            (true, nil, true, 5, 2, 1),
        ]
        for (skips, wait, remembers, changes, hiding, back) in expected {
            var policy = FilterChangeCount.Policy(
                name: "", skipsClosed: skips, wait: wait, remembersApps: remembers
            )
            policy.shown = [1: base]
            for (index, step) in steps.enumerated() {
                policy.step(step.1, on: 1, at: start + .seconds(index))
            }
            let found = (policy.changes.count, policy.hiding, policy.numbersBack)
            if found != (changes, hiding, back) {
                good = false
                say("countcheck WRONG policy \(skips) \(remembers) \(String(describing: wait)): \(found)")
            }
        }
        var screen = FilterChangeCount.Policy(
            name: "", skipsClosed: false, wait: nil, namesOnScreenFor: .seconds(5)
        )
        for (index, apps) in [[app], [app], [browser], [app], [], [app]].enumerated() {
            var next = base
            next.listing.onScreen = Set(apps)
            screen.step(next, on: 1, at: start + .seconds(index * 4))
        }
        if screen.changes.count != 1 || screen.named != [2] || screen.missing != 1 {
            good = false
            say("countcheck WRONG on screen: \(screen.changes.count) \(screen.named)")
        }
        say("countcheck \(good ? "OK" : "FAILED")")
        return good
    }

    @MainActor
    static func numbers(_ wanted: Int, seconds: Double) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var seen = Set<Int>()
        var again = 0
        var backwards = 0
        var last = 0
        var first = 0
        let began = Date()
        var made = 0
        while made < wanted, Date().timeIntervalSince(began) < seconds {
            autoreleasepool {
                let window = NSWindow(
                    contentRect: NSRect(x: 40, y: 40, width: 60, height: 40),
                    styleMask: [.borderless], backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.orderFrontRegardless()
                let number = window.windowNumber
                if first == 0 { first = number }
                if !seen.insert(number).inserted { again += 1 }
                if number < last { backwards += 1 }
                last = number
                window.close()
            }
            made += 1
            if made % 200 == 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        say(
            "windownumbers made \(made) first \(first) last \(last) used again \(again) "
                + "went backwards \(backwards) seconds \(f(Date().timeIntervalSince(began)))"
        )
    }
}
