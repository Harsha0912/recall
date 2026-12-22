import AppKit
import RecallStorage
import SwiftUI

@MainActor
final class MeetingNotesWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var question: NSAlert?
    private var afterQuestion: (@MainActor () -> Void)?
    private var bounds: MeetingNotesRange?
    private let board: NSPasteboard
    private let present: @MainActor (NSWindow) -> Void

    init(
        board: NSPasteboard = .general,
        present: @escaping @MainActor (NSWindow) -> Void = { window in
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    ) {
        self.board = board
        self.present = present
    }

    private func revealIfOpen(_ range: MeetingNotesRange, app: MeetingApp) -> Bool {
        guard let window, let model, model.checkAccess() else { return false }
        if bounds != range || model.app != app {
            guard model.keepOpenForEdits() else { return false }
        }
        present(window)
        return true
    }

    private(set) var model: MeetingNotesModel?
    private var accessTimer: Timer?

    func show(
        context: CaptureContext,
        start: Date,
        end: Date,
        app: MeetingApp,
        isIncomplete: @escaping @MainActor () -> Bool,
        canAccess: @escaping @MainActor () -> Bool
    ) {
        guard canAccess(), let range = MeetingNotesRange(start: start, end: end) else { return }
        if revealIfOpen(range, app: app) { return }
        close()
        bounds = range
        let model = MeetingNotesModel(
            context: context,
            range: range,
            app: app,
            board: board,
            isIncomplete: isIncomplete,
            canAccess: canAccess
        )
        let window = ClosableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isRestorable = false
        window.title = "Recall meeting notes"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingView(rootView: MeetingNotesView(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: 580, height: 620)
        window.setContentSize(NSSize(width: 760, height: 720))
        self.model = model
        self.window = window
        model.accessLost = { [weak self] in self?.close() }
        accessTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.model?.checkCoverage() }
        }
        window.center()
        present(window)
        model.refresh()
    }

    func askBeforeDiscarding(then proceed: @escaping @MainActor () -> Void) {
        guard let window, let model, model.checkAccess(), model.hasUncopiedEdits else {
            proceed()
            return
        }
        afterQuestion = proceed
        if window.isMiniaturized { window.deminiaturize(nil) }
        present(window)
        guard question == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Copy your meeting notes before closing?"
        alert.informativeText =
            "Recall doesn’t save meeting notes. If you don’t copy them, your edits will be lost."
        alert.addButton(withTitle: "Copy Notes")
        alert.addButton(withTitle: "Cancel")
        let discard = alert.addButton(withTitle: "Discard Edits")
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "\u{7F}"
        discard.keyEquivalentModifierMask = .command
        alert.window.preventsApplicationTerminationWhenModal = false
        question = alert
        alert.beginSheetModal(for: window) { [weak self, weak alert] response in
            guard let self, let alert, question === alert else { return }
            alert.window.orderOut(nil)
            answer(response)
        }
    }

    private func answer(_ response: NSApplication.ModalResponse) {
        let proceed = afterQuestion
        question = nil
        afterQuestion = nil
        guard let model, model.checkAccess() else { return }
        switch response {
        case .alertFirstButtonReturn:
            guard model.copy(notes: true) else { return }
        case .alertThirdButtonReturn: break
        default: return
        }
        close()
        guard let proceed else { return }
        RunLoopCall.soon { MainActor.assumeIsolated { proceed() } }
    }

    func close() {
        let sheet = question?.window
        question = nil
        afterQuestion = nil
        if let sheet {
            window?.endSheet(sheet, returnCode: .abort)
            sheet.orderOut(nil)
        }
        bounds = nil
        accessTimer?.invalidate()
        accessTimer = nil
        model?.clear()
        model = nil
        window?.delegate = nil
        window?.contentView = nil
        let previous = window
        window = nil
        previous?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window, let model, model.checkAccess(), model.hasUncopiedEdits else {
            return true
        }
        if question == nil { askBeforeDiscarding {} }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.contentView = nil
        window = nil
        close()
    }
}

private final class ClosableWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" else {
            return super.performKeyEquivalent(with: event)
        }
        performClose(nil)
        return true
    }
}

@MainActor
final class MeetingNotesModel: ObservableObject {
    let range: MeetingNotesRange
    let app: MeetingApp
    @Published var draft = MeetingNotesDraft()
    private var edited = false
    private var copied: (text: String, change: Int)?
    private let board: NSPasteboard

    private var hasEdits: Bool {
        edited || !draft.title.isEmpty || !draft.participants.isEmpty
    }

    var hasUncopiedEdits: Bool {
        let text = draft.export
        guard hasEdits, !text.isEmpty else { return false }
        return copied?.text != text || copied?.change != board.changeCount
    }

