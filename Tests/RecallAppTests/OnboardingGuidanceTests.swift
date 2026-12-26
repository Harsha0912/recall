import AppKit
import CoreTransferable
import RecallKit
import RecallServer
import RecallTestSupport
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import RecallApp

private let allGranted = PermissionReport(
    accessibility: .granted,
    screenRecording: .granted,
    microphone: .granted
)

private let allAllowed = OnboardingAccess(
    report: PermissionReport(
        accessibility: .granted,
        screenRecording: .granted,
        microphone: .granted
    ),
    permissions: Permission.allCases
)

private func access(
    _ accessibility: PermissionState,
    _ screenRecording: PermissionState,
    _ microphone: PermissionState,
    permissions: [Permission] = Permission.allCases
) -> OnboardingAccess {
    OnboardingAccess(
        report: PermissionReport(
            accessibility: accessibility,
            screenRecording: screenRecording,
            microphone: microphone
        ),
        permissions: permissions
    )
}

@MainActor
struct OnboardingGuidanceTests {
    private func host(_ view: some View) -> NSWindow {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: true),
            with: "AXEnhancedUserInterface"
        )
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.contentView = host
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible)
        return window
    }

    private func elements(in window: NSWindow) -> [AnyObject] {
        guard let view = window.contentView else { return [] }
        return elements(below: view, depth: 0)
    }

    private func elements(below parent: AnyObject, depth: Int) -> [AnyObject] {
        guard depth < 12 else { return [] }
        let ordered: (() -> [any NSAccessibilityElementProtocol]?)? =
            parent.accessibilityChildrenInNavigationOrder
        let direct: (() -> [Any]?)? = parent.accessibilityChildren
        let inOrder = (ordered?() ?? []).map { $0 as AnyObject }
        let children = inOrder.isEmpty ? (direct?() ?? []).map { $0 as AnyObject } : inOrder
        return children.flatMap { [$0] + elements(below: $0, depth: depth + 1) }
    }

    private func text(in window: NSWindow) -> String {
        elements(in: window).compactMap { element in
            let value: (() -> Any?)? = element.accessibilityValue
            let role: (() -> NSAccessibility.Role?)? = element.accessibilityRole
            guard role?()?.rawValue == "AXHeading" else { return value?() as? String }
            let label: (() -> String?)? = element.accessibilityLabel
            let title: (() -> String?)? = element.accessibilityTitle
            return [value?() as? String, label?(), title?()].compactMap { $0 }
                .joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private func press(_ title: String, in window: NSWindow) throws {
        let button = try #require(
            elements(in: window).first { element in
                let label: (() -> String?)? = element.accessibilityLabel
                return label?() == title
            }
        )
        let action: (() -> Bool)? = button.accessibilityPerformPress
        #expect(action?() == true)
    }

    @Test func welcomeExplainsSharingAndOffersManualCopyOnlyOnFailure() async throws {
        let model = OnboardingModel(
            loginItem: LoginItem(service: FakeLoginItemService()),
            check: {
                PermissionReport(
                    accessibility: .denied,
                    screenRecording: .denied,
                    microphone: .notAsked
                )
            },
            ask: { _ in Issue.record("Unexpected permission request") },
            openSettings: { _ in Issue.record("Unexpected settings change") }
        )
        for command in [nil, "sample command"] {
            let window = host(
                OnboardingView(
                    model: model,
                    claudeCommand: command,
                    runConnect: { _ in .failed(1) },
                    onSkip: {},
                    onFinish: {}
                )
            )
            let welcome = text(in: window)
            #expect(welcome.contains("encrypts your history on this Mac"))
            #expect(welcome.contains("Backups you set up separately"))
            #expect(welcome.contains("AI apps you connect"))
            #expect(welcome.contains("send results to their providers"))
            #expect(welcome.contains("Quit & Close AI Connections"))
            #expect(welcome.contains("Other copies may remain"))
            #expect(!welcome.contains("unless you connect Claude"))
            #expect(welcome.contains("asks before replacing it") == (command != nil))
            if command != nil {
                try press("Connect", in: window)
                for _ in 0..<80 where !text(in: window).contains("Setup couldn’t finish") {
                    try await Task.sleep(for: .milliseconds(10))
                    window.contentView?.layoutSubtreeIfNeeded()
                }
                let failed = text(in: window)
                #expect(failed.contains("For a new entry only"))
                #expect(failed.contains("Control-click and choose Copy"))
                #expect(!failed.contains("Added to Claude Code"))
            }
        }
    }

    private func spoken(in window: NSWindow) -> [String] {
        elements(in: window).flatMap { element in
            let label: (() -> String?)? = element.accessibilityLabel
            let value: (() -> Any?)? = element.accessibilityValue
            return [label?(), value?() as? String].compactMap { $0 }
        }
    }

    @Test func eachPermissionSaysGrantedOnceAndOnlyWhileItIsOn() async throws {
        var access = PermissionState.denied
        let model = OnboardingModel(
            loginItem: LoginItem(service: FakeLoginItemService()),
            check: {
                PermissionReport(
                    accessibility: access,
                    screenRecording: .denied,
                    microphone: .notAsked
                )
            },
            ask: { _ in Issue.record("Unexpected permission request") },
            openSettings: { _ in Issue.record("Unexpected settings change") }
        )
        let window = host(
            OnboardingView(
                model: model,
                claudeCommand: nil,
                runConnect: { _ in .failed(1) },
                onSkip: {},
                onFinish: {}
            )
        )
        func settle(granted: Int, missing: Int) async throws {
            model.refresh()
            for _ in 0..<80 {
                window.contentView?.layoutSubtreeIfNeeded()
                let words = spoken(in: window)
                if words.filter({ $0.hasSuffix("Granted") }).count == granted,
                    words.filter({ $0 == "Not granted" }).count == missing
                {
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let words = spoken(in: window)
            #expect(words.filter { $0.hasSuffix("Granted") }.count == granted, "\(words)")
            #expect(words.filter { $0 == "Not granted" }.count == missing, "\(words)")
            #expect(!words.contains { $0.contains("Allowed") })
        }
        try await settle(granted: 0, missing: 3)
        access = .granted
        try await settle(granted: 1, missing: 2)
        #expect(spoken(in: window).contains("Accessibility: Granted"))
        #expect(!spoken(in: window).contains("Accessibility: Allow…"))
        access = .denied
        try await settle(granted: 0, missing: 3)
        #expect(spoken(in: window).contains("Accessibility: Allow…"))
    }

    @Test func welcomeReplacesADifferentEntryOnlyAfterAsking() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-welcome-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(#"{"mcpServers":{"recall":{"command":"/Tools/my-recall","args":["mcp"]}}}"#.utf8)
            .write(to: home.appendingPathComponent(".claude.json"))
        let entry = try #require(
            try ClaudeEntry.saved("recall", environment: ["HOME": home.path])
        )
        let model = OnboardingModel(
            loginItem: LoginItem(service: FakeLoginItemService()),
            check: {
                PermissionReport(
                    accessibility: .denied,
                    screenRecording: .denied,
                    microphone: .notAsked
                )
            },
            ask: { _ in Issue.record("Unexpected permission request") },
            openSettings: { _ in Issue.record("Unexpected settings change") }
        )
        let window = host(
            OnboardingView(
                model: model,
                claudeCommand: "sample command",
                runConnect: { $0 == entry ? .added : .different(entry) },
                onSkip: {},
                onFinish: {}
            )
        )
        #expect(!text(in: window).contains("different Recall entry. Nothing"))
        try press("Connect", in: window)
        try await wait(for: "It runs /Tools/my-recall mcp.", in: window)
        #expect(text(in: window).contains("Nothing was changed"))
        #expect(!text(in: window).contains("sample command"))
        try press("Replace Entry", in: window)
        try await wait(for: "Added to Claude Code", in: window)
        #expect(!text(in: window).contains("my-recall"))
    }

    private func draw(_ window: NSWindow, as name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["RECALL_SETUP_PICTURES"],
            let view = window.contentView,
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private func below(_ parent: AnyObject, inOrder: Bool, depth: Int) -> [AnyObject] {
        guard depth < 12 else { return [] }
        let ordered: (() -> [any NSAccessibilityElementProtocol]?)? =
            parent.accessibilityChildrenInNavigationOrder
        let direct: (() -> [Any]?)? = parent.accessibilityChildren
        let children =
            inOrder
            ? (ordered?() ?? []).map { $0 as AnyObject }
            : (direct?() ?? []).map { $0 as AnyObject }
        return children.flatMap { [$0] + below($0, inOrder: inOrder, depth: depth + 1) }
    }

    private func note(_ moment: String, in window: NSWindow) {
        guard let view = window.contentView else { return }
        for (list, inOrder) in [("in order", true), ("direct", false)] {
            let all = below(view, inOrder: inOrder, depth: 0)
            print("PAGE \(moment) \(list): \(all.count) parts")
            for element in all {
                let value: (() -> Any?)? = element.accessibilityValue
                let label: (() -> String?)? = element.accessibilityLabel
                let frame: (() -> NSRect)? = element.accessibilityFrame
                let words = [value?() as? String, label?()].compactMap { $0 }
                guard
                    words.contains(where: { word in
                        ["my-recall", "Added", "Replace Entry", "After setup"]
                            .contains { word.contains($0) }
                    })
                else { continue }
                let place = frame?() ?? .zero
                let kind = String(describing: type(of: element))
                let mark = ObjectIdentifier(element).hashValue % 100_000
                print(
                    "PAGE \(moment) \(list): \(kind) \(mark) at \(Int(place.minX)),\(Int(place.minY)) "
                        + "\(Int(place.width))x\(Int(place.height)): "
                        + words.joined(separator: " / ").prefix(150)
                )
            }
        }
    }

    @Test func theSetupPageAfterReplacingAnEntry() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-welcome-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(#"{"mcpServers":{"recall":{"command":"/Tools/my-recall","args":["mcp"]}}}"#.utf8)
            .write(to: home.appendingPathComponent(".claude.json"))
        let entry = try #require(
            try ClaudeEntry.saved("recall", environment: ["HOME": home.path])
        )
        let model = OnboardingModel(
            loginItem: LoginItem(service: FakeLoginItemService()),
            check: {
                PermissionReport(
                    accessibility: .denied,
                    screenRecording: .denied,
                    microphone: .notAsked
                )
            },
            ask: { _ in Issue.record("Unexpected permission request") },
            openSettings: { _ in Issue.record("Unexpected settings change") }
        )
        let window = host(
            OnboardingView(
                model: model,
                claudeCommand: "sample command",
                runConnect: { $0 == entry ? .added : .different(entry) },
                onSkip: {},
                onFinish: {}
            )
        )
        try press("Connect", in: window)
        try await wait(for: "It runs /Tools/my-recall mcp.", in: window)
        note("before", in: window)
        try draw(window, as: "before")
        try press("Replace Entry", in: window)
        try await wait(for: "Added to Claude Code", in: window)
        let start = ContinuousClock.now
        for moment in [0, 100, 300, 1_000, 2_000, 5_000] {
            try await Task.sleep(until: start + .milliseconds(moment), clock: .continuous)
            window.contentView?.layoutSubtreeIfNeeded()
            note("\(moment) ms", in: window)
            try draw(window, as: "after-\(moment)")
        }
        #expect(text(in: window).contains("Added to Claude Code"))
    }

    @Test func theAppReplacesOnlyTheEntryItShowed() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-app-connect-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent("claude")
        try Data("#!/bin/sh\ntouch \"$HOME/ran\"\nexit 1\n".utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let environment = ["HOME": home.path, "PATH": home.path + ":/usr/bin:/bin"]
        let setup = ClaudeSetup(
            recall: URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall"),
            dataDirectory: home
        )
        func save(_ command: String) throws -> ClaudeEntry {
            try Data("{\"mcpServers\":{\"recall\":{\"command\":\"\(command)\"}}}".utf8)
                .write(to: home.appendingPathComponent(".claude.json"))
            return try #require(try ClaudeEntry.saved("recall", environment: environment))
        }
        let ran = home.appendingPathComponent("ran").path
        let shown = try save("/first")
        let current = try save("/second")

        for reviewed in [nil, shown] {
            #expect(
                setup.connectFromApp(replacing: reviewed, environment: environment)
                    == .different(current)
            )
        }
        #expect(!FileManager.default.fileExists(atPath: ran))
        #expect(
            setup.connectFromApp(replacing: current, environment: environment)
                == .restored(1, copy: nil)
        )
        #expect(FileManager.default.fileExists(atPath: ran))
    }

    @Test func welcomeNotesSayWhereTheOldEntryIs() {
        let copy = URL(fileURLWithPath: "/h/copy.json")
        #expect(
            ClaudeConnection.restored(1, copy: nil).welcomeNote.contains(
                "your old one is still there"
            )
        )
        #expect(ClaudeConnection.restored(0, copy: copy).welcomeNote.contains("in /h/copy.json"))
        #expect(
            ClaudeConnection.lost(1, copy: copy).welcomeNote.hasSuffix(
                #"claude mcp add-json --scope user recall "$(cat '/h/copy.json')""#
            )
        )
    }

    private func wait(for words: String, in window: NSWindow) async throws {
        for _ in 0..<80 where !text(in: window).contains(words) {
            try await Task.sleep(for: .milliseconds(10))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        #expect(text(in: window).contains(words))
    }

    @Test func completionOpensTheGuideWithoutConnectingAClient() async throws {
        var actions: [MenuAction] = []
        let window = host(
            OnboardingDoneView(
                shortcut: { nil },
                latestSeen: { nil },
                access: { allAllowed },
                onAction: { actions.append($0) },
                onDone: {}
            )
        )
        let done = text(in: window)
        #expect(done.contains("Recording requested"))
        #expect(done.contains("without AI"))
        #expect(done.contains("compare its answer with a local result"))
        #expect(done.contains("Settings → Status"))
        try press(FirstSearchCheck.title, in: window)
        for _ in 0..<40 where actions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(actions == [.settings(.aiApps)])
        let settings = SettingsModel(
            login: LoginItem(service: FakeLoginItemService()),
            dataDirectory: FileManager.default.temporaryDirectory,
            usage: { nil },
            handle: { _ in Issue.record("Opening the guide must not request access") }
        )
        guard case .settings(let section) = actions.first else { return }
        settings.present(section, state: MenuState())
        #expect(settings.section == .aiApps)
        #expect(settings.firstSearchExpanded)
        settings.section = .permissions
        settings.section = .aiApps
        #expect(!settings.firstSearchExpanded)
        settings.present(.general, state: MenuState())
        #expect(!settings.firstSearchExpanded)
    }

    private func labels(in window: NSWindow) -> [String] {
        elements(in: window).compactMap { element in
            let label: (() -> String?)? = element.accessibilityLabel
            return label?()
        }
    }

    @Test(arguments: [true, false])
    func theReopenedWindowOffersToStartOnlyWhenSetupIsUnfinished(wasSetUp: Bool) throws {
        var closed = 0
        let model = OnboardingModel(
            loginItem: LoginItem(service: FakeLoginItemService()),
            check: { allGranted },
            endGuide: {},
            isPaused: { true }
        )
        model.isReturning = true
        model.wasSetUp = wasSetUp
        let window = host(
            OnboardingView(
                model: model,
                claudeCommand: nil,
                runConnect: { _ in .failed(127) },
                onSkip: { closed += 1 },
                onFinish: { Issue.record("Nothing may start recording here") }
            )
        )
        let shown = labels(in: window)
        #expect(shown.contains("Start recording") == !wasSetUp)
        #expect(shown.contains("Skip for now") == !wasSetUp)
        #expect(shown.contains("Done") == wasSetUp)
        let words = text(in: window) + shown.joined(separator: "\n")
        #expect(words.contains("Recall is paused.") == wasSetUp)
        try press(wasSetUp ? "Done" : "Skip for now", in: window)
        #expect(closed == 1)
    }

    @Test func theFinishScreenSaysWhenNothingCanBeRecorded() async throws {
        var actions: [MenuAction] = []
        let window = host(
            OnboardingDoneView(
                shortcut: { nil },
                latestSeen: { nil },
                access: { access(.denied, .denied, .notAsked) },
                onAction: { actions.append($0) },
                onDone: {}
            )
        )
        let done = text(in: window)
        #expect(done.contains("Recall can’t record yet"))
        #expect(!done.contains("Recording requested"))
        #expect(done.contains(OnboardingAccess.reopenNote))
        #expect(!done.contains("Settings → Status"))
        for permission in Permission.allCases {
            #expect(done.contains(OnboardingAccess.line(for: permission)))
            #expect(OnboardingAccess.line(for: permission).hasPrefix(permission.title))
        }
        try press("Review Permissions…", in: window)
        for _ in 0..<40 where actions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(actions == [.settings(.permissions)])
    }

    @Test func setupExplainsTheScreenQuestionFromMacOS15On() throws {
        func question(_ major: Int) -> String? {
            OnboardingAccess.screenQuestion(
                on: OperatingSystemVersion(majorVersion: major, minorVersion: 8, patchVersion: 3)
            )
        }
        #expect(question(14) == nil)
        let sentence = try #require(question(15))
        #expect(question(26) == sentence)
        #expect(sentence.contains("“bypass the system private window picker”"))
        #expect(sentence.contains("comes from macOS"))
        func welcome(_ screen: PermissionState, _ question: String?) -> String {
            let model = OnboardingModel(
                loginItem: LoginItem(service: FakeLoginItemService()),
                check: {
                    PermissionReport(
                        accessibility: .granted,
                        screenRecording: screen,
                        microphone: .granted
                    )
                },
                endGuide: {}
            )
            return text(
                in: host(
                    OnboardingView(
                        model: model,
                        claudeCommand: nil,
                        runConnect: { _ in .failed(1) },
                        onSkip: {},
                        onFinish: {},
                        screenQuestion: question
                    )
                )
            )
        }
        let shown = welcome(.granted, sentence)
        #expect(shown.components(separatedBy: sentence).count == 2)
        #expect(!welcome(.denied, sentence).contains(sentence))
        #expect(!welcome(.granted, nil).contains("private window picker"))
        func done(_ access: OnboardingAccess, _ question: String?) -> String {
            text(
                in: host(
                    OnboardingDoneView(
                        shortcut: { nil },
                        latestSeen: { nil },
                        access: { access },
                        onAction: { _ in },
                        onDone: {},
                        screenQuestion: question
                    )
                )
            )
        }
        #expect(!done(allAllowed, sentence).contains("private window picker"))
        #expect(done(access(.granted, .denied, .granted), sentence).contains(sentence))
        #expect(!done(access(.granted, .denied, .granted), nil).contains("window picker"))
    }

    @Test func setupSaysWhatEachPermissionRecords() throws {
        func step(_ permission: Permission) -> OnboardingStep {
            OnboardingStep(permission: permission, state: .denied)
        }
        #expect(step(.screenRecording).why.contains("off until you turn it on in Settings"))
        #expect(step(.microphone).why.contains("yours and other people’s"))
        for permission in PermissionGuide.guided {
            #expect(step(permission).note?.contains("macOS may ask for your password") == true)
        }
        #expect(OnboardingAccess.line(for: .screenRecording).contains("optional call sound"))
        #expect(OnboardingAccess.line(for: .microphone).contains("speech it hears"))
        #expect(!MenuBarHint.welcomeLine.contains("recall command"))
        #expect(MenuBarHint.welcomeLine.contains("once Recall is recording, close this window"))
    }

    @Test func theFinishScreenNamesAShortcutThatArrivesLate() async throws {
        var shortcut: String?
        var polls = 0
        let window = host(
            OnboardingDoneView(
                shortcut: { shortcut },
                latestSeen: {
                    polls += 1
                    return nil
                },
                access: { allAllowed },
                onAction: { _ in },
                onDone: {}
            )
        )
        for _ in 0..<500 where polls == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(polls > 0)
        #expect(!text(in: window).contains("in any app to search"))
        shortcut = "⌥F"
        for _ in 0..<1000 where !text(in: window).contains("Press ⌥F in any app to search.") {
            try await Task.sleep(for: .milliseconds(10))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        #expect(text(in: window).contains("Press ⌥F in any app to search."))
    }

    @Test func theFinishScreenNamesOnlyWhatIsMissing() {
        func shown(_ access: OnboardingAccess) -> String {
            text(
                in: host(
                    OnboardingDoneView(
                        shortcut: { nil },
                        latestSeen: { nil },
                        access: { access },
                        onAction: { _ in },
                        onDone: {}
                    )
                )
            )
        }
        let partly = shown(access(.denied, .granted, .granted))
        #expect(partly.contains("Recording requested"))
        #expect(partly.contains(OnboardingAccess.line(for: .accessibility)))
        #expect(!partly.contains(OnboardingAccess.line(for: .microphone)))
        #expect(!partly.contains(OnboardingAccess.reopenNote))
        #expect(!partly.contains("Settings → Status"))
        let noScreen = shown(access(.granted, .denied, .granted))
        #expect(noScreen.contains(OnboardingAccess.reopenNote))
        #expect(noScreen.contains("Settings → Status"))
        #expect(!shown(allAllowed).contains("Access needed"))
        let noMicrophone = access(
            .granted,
            .granted,
            .denied,
            permissions: Permission.requestable(omittingMicrophone: true)
        )
        #expect(noMicrophone == allAllowed)
    }

    @Test func theFinishScreenFollowsAccessGivenLater() async throws {
        var current = access(.denied, .denied, .notAsked)
        var polls = 0
        let view = OnboardingDoneView(
            shortcut: { nil },
            latestSeen: {
                polls += 1
                return nil
            },
            access: { current },
            onAction: { _ in },
            onDone: {}
        )
        let window = host(view)
        for _ in 0..<500 where polls == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(polls > 0)
        #expect(text(in: window).contains("Recall can’t record yet"))
        current = allAllowed
        for _ in 0..<1000 where text(in: window).contains("Access needed") {
            try await Task.sleep(for: .milliseconds(10))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        #expect(text(in: window).contains("Recording requested"))
        #expect(!text(in: window).contains("Access needed"))
    }

    @Test func returnSearchesAndEscapeDismissesWithoutOpeningSetup() async throws {
        let nothing = access(.denied, .denied, .notAsked)
        for (characters, code, shown, wanted) in [
            ("\r", UInt16(36), allAllowed, [MenuAction.openSearchPage]),
            ("\r", UInt16(36), nothing, [.settings(.permissions)]),
            ("\r", UInt16(36), access(.denied, .granted, .granted), [.openSearchPage]),
            ("\u{1b}", UInt16(53), allAllowed, []),
            ("\u{1b}", UInt16(53), nothing, []),
        ] {
            var actions: [MenuAction] = []
            var dismissed = 0
            let window = host(
                OnboardingDoneView(
                    shortcut: { "⌥F" },
                    latestSeen: { nil },
                    access: { shown },
                    onAction: { actions.append($0) },
                    onDone: { dismissed += 1 }
                )
            )
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: code
                )
            )
            #expect(window.performKeyEquivalent(with: event))
            for _ in 0..<40 where actions.isEmpty && dismissed == 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(actions == wanted)
            #expect(dismissed == (code == 53 ? 1 : 0))
        }
    }

    @Test func theAgentAttachmentIncludesSetupAndAFreshTest() async throws {
        let guide = FirstSearchCheck.agentInstructions
        #expect(guide.contains("If Recall search is missing"))
        #expect(guide.contains("local search only"))
        #expect(guide.contains("Never ask for passwords"))
        #expect(guide.contains("Ask before connecting or searching"))
        #expect(guide.contains("existing approved remote connection"))
        #expect(guide.contains("custom, conflicting or unreadable entries alone"))
        #expect(guide.contains("start a fresh Claude Code or Codex CLI session"))
        #expect(guide.contains("If paused"))
        #expect(guide.contains("second harmless word in TextEdit"))
        #expect(guide.contains("share only the first word"))
        #expect(guide.contains("mode=keyword, kind=screen, app=TextEdit, since=5m, limit=1"))
        #expect(guide.contains("stop without searching"))
        #expect(guide.contains("authentication or a session alone cannot verify an answer"))
        #expect(!guide.contains("velnora"))
        #expect(!guide.contains("meadow"))
        if #available(macOS 15.2, *) {
            let data = try await guide.exported(as: .utf8PlainText)
            #expect(data == Data(guide.utf8))
        }
    }

    @Test func anInitializedSessionNeedsAResultMatchingLocalSearch() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let context = fixture.context
        let folder = context.dataDirectory.resolvingSymlinksInPath()
        let registration = UUID()
        try JSONEncoder().encode(registration).write(
            to: folder.appendingPathComponent("mcp-codex.json")
        )
        let receipt = folder.appendingPathComponent("mcp-codex-initialized.json")
        let server = MCPServer(
            queries: RecallQueries(
                database: context.database,
                searcher: ServiceSearch(database: context.database, engine: nil),
                control: RecordingControl(dataDirectory: context.dataDirectory),
                dataDirectory: context.dataDirectory
            ),
            activity: MCPActivity(dataDirectory: folder, registration: registration)
        )
        let initialize =
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","#
            + #""params":{"clientInfo":{"name":"codex"}}}"#
        let ready = try #require(await server.handle(Data(initialize.utf8)))
        #expect(String(decoding: ready, as: UTF8.self).contains("capabilities"))
        #expect(!FileManager.default.fileExists(atPath: receipt.path))
        let initialized = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
        _ = await server.handle(Data(initialized.utf8))
        #expect(FileManager.default.fileExists(atPath: receipt.path))
        let request = SearchRequest(
            query: "velnora",
            mode: .keyword,
            kind: .screen,
            app: "TextEdit",
            since: Date.now.addingTimeInterval(-300),
            limit: 1
        )
        let time = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) - 15)
        let offset = time.timeIntervalSince(fixture.start)
        try fixture.screen(offset - 600, app: "TextEdit", text: "velnora earlier")
        try fixture.screen(offset + 3, app: "Notes", text: "velnora elsewhere")
        let empty = try await fixture.search.results(request)
        #expect(empty.items.isEmpty)
        let before = try await searchTool(server)
        #expect(before.results.isEmpty)

        try fixture.screen(offset, app: "TextEdit", text: "velnora meadow")
        let result = try await fixture.search.results(request)
        #expect(result.items.count == 1)
        let hit = try #require(result.items.first)
        guard case .screen(let moment) = hit.source else {
            Issue.record("Expected the TextEdit screen result")
            return
        }
        #expect(moment.appName == "TextEdit")
        #expect(hit.time == time)
        let row = SearchPanelRow(item: hit, query: request.query, selected: true)
        #expect(row.summary.contains("velnora meadow"))
        let answer = try await searchTool(server)
        #expect(answer.mode == .keyword)
        #expect(answer.results.count == 1)
        let match = try #require(answer.results.first)
        #expect(match.app == moment.appName)
        #expect(match.startedAt == hit.time)
        #expect(match.snippet.contains("meadow"))
    }

    private func searchTool(_ server: MCPServer) async throws -> SearchReply {
        let lookup =
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","#
            + #""params":{"name":"search","arguments":{"q":"velnora","mode":"keyword","#
            + #""kind":"screen","app":"TextEdit","since":"5m","limit":1}}}"#
        let raw = try #require(await server.handle(Data(lookup.utf8)))
        let reply = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SearchReply.self, from: Data(text.utf8))
    }
}
