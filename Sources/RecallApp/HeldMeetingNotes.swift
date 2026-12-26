import Foundation

struct HeldMeetingNotes: Equatable {
    private(set) var draft: MeetingNotesDraft
    private var unchanged: Set<UUID>
    let filled: Bool
    let leftOutInvite: Bool
    let leftOutQuotes: Bool

    init(
        _ shown: MeetingNotesDraft,
        waitingFor earlier: Self?,
        filled: Bool,
        leftOutInvite: Bool = false,
        leftOutQuotes: Bool = false
    ) {
        draft = shown
        unchanged = earlier?.unchanged ?? []
        self.filled = filled
        draft.dropInvite(keepingEdits: true)
        self.leftOutInvite =
            leftOutInvite || earlier?.leftOutInvite == true || draft.title != shown.title
            || draft.participants != shown.participants
        self.leftOutQuotes = leftOutQuotes || earlier?.leftOutQuotes == true
        for section in MeetingNotesSection.allCases {
            var items: [MeetingNotesItem] = []
            for var item in shown.sections[section] ?? [] {
                if let source = item.source {
                    if item.text == source.quote {
                        unchanged.insert(item.id)
                        item.text = ""
                    }
                    item.source = source.saying("")
                }
                items.append(item)
            }
            if let earlier { items = earlier.placing(earlier.quotes(in: section), in: items) }
            draft.sections[section] = items
        }
    }

    var hasQuotes: Bool { MeetingNotesSection.allCases.contains { !quotes(in: $0).isEmpty } }

    private func quotes(in section: MeetingNotesSection) -> [MeetingNotesItem] {
        (draft.sections[section] ?? []).filter { $0.source != nil }
    }

    func typed(calendarAllowed: Bool) -> MeetingNotesDraft {
        var typed = draft
        if !calendarAllowed { typed.dropInvite(keepingEdits: false) }
        typed.sections = typed.sections.mapValues { $0.filter { $0.source == nil } }
        return typed
    }

    func leavesOutInvite(calendarAllowed: Bool) -> Bool {
        let typed = typed(calendarAllowed: calendarAllowed)
        return leftOutInvite || typed.title != draft.title
            || typed.participants != draft.participants
    }

    func quotes(allowedBy lines: [MeetingNotesLine], in section: MeetingNotesSection)
        -> [MeetingNotesItem]
    {
        quotes(in: section).compactMap { held in
            guard let source = held.source,
                let line = lines.first(where: {
                    $0.recordID == source.recordID && $0.time == source.time
                        && $0.stream == source.stream
                })
            else { return nil }
            let quote = line.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            var item = held
            item.source = source.saying(quote)
            if unchanged.contains(item.id) { item.text = quote }
            return item
        }
    }

    func hidesQuotes(allowedBy lines: [MeetingNotesLine]) -> Bool {
        leftOutQuotes
            || MeetingNotesSection.allCases.contains {
                quotes(allowedBy: lines, in: $0).count < quotes(in: $0).count
            }
    }

    func placing(_ quotes: [MeetingNotesItem], in items: [MeetingNotesItem])
        -> [MeetingNotesItem]
    {
        let order = MeetingNotesSection.allCases.flatMap { draft.sections[$0] ?? [] }.map(\.id)
        return quotes.reduce(into: items) { items, quote in
            let before = Set(order.prefix { $0 != quote.id })
            let previous = items.lastIndex { before.contains($0.id) }
            items.insert(quote, at: previous.map { $0 + 1 } ?? 0)
        }
    }
}