    func editNotes(_ text: String) {
        edited = true
        draft.notes = text
    }

    @Published private(set) var feedback = ""
    @Published private(set) var matching = false
    private let reader = MeetingInviteReader()
    private var lookup: Task<Void, Never>?
    @Published private(set) var lines: [MeetingNotesLine] = []
    @Published private(set) var status = ""
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    var accessLost: (() -> Void)?
    private var context: CaptureContext?
    private var canAccess: (@MainActor () -> Bool)?
    private let isIncomplete: @MainActor () -> Bool
    @Published private(set) var incomplete = false
    static let incompleteNote = "Coverage is incomplete. The end of this call may be missing."
    private var task: Task<Void, Never>?
    private var generation = UUID()

    init(
        context: CaptureContext,
        range: MeetingNotesRange,
        app: MeetingApp,
        board: NSPasteboard = .general,
        isIncomplete: @escaping @MainActor () -> Bool = { false },
        canAccess: @escaping @MainActor () -> Bool
    ) {
        self.board = board
        self.isIncomplete = isIncomplete
        incomplete = isIncomplete()
        self.context = context
        self.range = range
        self.app = app
        self.canAccess = canAccess
        draft.occasion = "\(app.displayName), \(range.label)"
    }

    @discardableResult
    func checkAccess() -> Bool {
        guard canAccess?() == true, !draft.usedInvite || reader.authorized else {
            let lost = accessLost
            clear()
            lost?()
            return false
        }
        return true
    }

    func checkCoverage() {
        guard checkAccess(), incomplete != isIncomplete() else { return }
        refresh()
    }

    func refresh() {
        guard checkAccess(), let context else { return }
        incomplete = isIncomplete()
        task?.cancel()
        generation = UUID()
        let token = generation
        let previous = Set(lines.compactMap(\.recordID))
        lines = []
        if !edited { draft.notes = "" }
        loading = true
        failed = false
        status = "Loading transcript…"
        task = Task { [weak self, range, app] in
            do {
                let preview = try await MeetingNotesPreview.load(
                    context: context,
                    range: range,
                    app: app
                )
                guard let self, !Task.isCancelled, token == generation, checkAccess() else {
                    return
                }
                lines = preview.lines
                if edited && !previous.isSubset(of: Set(lines.compactMap(\.recordID))) {
                    feedback =
                        "Some quotes are no longer available. Review your edited draft before copying."
                }
                if !edited {
                    draft.notes = MeetingHighlights.draft(
                        lines: preview.lines,
                        partial: preview.partial || incomplete
                    )
                }
                loading = false
                status =
                    (preview.partial
                        ? "Partial preview of the first \(MeetingNotesPreview.limit) segments. "
                        : "")
                    + (lines.isEmpty
                        ? "Speech may be missing, hidden or still processing. Refresh to look again."
                        : "Leaves out hidden speech and anything cut off at the start or end. Refresh for late speech.")
            } catch {
                guard let self, !Task.isCancelled, token == generation, checkAccess() else {
                    return
                }
                lines = []
                loading = false
                failed = true
                status = "Recall couldn’t read the transcript."
            }
        }
    }

    func useSuggestions() {
        guard checkAccess(), !matching else { return }
        matching = true
        let requested = draft.edits
        feedback = "Checking Calendar…"
        lookup = Task { [weak self, reader, range, app] in
            guard self?.checkAccess() == true, !Task.isCancelled else { return }
            let allowed = await reader.authorizeFromButton()
            guard !Task.isCancelled, self?.checkAccess() == true else { return }
            guard allowed else {
                self?.matching = false
                self?.feedback = "Calendar access is off. You can add a title and names yourself."
                return
            }
            let invite = await reader.match(app: app, start: range.start, end: range.end)
            guard let self, !Task.isCancelled, checkAccess() else { return }
            matching = false
            guard reader.authorized, let invite else {
                feedback = "No unique usable invitation available."
                return
            }
            let previous = draft
            draft.accept(invite, requestedAt: requested)
            feedback =
                draft == previous
                ? "No suggestions for the empty fields."
                : "Check the unverified invitation details before copying."
        }
    }

    var contextText: String {
        let text = draft.context(range: range, app: app)
        return incomplete ? text + "\n" + Self.incompleteNote : text
    }

    @discardableResult
    func copy(notes: Bool) -> Bool {
        guard checkAccess() else { return false }
        let text = notes ? draft.export : contextText
        guard !text.isEmpty else {
            feedback = "Enter a title, labels or notes before copying."
            return false
        }
        let change = board.clearContents()
        guard board.setString(text, forType: .string) else {
            feedback = "Could not write to the clipboard. Try copying again."
            return false
        }
        if notes { copied = (text, change) }
        feedback =
            notes ? "Copied notes and edited fields." : "Copied interval, request and any labels."
        return true
    }

