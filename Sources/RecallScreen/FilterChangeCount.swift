import Foundation
import RecallCore

struct WindowListing: Equatable, Sendable {
    var owners: [UInt32: Int32] = [:]
    var apps: [Int32: String] = [:]
    var onScreen: Set<Int32> = []
    static func == (lhs: WindowListing, rhs: WindowListing) -> Bool { true }
}

final class FilterChangeCount: @unchecked Sendable {
    static let shared = FilterChangeCount()

    enum Reason: String, CaseIterable, Sendable {
        case leftOutWindowClosed = "left-out window closed"
        case pageAllowed = "browser window allowed again"
        case windowAllowed = "other window allowed again"
        case pageHidden = "browser window already open now left out"
        case windowHidden = "other window already open now left out"
        case newPageLeftOut = "new browser window left out"
        case newWindowLeftOut = "new other window left out"
        case newApp = "new allowed app"
        case appBack = "app back in the list"
        case appLeftOut = "app now left out"
        case ownWindow = "own window"
        case other = "other"
    }

    struct Policy: Sendable {
        let name: String
        let skipsClosed: Bool
        let wait: Duration?
        var remembersApps = false
        var namesOnScreenFor: Duration?
        var lastOnScreen: [Int32: ContinuousClock.Instant] = [:]
        var named: [Int] = []
        var missing = 0
        var shown: [UInt32: CaptureFilterPlan] = [:]
        var waitingSince: [UInt32: ContinuousClock.Instant] = [:]
        var changes: [ContinuousClock.Instant] = []
        var hiding = 0
        var longestWait: Duration = .zero
        var numbersBack = 0

        mutating func step(
            _ target: CaptureFilterPlan, on display: UInt32, at time: ContinuousClock.Instant
        ) {
            var wanted = target
            if let kept = namesOnScreenFor {
                for app in target.listing.onScreen { lastOnScreen[app] = time }
                lastOnScreen = lastOnScreen.filter { target.listing.apps[$0.key] != nil }
                wanted.includedProcessIDs.formIntersection(
                    lastOnScreen.filter { time - $0.value <= kept }.keys
                )
            }
            guard var old = shown[display] else {
                shown[display] = wanted
                return
            }
            if namesOnScreenFor != nil {
                missing +=
                    target.listing.onScreen.intersection(target.includedProcessIDs)
                    .subtracting(old.includedProcessIDs)
                    .filter { old.listing.apps[$0] != nil }.count
                wanted.includedProcessIDs.formUnion(
                    old.includedProcessIDs.intersection(target.includedProcessIDs)
                )
            }
            var goal = wanted
            if skipsClosed {
                let gone = old.exceptedWindowIDs.filter { target.listing.owners[$0] == nil }
                goal.exceptedWindowIDs.formUnion(gone)
                numbersBack +=
                    old.exceptedWindowIDs.filter {
                        old.listing.owners[$0] == nil && target.listing.owners[$0] != nil
                    }.count
            }
            if remembersApps {
                for app in old.includedProcessIDs {
                    let before = old.listing.apps[app]
                    if let now = target.listing.apps[app] {
                        if now != before { old.includedProcessIDs.remove(app) }
                    } else {
                        goal.includedProcessIDs.insert(app)
                        goal.listing.apps[app] = before
                    }
                }
            }
            switch goal.streamChange(from: old) {
            case .none:
                shown[display] = goal
                waitingSince[display] = nil
                return
            case .widens:
                if let wait {
                    let since = waitingSince[display] ?? time
                    waitingSince[display] = since
                    guard time - since >= wait else {
                        old.listing = goal.listing
                        shown[display] = old
                        return
                    }
                    longestWait = max(longestWait, time - since)
                }
            case .tightens:
                hiding += 1
            case .refreshesEvidence:
                break
            }
            if let kept = namesOnScreenFor {
                wanted.includedProcessIDs = target.includedProcessIDs.intersection(
                    lastOnScreen.filter { time - $0.value <= kept }.keys
                )
            }
            shown[display] = wanted
            waitingSince[display] = nil
            changes.append(time)
            named.append(wanted.streamProcessIDs.count)
        }

        func busy(each cost: Duration, until end: ContinuousClock.Instant) -> Duration {
            var total = Duration.zero
            for (index, time) in changes.enumerated() {
                let next = index + 1 < changes.count ? changes[index + 1] : end
                total += min(cost, next - time)
            }
            return total
        }
    }

    private let lock = NSLock()
    private var began: ContinuousClock.Instant?
    private var latest: ContinuousClock.Instant?
    private var surveys = 0
    private var applied = 0
    private var failed = 0
    private var sets: [String: Int] = [:]
    private var reasons: [Reason: Int] = [:]
    private var starts = 0
    private var known: [Int32: String] = [:]
    private var shortLists = 0
    private var shortLived = 0
    private var arrived: [Int32: Int] = [:]
    private var policies = [
        Policy(name: "today", skipsClosed: false, wait: nil),
        Policy(name: "skip closed", skipsClosed: true, wait: nil),
        Policy(name: "wait 2 s to show more", skipsClosed: false, wait: .seconds(2)),
        Policy(name: "wait 5 s to show more", skipsClosed: false, wait: .seconds(5)),
        Policy(name: "wait 10 s to show more", skipsClosed: false, wait: .seconds(10)),
        Policy(name: "skip closed, wait 2 s", skipsClosed: true, wait: .seconds(2)),
        Policy(name: "skip closed, wait 5 s", skipsClosed: true, wait: .seconds(5)),
        Policy(name: "skip closed, wait 10 s", skipsClosed: true, wait: .seconds(10)),
        Policy(name: "remember apps", skipsClosed: false, wait: nil, remembersApps: true),
        Policy(
            name: "skip closed, remember apps", skipsClosed: true, wait: nil, remembersApps: true
        ),
        Policy(
            name: "skip closed, remember apps, wait 2 s", skipsClosed: true, wait: .seconds(2),
            remembersApps: true
        ),
        Policy(name: "name on screen now", skipsClosed: false, wait: nil, namesOnScreenFor: .zero),
        Policy(
            name: "name on screen in 10 min", skipsClosed: false, wait: nil,
            namesOnScreenFor: .seconds(600)
        ),
        Policy(
            name: "name on screen in 60 min", skipsClosed: false, wait: nil,
            namesOnScreenFor: .seconds(3_600)
        ),
        Policy(
            name: "name on screen in 60 min, skip closed", skipsClosed: true, wait: nil,
            namesOnScreenFor: .seconds(3_600)
        ),
    ]

