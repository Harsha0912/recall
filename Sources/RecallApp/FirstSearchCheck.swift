import RecallCore

struct FirstSearchCheck {
    static let title = "Check your first answer"
    static let location = "Settings → AI Apps → \(title)"

    let local: String
    let search: MenuButton?
    let client: String?

    init(_ state: MenuState) {
        guard state.isDatabaseOpen, state.openFailure == nil, !state.isAway, !state.isAsleep else {
            search = nil
            client = nil
            local =
                state.openFailure == nil
                ? "Wait until your history opens to try a local search."
                : "History couldn’t open. Leave the data folder unchanged and check Settings → Diagnostics."
            return
        }
        search = MenuButton(title: "Search Recall…", action: .openSearchPage)
        let screen = state.sourceLines.first { $0.hasPrefix("Screen text:") }
        if state.phase == .recording, state.control.recordsScreen,
            screen?.hasPrefix("Screen text: recording,") == true
        {
            local =
                "Try a local search without AI. In TextEdit, type a unique made-up word followed by "
                + "a different harmless word. Wait 10 seconds, then hide TextEdit. Search for the first "
                + "word only. Look for both words in TextEdit at that time. No match? Check Diagnostics."
            client =
                "After a match, close search. A connected app may send results to its provider. "
                + "In a new chat, give only the first word and ask “Use Recall. What word followed it, "
                + "in which app and when?” Check the second word, TextEdit and the time. Ignore hits "
                + "from this guide or the chat. Hidden Apps can limit what the app finds."
            return
        }
        client = nil
        let hint: String
        if state.control.paused {
            hint =
                "Recording is paused. For new moments, choose Resume Recording when you’re ready."
        } else if state.phase == .needsPermission
            || screen?.hasPrefix("Screen text: needs Accessibility") == true
        {
            hint = "New screen text needs Accessibility. Review Settings → Permissions."
        } else {
            hint = "Check Settings → Diagnostics for the screen text status."
        }
        local = "You can search saved history on this Mac without AI. " + hint
    }
}
