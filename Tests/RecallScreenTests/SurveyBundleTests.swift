import RecallCore
import Testing

@testable import RecallScreen

@Test func surveyBundleExclusionsMatchPriorPredicate() {
    let long = String(repeating: "a.", count: 130)
    let ids = [
        "", ".", ".child", "Com.App", "com.app.", "com.APP..child", "com.apple",
        "com.app.helper.deep", "com.app.\u{301}child", "com.app\u{301}.child",
        "cafe\u{301}.child", "👩‍💻.child", "x\u{600}.child", "COM.APPLE.SecurityAgent.helper",
        "own", "own.helper", "owner", long + "child",
    ]
    let rows =
        ids.enumerated().map {
            ScreenApp(processID: Int32($0.offset + 1), bundleID: $0.element)
        } + [
            ScreenApp(processID: 91, bundleID: "grandchild", parentProcessID: 90),
            ScreenApp(processID: 90, bundleID: "child", parentProcessID: 89),
            ScreenApp(processID: 89, bundleID: "com.app"),
            ScreenApp(processID: 89, bundleID: "allowed"),
            ScreenApp(processID: 92, bundleID: "child", parentProcessID: 93),
            ScreenApp(processID: 93, bundleID: ""),
        ]
    let ruleSets: [Set<String>] = [
        [], ["", "CoM.ApP", "CAFÉ", "👩‍💻", "x\u{600}", long + "child"], ["a"],
    ]
    for rules in ruleSets {
        var exclusions = ExclusionList.defaults
        exclusions.bundleIDs = rules
        for own: String? in [nil, "", "OWN"] {
            var bundles = exclusions.effectiveBundleIDs.map { $0.lowercased() }
            if let own, !own.isEmpty { bundles.append(own.lowercased()) }
            var expected: Set<Int32> = [93]
            for app in rows {
                let id = app.bundleID.lowercased()
                if !id.isEmpty && bundles.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) {
                    expected.insert(app.processID)
                }
            }
            if expected.contains(89) { expected.formUnion([90, 91]) }
            expected.insert(92)
            let actual = CaptureFilterPlan.leftOut(
                apps: rows,
                exclusions: exclusions,
                ownProcessID: 93,
                ownBundleID: own
            )
            #expect(actual == expected)
        }
    }
}

@Test func surveyBundleRulesKeepDefaultsAndIdentifierBoundaries() {
    let prefix = "com.example.managed."
    let sizes = [255, 256, 257]
    var identifiers = [
        "com.keepassium.intune", "COM.KEEPASSIUM.INTUNE.Helper", "com.keepassium.intunex",
        "prefix.com.keepassium.intune", "com.apple.SecurityAgent.helper",
        "com.apple.SecurityAgentX", "com.kelvin", "com.Kelvin.helper", "com.ending.",
        "com.ending.helper", "com.ending..helper", "com.\u{fffd}", "com.\u{fffd}.helper",
        "com.\u{0001}.child", "com.\r\n.child", "com.A\u{030a}.worker",
    ]
    for n in sizes {
        identifiers.append(prefix + String(repeating: "a", count: n - prefix.utf8.count))
        identifiers.append("a" + String(repeating: ".", count: n - 2) + "b")
        identifiers.append(String(repeating: "a", count: n - 7) + ".helper")
    }
    for rule in ExclusionList.defaults.effectiveBundleIDs.sorted() {
        identifiers.append(contentsOf: [rule, rule + ".helper", rule + "x"])
    }
    let rows = identifiers.enumerated().map {
        ScreenApp(processID: Int32($0.offset + 1), bundleID: $0.element)
    }
    let extra: Set<String> = [
        "com.example.managed", "com.Kelvin", "com.ending.", "com.\u{fffd}", "com.\u{0001}",
        "com.\r\n", "com.Å", "a.", String(repeating: "a", count: 249),
    ]
    for additions in [Set<String>(), extra] {
        var exclusions = ExclusionList.defaults
        exclusions.bundleIDs.formUnion(additions)
        let rules = exclusions.effectiveBundleIDs.map { $0.lowercased() }
        let expected = Set(
            rows.compactMap { app -> Int32? in
                let id = app.bundleID.lowercased()
                return rules.contains { id == $0 || id.hasPrefix($0 + ".") } ? app.processID : nil
            }
        )
        let actual = CaptureFilterPlan.leftOut(
            apps: rows,
            exclusions: exclusions,
            ownProcessID: -1,
            ownBundleID: nil
        )
        #expect(actual == expected)
        #expect(actual.contains(1) && actual.contains(2) && !actual.contains(3))
        #expect(!actual.contains(4) && actual.contains(5) && !actual.contains(6))
    }
}
