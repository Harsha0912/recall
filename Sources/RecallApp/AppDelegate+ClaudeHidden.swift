import AppKit
import RecallCore
import RecallKit

extension AppDelegate {
    func setAppHide(
        _ app: FrontApp,
        duration: AppHideDuration?,
        replacing approved: ActiveAppHide? = nil
    ) {
        guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else { return }
        let alert = NSAlert()
        do {
            try ConfigFile.setAppHide(
                app.bundleID,
                duration: duration,
                dataDirectory: dataDirectory,
                replacing: approved
            )
            if let settings = searchPanel.model?.settings, settings.section == .hiddenApps {
                settings.refresh()
            }
            alert.messageText = app.hideNotice(duration)
            alert.informativeText = app.hideDetail(duration)
        } catch let change as ConfigFile.ReducedProtection {
            alert.alertStyle = .warning
            alert.messageText = "Reduce protection for \(app.name)?"
            alert.informativeText =
                change.rule.until == nil
                ? "This changes Always. AI apps could see earlier screen history for \(app.name). Screen data from timed filters stays hidden."
                : "The current filter ends sooner. AI apps could see new screen data after it ends. Earlier protected screen data stays hidden."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: duration == nil ? "Remove Filter" : "Change Duration")
            NSApp.activate()
            if alert.runModal() == .alertSecondButtonReturn {
                setAppHide(app, duration: duration, replacing: change.rule)
            }
            return
        } catch {
            logger.error("Could not save the screen sharing filter")
            alert.alertStyle = .critical
            alert.messageText = "Recall could not save config.json"
            alert.informativeText = "\(error)"
        }
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}

extension AppHideDuration {
    var menuTitle: String {
        switch self {
        case .fifteenMinutes: "For 15 Minutes"
        case .oneHour: "For 1 Hour"
        case .untilTomorrow: "Until Tomorrow"
        case .always: "Always"
        }
    }

    static let groups: [(title: String, choices: [AppHideDuration])] = [
        ("New screens only", [.fifteenMinutes, .oneHour, .untilTomorrow]),
        ("Old and new screens", [.always]),
    ]
}

extension FrontApp {
    static let sharingScope =
        "Claude and other Recall MCP clients, recall context, recall search and the full-token API respect these screen filters. "
        + "Changes apply on the next request or context copy. Recording, audio transcripts and local search stay available.\n\n"
        + "Timed filters protect screen data recorded during the hidden interval forever, even after removal. Until Tomorrow ends at local midnight. Always hides past and future screen data while active. Changing or removing Always can reveal earlier history."

    static let hiddenAppsNote =
        "Always hides old and new screens from AI apps. A set time hides only screens recorded from then on, and those stay hidden for good. Changes apply on the next request or context copy. That includes recall search, recall context and the full-token API.\n\n"
        + "Recall still records these screens. Quick Search and all audio transcripts stay available. Until Tomorrow ends at midnight. If you shorten or remove Always, AI apps can see older screens again."

    func hideDetail(_ duration: AppHideDuration?) -> String {
        let scope =
            " This starts with their next request. Recall keeps recording, and Quick Search and audio transcripts stay available."
        switch duration {
        case .fifteenMinutes, .oneHour, .untilTomorrow:
            return
                "AI apps can’t see new screens from \(name) during this time, even after it ends. They can still see older ones."
                + scope
        case .always:
            return
                "AI apps can’t see old or new screens from \(name). If you remove this later, they can see older screens again."
                + scope
        case nil:
            return
                "AI apps can see screens from \(name) again, including older ones. Screens hidden for a set time stay hidden."
        }
    }

    func hideNotice(_ duration: AppHideDuration?) -> String {
        switch duration {
        case .fifteenMinutes: "Hiding screen data for \(name) from AI for 15 minutes"
        case .oneHour: "Hiding screen data for \(name) from AI for 1 hour"
        case .untilTomorrow: "Hiding screen data for \(name) from AI until local midnight"
        case .always: "Hiding screen data for \(name) from AI until removed"
        case nil: "Removed the active filter for \(name)"
        }
    }

    @MainActor var compactHideTitle: String {
        let singleLine = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var short = String(singleLine.prefix(24))
        let font = NSFont.menuFont(ofSize: 0)
        while !short.isEmpty {
            let title = "Hide \(short)\(short == singleLine ? "" : "…") from AI"
            if (title as NSString).size(withAttributes: [.font: font]).width <= 158 { return title }
            short.removeLast()
        }
        return "Hide App from AI"
    }
}