    func started(
        _ plan: CaptureFilterPlan, displays: [UInt32], at time: ContinuousClock.Instant
    ) {
        lock.withLock {
            if began == nil { began = time }
            starts += 1
            known.merge(plan.listing.apps) { $1 }
            for index in policies.indices {
                var first = plan
                if policies[index].namesOnScreenFor != nil {
                    first.includedProcessIDs.formIntersection(plan.listing.onScreen)
                }
                policies[index].waitingSince = [:]
                policies[index].shown = Dictionary(
                    displays.map { ($0, first) }, uniquingKeysWith: { $1 }
                )
            }
        }
    }

    func note(
        _ target: CaptureFilterPlan, shown: [UInt32: CaptureFilterPlan], displays: [UInt32],
        outcome: FilterSync.Outcome, at time: ContinuousClock.Instant
    ) {
        lock.withLock {
            surveys += 1
            latest = time
            let apps = target.listing.apps
            if let old = shown.values.first, apps.count * 2 < old.listing.apps.count {
                shortLists += 1
            }
            for (app, first) in arrived where apps[app] == nil {
                if surveys - first <= 2 { shortLived += 1 }
                arrived[app] = nil
            }
            for app in apps.keys where known[app] == nil { arrived[app] = surveys }
            switch outcome {
            case .applied: applied += 1
            case .failed, .waiting: failed += 1
            case .unchanged, .adopted: break
            }
            for display in displays {
                if let old = shown[display], target.streamChange(from: old) != .none {
                    let found = Self.reasons(from: old, to: target, known: known)
                    for reason in found { reasons[reason, default: 0] += 1 }
                    let key = found.map(\.rawValue).sorted().joined(separator: " + ")
                    sets[key, default: 0] += 1
                }
                for index in policies.indices {
                    policies[index].step(target, on: display, at: time)
                }
            }
            known.merge(apps) { $1 }
        }
    }

    static func reasons(
        from old: CaptureFilterPlan, to new: CaptureFilterPlan, known: [Int32: String] = [:]
    ) -> Set<Reason> {
        var found = Set<Reason>()
        for window in old.exceptedWindowIDs.subtracting(new.exceptedWindowIDs) {
            guard let owner = new.listing.owners[window] else {
                found.insert(.leftOutWindowClosed)
                continue
            }
            guard new.includedProcessIDs.contains(owner) else { continue }
            found.insert(new.browserProcessIDs.contains(owner) ? .pageAllowed : .windowAllowed)
        }
        for window in new.exceptedWindowIDs.subtracting(old.exceptedWindowIDs) {
            let page = new.listing.owners[window].map(new.browserProcessIDs.contains) ?? false
            if old.listing.owners[window] == nil {
                found.insert(page ? .newPageLeftOut : .newWindowLeftOut)
            } else {
                found.insert(page ? .pageHidden : .windowHidden)
            }
        }
        for app in new.streamProcessIDs.subtracting(old.streamProcessIDs) {
            let back = known[app] != nil && known[app] == new.listing.apps[app]
            found.insert(back ? .appBack : .newApp)
        }
        if !new.leftOutProcessIDs.isDisjoint(with: old.includedProcessIDs) {
            found.insert(.appLeftOut)
        }
        if new.ownWindows != old.ownWindows { found.insert(.ownWindow) }
        return found.isEmpty ? [.other] : found
    }

    var lines: [String] {
        lock.withLock {
            guard let began, let latest else { return ["nothing counted"] }
            let minutes = (latest - began) / .seconds(60)
            func text(_ value: Double) -> String { String(format: "%.1f", value) }
            var lines = [
                "minutes \(text(minutes)) starts \(starts) surveys \(surveys) "
                    + "applied \(applied) failed or waiting \(failed) short lists \(shortLists) "
                    + "apps listed at most twice \(shortLived)"
            ]
            for reason in Reason.allCases where reasons[reason] != nil {
                lines.append("reason \(reasons[reason] ?? 0) \(reason.rawValue)")
            }
            for (key, count) in sets.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) {
                lines.append("change \(count) \(key)")
            }
            for policy in policies {
                let shares = [30, 60, 180].map { seconds in
                    let busy = policy.busy(each: .seconds(seconds), until: latest)
                    return "\(seconds)s:\(text(busy / (latest - began) * 100))%"
                }
                lines.append(
                    "policy \(policy.name): \(policy.changes.count) changes, "
                        + "\(policy.hiding) hiding, apps named on average "
                        + "\(policy.named.reduce(0, +) / max(1, policy.named.count)), "
                        + "running app missing \(policy.missing) times, longest wait "
                        + "\(text(policy.longestWait / .seconds(1))) s, numbers back "
                        + "\(policy.numbersBack), busy if each costs \(shares.joined(separator: " "))"
                )
            }
            return lines
        }
    }
}
