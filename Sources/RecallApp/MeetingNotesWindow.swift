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
        noticed: Date?,
        app: MeetingApp,
        microphoneOnly: Bool,
        soundLost: Bool,
        soundCameLate: Bool,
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
            noticed: noticed,
            microphoneOnly: microphoneOnly,
            soundLost: soundLost,
            soundCameLate: soundCameLate,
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
        window.contentView = NSHostingView(rootView: MeetingNotesView(model: model))
        window.contentMinSize = NSSize(width: 580, height: 480)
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
    private let noticed: Date?
    let microphoneOnly: Bool
    let soundLost: Bool
    let soundCameLate: Bool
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
    var accessLost: (() -> Void)?
    private var context: CaptureContext?
    private var canAccess: (@MainActor () -> Bool)?
    private let isIncomplete: @MainActor () -> Bool
    @Published private(set) var incomplete = false
    @Published private(set) var endsMidSpeech = false
    @Published private(set) var missesSound = false
    var coverageIncomplete: Bool { incomplete || endsMidSpeech }
    static let silentNote =
        "No sound from the browser was recorded, so other people may be missing."
    static let incompleteNote = "Coverage is incomplete. Parts of this call may be missing."
    private var task: Task<Void, Never>?
    private var generation = UUID()

    init(
        context: CaptureContext,
        range: MeetingNotesRange,
        app: MeetingApp,
        board: NSPasteboard = .general,
        noticed: Date? = nil,
        microphoneOnly: Bool = false,
        soundLost: Bool = false,
        soundCameLate: Bool = false,
        isIncomplete: @escaping @MainActor () -> Bool = { false },
        canAccess: @escaping @MainActor () -> Bool
    ) {
        self.board = board
        self.isIncomplete = isIncomplete
        incomplete = isIncomplete()
        self.context = context
        self.range = range
        self.app = app
        self.noticed = noticed
        self.microphoneOnly = microphoneOnly
        self.soundLost = soundLost
        self.soundCameLate = soundCameLate
        self.canAccess = canAccess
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
        missesSound = false
        if !edited { draft.notes = "" }
        loading = true
        status = "Loading permitted transcript…"
        task = Task { [weak self, range, app, microphoneOnly, noticed] in
            do {
                let preview = try await MeetingNotesPreview.load(
                    context: context,
                    range: range,
                    micOnly: microphoneOnly,
                    expectsSound: app == .meet && !microphoneOnly,
                    noticed: noticed
                )
                guard let self, !Task.isCancelled, token == generation, checkAccess() else {
                    return
                }
                lines = preview.lines
                endsMidSpeech = preview.endsMidSpeech
                missesSound = preview.missesSound
                if edited && !previous.isSubset(of: Set(lines.compactMap(\.recordID))) {
                    feedback =
                        "Some quotes are no longer available. Review your edited draft before copying."
                }
                if !edited {
                    draft.notes = MeetingHighlights.draft(
                        lines: preview.lines,
                        partial: preview.partial || !warnings.isEmpty
                    )
                }
                loading = false
                status =
                    (preview.partial
                        ? "Partial preview of the first \(MeetingNotesPreview.limit) segments. "
                        : "")
                    + (lines.isEmpty
                        ? "No permitted transcript found in this preview. Speech may be missing or processing."
                        : "Hidden and boundary-crossing speech is withheld. Refresh for late transcripts.")
            } catch {
                guard let self, !Task.isCancelled, token == generation, checkAccess() else {
                    return
                }
                lines = []
                loading = false
                status = "Transcript unavailable. Refresh to try again."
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

    var source: String {
        if microphoneOnly {
            return
                "Microphone only. \(app.displayName)’s sound wasn’t added, so other people may be missing. May include unrelated speech."
        }
        return app == .meet
            ? "Microphone and sound from every tab in the browser. May include other tabs, another call and unrelated speech."
            : "Microphone and system audio may include unrelated speech."
    }

    var gap: String {
        if soundCameLate {
            return
                "Coverage is incomplete. \(app.displayName)’s sound was on for only part of this call, so other people may be missing."
        }
        return soundLost
            ? "Coverage is incomplete. \(app.displayName)’s sound stopped during this call, so other people may be missing."
            : Self.incompleteNote
    }

    var warnings: [String] {
        (missesSound ? [Self.silentNote] : []) + (coverageIncomplete ? [gap] : [])
    }

    var contextText: String {
        var text = draft.context(range: range, micOnly: microphoneOnly)
        if app == .meet, !microphoneOnly {
            text +=
                "\nSystem audio covers every tab in the browser. Some of it may be from other tabs or another call."
        }
        return ([text] + warnings).joined(separator: "\n")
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
        missesSound = false
        status = ""
        loading = false
    }
}

private struct MeetingNotesView: View {
    @ObservedObject var model: MeetingNotesModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Meeting notes").font(.title2)
                Text(model.app.displayName).font(.headline)
                Text(
                    "\(MeetingNotesRange.stamp(model.range.start)) to \(MeetingNotesRange.stamp(model.range.end))"
                )
                .font(.caption).textSelection(.enabled)
                Text(
                    "Recall asks before closing with edits. Locking, updating or changing hidden apps discards them."
                )
                HStack {
                    Button("Use Calendar Suggestions…") { model.useSuggestions() }.disabled(
                        model.matching
                    )
                    Text(
                        "macOS may ask for full Calendar access. Recall reads matching events to fill empty fields. Invitees are not confirmed attendees or speakers."
                    ).font(.caption)
                }
                TextField("Title", text: $model.draft.title)
                TextField("Names or tags", text: $model.draft.participants)
                if model.draft.usedInvite {
                    Text("Unverified Calendar suggestions included. Review before copying.").font(
                        .caption
                    )
                }
                Text("Draft notes")
                Text(
                    "Recall selects quotes for review. Refresh updates an untouched draft. Your edits take priority."
                )
                .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: Binding(get: { model.draft.notes }, set: { model.editNotes($0) }))
                    .frame(minHeight: 100, maxHeight: 180)
                    .border(.secondary.opacity(0.3))
                Text("Transcript preview").font(.headline)
                Text(
                    model.source
                )
                .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.lines) { line in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(MeetingNotesRange.stamp(line.time)) · \(line.stream)")
                                    .font(.caption.monospacedDigit())
                                    .textSelection(.enabled)
                                    .foregroundStyle(.secondary)
                                Text(line.quote).textSelection(.enabled)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 188)
                ForEach(model.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                }
                Text(model.status).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Refresh") { model.refresh() }.disabled(model.loading)
                    Spacer()
                    Button("Copy Notes") { model.copy(notes: true) }.disabled(model.loading)
                    Button("Copy Meeting Context") { model.copy(notes: false) }
                }
                Text(model.feedback).font(.caption)
                Text(
                    "Copy Meeting Context copies only the interval, labels and instructions. Nothing is sent automatically."
                )
                .font(.caption).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
