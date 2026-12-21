import AppKit
import CoreTransferable
import RecallKit
import RecallServer
import RecallTestSupport
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import RecallApp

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
        (window.contentView?.accessibilityChildrenInNavigationOrder() ?? []).map { $0 as AnyObject }
    }

    private func text(in window: NSWindow) -> String {
        elements(in: window).compactMap { element in
            let value: (() -> Any?)? = element.accessibilityValue
            return value?() as? String
        }.joined(separator: "\n")
    }

    @Test func welcomeExplainsSharingWithoutAClaudeCommand() {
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
                    runConnect: { false },
                    onSkip: {},
                    onFinish: {}
                )
            )
            let welcome = text(in: window)
            #expect(welcome.contains("encrypts your history on this Mac"))
            #expect(welcome.contains("Backups you set up separately"))
            #expect(welcome.contains("AI apps you connect"))
            #expect(welcome.contains("send results to their providers"))
            #expect(!welcome.contains("unless you connect Claude"))
            #expect(welcome.contains("replaces your user-level Recall entry") == (command != nil))
        }
    }

    @Test func completionOpensTheGuideWithoutConnectingAClient() async throws {
        var actions: [MenuAction] = []
        let window = host(
            OnboardingDoneView(
                shortcut: nil,
                latestSeen: { nil },
                onAction: { actions.append($0) },
                onDone: {}
            )
        )
        let done = text(in: window)
        #expect(done.contains("Recording requested"))
        #expect(done.contains("without AI"))
        #expect(done.contains("compare its answer with a local result"))
        #expect(done.contains("Settings → Diagnostics"))
        let button = try #require(
            elements(in: window).first { element in
                let label: (() -> String?)? = element.accessibilityLabel
                return label?() == FirstSearchCheck.title
            }
        )
        let press: (() -> Bool)? = button.accessibilityPerformPress
        #expect(press?() == true)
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

    @Test func returnSearchesAndEscapeDismissesWithoutOpeningSetup() async throws {
        for (characters, code) in [("\r", UInt16(36)), ("\u{1b}", UInt16(53))] {
            var actions: [MenuAction] = []
            var dismissed = 0
            let window = host(
                OnboardingDoneView(
                    shortcut: "⌥F",
                    latestSeen: { nil },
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
            #expect(actions == (code == 36 ? [.openSearchPage] : []))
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
        #expect(guide.contains("If paused"))
        #expect(guide.contains("second harmless word in TextEdit"))
        #expect(guide.contains("share only the first word"))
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
        let server = MCPServer(
            queries: RecallQueries(
                database: context.database,
                searcher: ServiceSearch(database: context.database, engine: nil),
                control: RecordingControl(dataDirectory: context.dataDirectory),
                dataDirectory: context.dataDirectory
            )
        )
        let initialize = #"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#
        let ready = try #require(await server.handle(Data(initialize.utf8)))
        #expect(String(decoding: ready, as: UTF8.self).contains("capabilities"))
        let request = SearchRequest(query: "velnora")
        let empty = try await fixture.search.results(request)
        #expect(empty.items.isEmpty)
        let before = try await searchTool(server)
        #expect(before.results.isEmpty)

        try fixture.screen(10, app: "TextEdit", text: "velnora meadow")
        try fixture.screen(12, app: "Notes", text: "unrelated sample")
        let result = try await fixture.search.results(request)
        #expect(result.items.count == 1)
        let hit = try #require(result.items.first)
        guard case .screen(let moment) = hit.source else {
            Issue.record("Expected the TextEdit screen result")
            return
        }
        #expect(moment.appName == "TextEdit")
        #expect(hit.time == fixture.start.addingTimeInterval(10))
        let row = SearchPanelRow(item: hit, query: request.query, selected: true)
        #expect(row.summary.contains("velnora meadow"))
        let answer = try await searchTool(server)
        #expect(answer.results.count == 1)
        let match = try #require(answer.results.first)
        #expect(match.app == moment.appName)
        #expect(match.startedAt == hit.time)
        #expect(match.snippet.contains("meadow"))
    }

    private func searchTool(_ server: MCPServer) async throws -> SearchReply {
        let lookup =
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","#
            + #""params":{"name":"search","arguments":{"q":"velnora","limit":5}}}"#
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
