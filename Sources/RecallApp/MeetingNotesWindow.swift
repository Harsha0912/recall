import AppKit
import RecallKit
import RecallStorage
import SwiftUI

@MainActor
final class MeetingNotesWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var question: NSAlert?
    private var afterQuestion: (@MainActor () -> Void)?
    private var asked = Moment.closing
    private var bounds: MeetingNotesRange?
    private let board: NSPasteboard
    private let present: @MainActor (NSWindow) -> Void
    let keeper: MeetingNoteKeeper
    var listChanged: @MainActor () -> Void = {}
    var reopen: @MainActor (MeetingNote) -> Void = { _ in }
    private var deletion: NSAlert?

    init(
        board: NSPasteboard = .general,
        keeper: MeetingNoteKeeper = MeetingNoteKeeper(),
        present: @escaping @MainActor (NSWindow) -> Void = { window in
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    ) {
        self.board = board
        self.keeper = keeper
        self.present = present
        super.init()
        keeper.changed = { [weak self] id, outcome in
            guard let self else { return }
            if model?.noteID == id {
                if outcome == .deleted { close() } else { model?.saved(outcome) }
            }
            switch outcome {
            case .saved, .deleted: listChanged()
            case .failed: break
            }
        }
    }

    private func revealIfOpen(
        _ range: MeetingNotesRange,
        app: MeetingApp,
        note: MeetingNote?
    ) -> Bool {
        guard let window, let model, model.checkAccess() else { return false }
        if model.noteID != note?.id, bounds != range || model.app != app {
            guard holdsUncopiedEdits, model.keepOpenForEdits() else { return false }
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
        note: MeetingNote? = nil,
        isIncomplete: @escaping @MainActor () -> Bool,
        canAccess: @escaping @MainActor () -> Bool
    ) {
        if let note, keeper.isDeleted(note.id) { return }
        guard canAccess(),
            let range = note.flatMap(MeetingNotesRange.init(note:))
                ?? MeetingNotesRange(start: start, end: end)
        else { return }
        if revealIfOpen(range, app: app, note: note) { return }
        close()
        bounds = range
        let note = note.map { given in keeper.waitingNote { $0.id == given.id } ?? given }
        if let note, !keeper.isWaiting(note.id) { keeper.opened(note.id) }
        let model = MeetingNotesModel(
            context: context,
            range: range,
            app: app,
            board: board,
            noticed: noticed,
            microphoneOnly: microphoneOnly,
            soundLost: soundLost,
            soundCameLate: soundCameLate,
            note: note,
            isIncomplete: isIncomplete,
            canAccess: canAccess
        )
        model.keep = { [keeper] in keeper.keep($0, in: context.database) }
        model.askToDelete = { [weak self] in self?.askToDelete(from: context.database) }
        if let note, keeper.isWaiting(note.id) { model.saved(.failed(full: false)) }
        let window = ClosableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isRestorable = false
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.backgroundColor = .textBackgroundColor
        let host = NSHostingView(rootView: MeetingNotesPage(model: model))
        host.sceneBridgingOptions = [.toolbars]
        host.sizingOptions = []
        window.title = "Recall meeting notes"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = host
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

    enum Moment {
        case closing, quitting, refusedQuit
    }

    private var hasUnsavedEdits: Bool {
        guard let model, model.checkAccess(), keeper.isWaiting(model.noteID) else { return false }
        return model.hasUncopiedEdits
    }

    var holdsUncopiedEdits: Bool {
        guard hasUnsavedEdits, !keeper.saveNow() else { return false }
        return hasUnsavedEdits
    }

    private var otherWaitingNote: MeetingNote? {
        keeper.uncopiedNotes.first { $0.id != model?.noteID }
    }

    var blocksUpdates: Bool {
        guard keeper.isWaiting else { return false }
        return otherWaitingNote != nil || model?.hasUncopiedEdits == true
    }

    func refusesToQuit() -> Bool {
        guard !keeper.saveNow() else { return false }
        for other in keeper.uncopiedNotes where !hasUnsavedEdits && other.id != model?.noteID {
            close()
            reopen(other)
        }
        guard hasUnsavedEdits else { return false }
        askBeforeDiscarding(.refusedQuit, isUnsaved: true) {}
        window?.level = .floating
        window?.orderFrontRegardless()
        return true
    }

    func askBeforeDiscarding(
        _ moment: Moment = .closing,
        isUnsaved: Bool = false,
        then proceed: @escaping @MainActor () -> Void
    ) {
        guard let window, isUnsaved || holdsUncopiedEdits else {
            proceed()
            return
        }
        afterQuestion = proceed
        if window.isMiniaturized { window.deminiaturize(nil) }
        present(window)
        if let question {
            word(question, for: moment)
            question.layout()
            return
        }
        let alert = NSAlert()
        word(alert, for: moment)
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

    private func word(_ alert: NSAlert, for moment: Moment) {
        asked = moment
        alert.messageText =
            switch moment {
            case .closing: "Copy your meeting notes before closing?"
            case .quitting: "Copy your meeting notes before quitting Recall?"
            case .refusedQuit: "Recall didn’t quit because of your meeting notes"
            }
        alert.informativeText =
            moment == .refusedQuit
            ? "Recall couldn’t save your latest edits. Copy or discard them, then quit, log out or update again."
            : "Recall couldn’t save your latest edits. If you don’t copy them, they will be lost."
    }

    private func answer(_ response: NSApplication.ModalResponse) {
        let proceed = afterQuestion
        question = nil
        afterQuestion = nil
        window?.level = .normal
        guard let model, model.checkAccess() else { return }
        switch response {
        case .alertFirstButtonReturn:
            guard model.copy(notes: true) else { return }
        case .alertThirdButtonReturn: break
        default: return
        }
        if response == .alertThirdButtonReturn {
            keeper.forget(model.noteID)
        } else if asked != .closing {
            keeper.noteCopied(model.noteID)
        }
        close()
        guard let proceed else { return }
        RunLoopCall.soon { MainActor.assumeIsolated { proceed() } }
    }

    func askToDelete(from database: RecallDatabase) {
        guard let window, let model, model.isStored, model.checkAccess(), question == nil,
            deletion == nil
        else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete these meeting notes?"
        alert.informativeText =
            "This deletes everything on this page from Recall. The call’s recording and transcript stay. "
            + "\(RecentDeleter.olderCopiesNote) This can’t be undone."
        alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete Notes")
        delete.hasDestructiveAction = true
        alert.window.preventsApplicationTerminationWhenModal = false
        deletion = alert
        alert.beginSheetModal(for: window) { [weak self, weak alert] response in
            guard let self, let alert, deletion === alert else { return }
            deletion = nil
            guard response == .alertSecondButtonReturn, let model = self.model,
                model.checkAccess()
            else { return }
            alert.window.orderOut(nil)
            let id = model.noteID
            close()
            let listChanged = listChanged
            keeper.delete(id, from: database, removed: listChanged) { result in
                let message: String
                let details: String
                switch result {
                case .success(let deleted):
                    guard !deleted.backupErrors.isEmpty else { return }
                    message =
                        "Your notes are deleted, but an older copy of the database may still hold them."
                    details = deleted.backupErrors.joined(separator: "\n")
                case .failure(let error):
                    listChanged()
                    message =
                        "Your meeting notes are still saved. Try again from the Meeting Notes menu."
                    details = "\(error)"
                }
                RunLoopCall.soon {
                    MainActor.assumeIsolated {
                        ProblemAlert.show(
                            DeleteDialogs.problemTitle,
                            message: message,
                            details: details
                        )
                    }
                }
            }
        }
    }

    func closeForDeletion(from start: Date? = nil, saves: Bool = true) {
        if start == nil { keeper.forgetForDeletion(from: nil) }
        if saves { keeper.saveNow() }
        keeper.forgetForDeletion(from: start)
        close()
    }

    func close() {
        keeper.saveSoon()
        if let sheet = deletion?.window {
            deletion = nil
            window?.endSheet(sheet, returnCode: .abort)
            sheet.orderOut(nil)
        }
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
        window?.undoManager?.removeAllActions()
        window?.contentView = nil
        let previous = window
        window = nil
        previous?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window, holdsUncopiedEdits else { return true }
        if question == nil { askBeforeDiscarding(isUnsaved: true) {} }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.undoManager?.removeAllActions()
        closing.contentView = nil
        window = nil
        close()
    }
}

private final class ClosableWindow: NSWindow {
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard super.makeFirstResponder(responder) else { return false }
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "w" {
            performClose(nil)
            return true
        }
        guard attachedSheet == nil, let editor = firstResponder as? NSTextView else {
            return super.performKeyEquivalent(with: event)
        }
        switch (flags, key) {
        case (.command, "a"): editor.selectAll(nil)
        case (.command, "c"): editor.copy(nil)
        case (.command, "x"): editor.cut(nil)
        case (.command, "v"): editor.paste(nil)
        case (.command, "z"): editor.undoManager?.undo()
        case ([.command, .shift], "z"): editor.undoManager?.redo()
        default: return super.performKeyEquivalent(with: event)
        }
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
    @Published var draft = MeetingNotesDraft() {
        didSet {
            guard draft != oldValue else { return }
            if feedback == Self.copiedNote { feedback = "" }
            save()
        }
    }
    enum Saving: Equatable {
        case untouched, saving, saved
        case failed(full: Bool)
    }
    private struct Withheld {
        let section: MeetingNotesSection
        let item: MeetingNotesItem
    }
    let noteID: String
    @Published private(set) var saving = Saving.untouched
    @Published private(set) var withheldQuotes = 0
    private(set) var isStored = false
    var keep: (@MainActor (MeetingNote) -> Void)?
    var askToDelete: (@MainActor () -> Void)?
    private var withheld: [Withheld] = [] {
        didSet { if withheldQuotes != withheld.count { withheldQuotes = withheld.count } }
    }
    private var savedOrder: [UUID] = []
    private var last: MeetingNote?
    private var isFilling = false
    private var hasLoaded = false
    private var trustsInvite = false
    private static let copiedNote = "Copied notes and edited fields."
    private static let waitNote = "Still checking the transcript. Copy again in a moment."
    private var edited = false
    private var filled = false
    private var known = Set<Int64>()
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

    func set(_ text: String, for id: UUID, in section: MeetingNotesSection) {
        guard let index = draft.sections[section]?.firstIndex(where: { $0.id == id }),
            draft.sections[section]?[index].text != text
        else { return }
        edited = true
        draft.sections[section]?[index].text = text
    }

    func toggle(_ id: UUID, in section: MeetingNotesSection) {
        guard let index = draft.sections[section]?.firstIndex(where: { $0.id == id }) else {
            return
        }
        edited = true
        draft.sections[section]?[index].done.toggle()
    }

    func add(to section: MeetingNotesSection, after id: UUID? = nil) -> UUID {
        let item = MeetingNotesItem()
        var items = draft.sections[section] ?? []
        let index = items.firstIndex { $0.id == id }.map { $0 + 1 } ?? items.count
        items.insert(item, at: index)
        edited = true
        draft.sections[section] = items
        return item.id
    }

    func removeBlank(_ id: UUID, in section: MeetingNotesSection) -> UUID? {
        guard var items = draft.sections[section],
            let index = items.firstIndex(where: { $0.id == id }), items[index].isBlank
        else { return nil }
        items.remove(at: index)
        edited = true
        draft.sections[section] = items
        return items.isEmpty ? nil : items[max(0, index - 1)].id
    }

    @Published private(set) var feedback = ""
    @Published private(set) var matching = false
    private let reader = MeetingInviteReader()
    private var lookup: Task<Void, Never>?
    @Published private(set) var lines: [MeetingNotesLine] = []
    @Published private(set) var status = ""
    @Published private(set) var loading = false {
        didSet { if !loading, feedback == Self.waitNote { feedback = "" } }
    }
    @Published private(set) var concern: String?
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
    static let withheldNote =
        "Some quotes are left out because they are hidden or no longer available."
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
        note: MeetingNote? = nil,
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
        noteID = note?.id ?? UUID().uuidString
        if let note { open(note) }
    }

    private func open(_ note: MeetingNote) {
        var opened = MeetingNotesDraft(title: note.title, saved: note.content)
        var hidden: [Withheld] = []
        var order: [UUID] = []
        for section in MeetingNotesSection.allCases {
            let lines = note.content.lines.filter {
                MeetingNotesSection(key: $0.section) == section
            }.map(MeetingNotesItem.init)
            order += lines.map(\.id)
            opened.sections[section] = lines.filter { !$0.isUnchangedQuote }
            hidden += lines.filter(\.isUnchangedQuote).map { Withheld(section: section, item: $0) }
        }
        if opened.sections.values.joined().contains(where: { $0.source != nil }) {
            opened.warning = MeetingHighlights.warning(partial: note.content.incomplete)
        }
        isFilling = true
        draft = opened
        isFilling = false
        withheld = hidden
        savedOrder = order
        edited = note.content.edited || note.content.filled
        filled = note.content.filled
        trustsInvite = note.content.usedInvite
        last = note
        isStored = true
        saving = .saved
    }

    private func save(now: Date = Date()) {
        guard !isFilling, hasEdits || last != nil, let keep else { return }
        var content = MeetingNote.Content()
        content.participants = draft.participants
        content.notes = draft.notes
        content.usedInvite = draft.usedInvite
        content.invitedNames = draft.invitedNames
        content.edited = edited
        content.filled = filled
        content.microphoneOnly = microphoneOnly
        content.soundLost = soundLost
        content.incomplete = incomplete
        content.noticed = noticed
        for section in MeetingNotesSection.allCases {
            content.lines += merged(
                draft.sections[section] ?? [],
                with: withheld.filter { $0.section == section }
            ).map { $0.saved(in: section) }
        }
        if let last, last.title == draft.title, last.content == content { return }
        let note = MeetingNote(
            id: noteID,
            app: app.rawValue,
            start: range.start,
            end: range.end,
            createdAt: last?.createdAt ?? now,
            editedAt: max(last?.editedAt ?? now, now),
            title: draft.title,
            content: content
        )
        last = note
        if case .failed = saving {} else { saving = .saving }
        keep(note)
    }

    func saved(_ outcome: MeetingNoteOutcome) {
        switch outcome {
        case .saved:
            isStored = true
            saving = .saved
        case .failed(let full): saving = .failed(full: full)
        case .deleted: break
        }
    }

    private func merged(
        _ shown: [MeetingNotesItem],
        with withheld: [Withheld]
    ) -> [MeetingNotesItem] {
        withheld.reduce(into: shown) { items, held in
            let before = Set(savedOrder.prefix { $0 != held.item.id })
            let previous = items.lastIndex { before.contains($0.id) }
            items.insert(held.item, at: previous.map { $0 + 1 } ?? 0)
        }
    }

    private func reveal(_ lines: [MeetingNotesLine], partial: Bool) {
        let allowed = withheld.filter { held in
            lines.contains { line in
                held.item.source?.time == line.time && held.item.source?.stream == line.stream
                    && held.item.text
                        == line.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !allowed.isEmpty else { return }
        let ids = Set(allowed.map(\.item.id))
        withheld.removeAll { ids.contains($0.item.id) }
        var sections = draft.sections
        for section in MeetingNotesSection.allCases {
            sections[section] = merged(
                sections[section] ?? [],
                with: allowed.filter { $0.section == section }
            )
        }
        isFilling = true
        if draft.warning.isEmpty { draft.warning = MeetingHighlights.warning(partial: partial) }
        draft.sections = sections
        isFilling = false
    }

    @discardableResult
    func checkAccess() -> Bool {
        guard canAccess?() == true, !draft.usedInvite || trustsInvite || reader.authorized else {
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
        if !warnings.isEmpty { warnPartial() }
        task?.cancel()
        generation = UUID()
        let token = generation
        lines = []
        missesSound = false
        concern = nil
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
                let present = Set(lines.compactMap(\.recordID))
                let partial = preview.partial || !warnings.isEmpty
                if edited, filled { reveal(preview.lines, partial: partial) }
                if edited, filled, hasLoaded {
                    let quoted = draft.sections.values.joined().compactMap(\.source?.recordID)
                    if !present.isSuperset(of: quoted) {
                        feedback =
                            "Some quotes are no longer available. Review your edited draft before copying."
                    } else if !present.isSubset(of: known) {
                        feedback = "Your edits were kept. New speech is in the transcript."
                    }
                }
                known = present
                hasLoaded = true
                if !edited || !filled { fill(preview.lines, partial: partial) }
                if partial { warnPartial() }
                loading = false
                status =
                    (preview.partial
                        ? "Partial preview of the first \(MeetingNotesPreview.limit) segments. "
                        : "")
                    + (lines.isEmpty
                        ? "No permitted transcript found in this preview. Speech may be missing or processing."
                        : "Hidden and boundary-crossing speech is withheld. Refresh for late transcripts.")
                concern = preview.partial || lines.isEmpty ? status : nil
            } catch {
                guard let self, !Task.isCancelled, token == generation, checkAccess() else {
                    return
                }
                lines = []
                loading = false
                status = "Transcript unavailable. Refresh to try again."
                concern = status
                if !edited { fill([], partial: false) }
                if !warnings.isEmpty { warnPartial() }
            }
        }
    }

    private func fill(_ lines: [MeetingNotesLine], partial: Bool) {
        let picks = MeetingHighlights.picks(lines: lines)
        let shown = draft.sections
        var sections = Dictionary(grouping: picks) { MeetingNotesSection($0.cue) }
            .mapValues { $0.map(MeetingNotesItem.init) }
        for (section, items) in sections {
            sections[section] = items.map { $0.reusing(shown[section] ?? []) }
        }
        for (section, items) in shown {
            sections[section, default: []] += items.filter { $0.source == nil }
        }
        isFilling = true
        draft.warning = picks.isEmpty ? "" : MeetingHighlights.warning(partial: partial)
        draft.sections = sections
        isFilling = false
        withheld = []
        filled = !picks.isEmpty
    }

    private func warnPartial() {
        guard !draft.warning.isEmpty else { return }
        isFilling = true
        draft.warning = MeetingHighlights.warning(partial: true)
        isFilling = false
    }

    var notices: [String] {
        warnings + (microphoneOnly ? [source] : []) + (concern.map { [$0] } ?? [])
            + (withheldQuotes > 0 && !loading ? [Self.withheldNote] : [])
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
        if notes, loading, filled, !edited {
            feedback = Self.waitNote
            return false
        }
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
            notes ? Self.copiedNote : "Copied interval, request and any labels."
        return true
    }

    func keepOpenForEdits() -> Bool {
        guard hasEdits else { return false }
        feedback =
            "Another meeting is ready. Copy your edits and close this draft before opening the next one."
        return true
    }

    func clear() {
        keep = nil
        askToDelete = nil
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
        filled = false
        known = []
        withheld = []
        savedOrder = []
        last = nil
        isStored = false
        hasLoaded = false
        copied = nil
        concern = nil
        lines = []
        missesSound = false
        status = ""
        loading = false
    }
}