    func keepOpenForEdits() -> Bool {
        guard hasEdits else { return false }
        feedback =
            "Another meeting is ready. Copy your edits and close this draft before opening the next one."
        return true
    }

    func clear() {
        task?.cancel()
        task = nil
        lookup?.cancel()
        lookup = nil
        matching = false
        feedback = ""
        generation = UUID()
        context = nil
        canAccess = nil
        accessLost = nil
        draft = MeetingNotesDraft()
        edited = false
        copied = nil
        lines = []
        status = ""
        loading = false
    }
}

struct MeetingNotesView: View {
    static let leastHeight: CGFloat = 690
    @ObservedObject var model: MeetingNotesModel

    var body: some View {
        GeometryReader { space in
            ScrollView {
                layout.frame(height: max(space.size.height, Self.leastHeight))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var layout: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: PanelMetrics.edge) {
                details
                notes
                transcript
            }
            .padding(PanelMetrics.edge)
            Divider()
            actions
                .padding(.horizontal, PanelMetrics.edge)
                .padding(.vertical, PanelMetrics.gap)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Meeting title", text: $model.draft.title, prompt: Text("Add a title"))
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
            Text("\(model.app.displayName) · \(model.range.label)")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                TextField(
                    "Names or tags",
                    text: $model.draft.participants,
                    prompt: Text("Names or tags")
                )
                .textFieldStyle(.roundedBorder)
                Button("Use Calendar Suggestions…") { model.useSuggestions() }
                    .disabled(model.matching)
            }
            .padding(.top, PanelMetrics.tight)
            note(
                model.draft.usedInvite
                    ? "Filled from an unverified invitation. Check it before copying. Invitees may not have attended or spoken."
                    : "Fills empty fields from a matching event. macOS may ask for full Calendar access. Invitees may not have attended or spoken."
            )
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Notes", "Quotes to check. Refresh won’t replace your edits.")
            TextEditor(text: Binding(get: { model.draft.notes }, set: { model.editNotes($0) }))
                .font(.body)
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 1)
                .padding(.vertical, 8)
                .background(Color(nsColor: .textBackgroundColor), in: field)
                .overlay(field.strokeBorder(Color(nsColor: .separatorColor)))
                .accessibilityLabel("Notes")
        }
        .frame(minHeight: 120, maxHeight: .infinity)
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                heading(
                    "Transcript",
                    model.app == .zoom
                        ? "Microphone only. May include unrelated speech."
                        : "May include unrelated speech."
                )
                Button("Refresh") { model.refresh() }
                    .keyboardShortcut("r")
                    .disabled(model.loading)
            }
            Group {
                if model.loading {
                    ProgressView(model.status).controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.failed {
                    unavailable("Transcript unavailable", "exclamationmark.triangle")
                } else if model.lines.isEmpty {
                    unavailable("No transcript", "waveform")
                } else {
                    lines
                }
            }
            .frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity)
            if model.incomplete {
                Label(MeetingNotesModel.incompleteNote, systemImage: "exclamationmark.triangle")
                    .font(.callout)
            }
        }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: PanelMetrics.gap) {
                            Text(MeetingNotesRange.clock(line.time))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .frame(minWidth: 84, alignment: .leading)
                                .textSelection(.enabled)
                            let track =
                                line.stream == TimelineTrack.microphone.name
                                ? TimelineTrack.microphone : .system
                            Image(systemName: track.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(track.color)
                                .frame(width: 16)
                                .help(line.stream)
                                .accessibilityLabel(line.stream)
                            Text(line.quote).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            note(model.status)
        }
    }

    private var actions: some View {
        HStack(alignment: .center, spacing: PanelMetrics.gap) {
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "Not saved. Recall asks before you close this window or quit from its menu. Locking, sleep, changing hidden apps, deleting history or updating clears these notes without asking."
                )
                if !model.feedback.isEmpty { Text(model.feedback) }
                note(
                    "Copy Meeting Context copies only the time range, names and instructions. Nothing is sent."
                )
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Copy Meeting Context") { model.copy(notes: false) }.fixedSize()
            Button("Copy Notes") { model.copy(notes: true) }
                .fixedSize()
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.loading)
        }
    }

    private var field: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

    private func heading(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            note(detail)
        }
    }

    private func note(_ text: String) -> some View { SettingsNote(text) }

    private func unavailable(_ title: String, _ symbol: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(model.status)
        }
    }
}
