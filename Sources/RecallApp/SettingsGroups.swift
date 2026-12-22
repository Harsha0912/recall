import SwiftUI

struct SettingsGroup: Equatable {
    var title: String?
    var rows: [SettingsRow] = []
    var footer: String?

    var isEmpty: Bool { rows.isEmpty && footer == nil }
}

enum SettingsRow: Equatable {
    case entry(MenuEntry)
    case toggle(MenuButton, note: String?)
    case value(String, String)
    case updateChoice([MenuButton])

    static func group(_ entries: [MenuEntry]) -> [SettingsRow] {
        var rows: [SettingsRow] = []
        for entry in entries {
            switch entry {
            case .button(let item) where item.updateConsent != nil:
                if case .updateChoice(let items) = rows.last {
                    rows[rows.count - 1] = .updateChoice(items + [item])
                } else {
                    rows.append(.updateChoice([item]))
                }
            case .button(let item) where item.action.isSwitch:
                rows.append(.toggle(item, note: nil))
            case .info(let text):
                if case .toggle(let item, nil) = rows.last {
                    rows[rows.count - 1] = .toggle(item, note: text)
                } else {
                    rows.append(.entry(entry))
                }
            default:
                rows.append(.entry(entry))
            }
        }
        return rows
    }

    static func value(from line: String) -> SettingsRow? {
        guard let colon = line.range(of: ": "), colon.lowerBound > line.startIndex,
            line[..<colon.lowerBound].count <= 24
        else { return nil }
        return .value(
            String(line[..<colon.lowerBound]),
            String(line[colon.upperBound...]).capitalizedFirst
        )
    }
}

extension MenuEntry {
    var isDriveSwitch: Bool {
        if case .button(let item) = self { item.action == .toggleGoogleDrive } else { false }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension MenuAction {
    var isSwitch: Bool {
        switch self {
        case .control(.toggleCallMode), .control(.toggleVisualRecord),
            .control(.toggleSteadySampling), .control(.toggleKeepUnreadAddressLocally),
            .toggleGoogleDrive, .toggleLocalServer, .toggleScreenImages:
            true
        default: false
        }
    }
}

extension SettingsSection {
    var tint: Color {
        switch self {
        case .general, .advanced, .storage: .gray
        case .recording: .red
        case .aiApps: .purple
        case .hiddenApps: .indigo
        case .permissions: .blue
        case .diagnostics: .green
        }
    }

    static let versionPrefixes = ["Running Recall ", "Recall "]

    func groups(_ entries: [MenuEntry]) -> [SettingsGroup] {
        let groups: [SettingsGroup] =
            switch self {
            case .general: Self.general(entries)
            case .recording: Self.recording(entries)
            case .diagnostics: Self.diagnostics(entries)
            case .hiddenApps: []
            case .storage:
                [
                    SettingsGroup(
                        rows: SettingsRow.group(entries),
                        footer: [
                            entries.contains { $0.isDriveSwitch } ? Self.driveNote : nil,
                            Self.removalNote,
                        ].compactMap { $0 }.joined(separator: "\n\n")
                    )
                ]
            default: [SettingsGroup(rows: SettingsRow.group(entries))]
            }
        return groups.filter { !$0.isEmpty }
    }

    private static func general(_ entries: [MenuEntry]) -> [SettingsGroup] {
        guard case .info(let build)? = entries.first,
            let prefix = versionPrefixes.first(where: build.hasPrefix)
        else { return [SettingsGroup(rows: SettingsRow.group(entries))] }
        var group = SettingsGroup(rows: [.value("Version", String(build.dropFirst(prefix.count)))])
        let rest = Array(entries.dropFirst())
        let notes = rest.compactMap { entry -> String? in
            if case .info(let text) = entry { text } else { nil }
        }
        if !rest.isEmpty, notes.count == rest.count {
            group.footer = notes.joined(separator: " ")
        } else {
            group.rows += SettingsRow.group(rest)
        }
        return [group]
    }

    private static func recording(_ entries: [MenuEntry]) -> [SettingsGroup] {
        var main = SettingsGroup()
        var trials = SettingsGroup(title: "Trials")
        var more = SettingsGroup()
        var plain: [MenuEntry] = []
        for entry in entries {
            switch entry {
            case .info(trialNotes): trials.footer = trialNotes
            case .info(let text) where text.hasPrefix(privateWindowsPrefix):
                more.rows.append(
                    .value(
                        "Private windows",
                        String(text.dropFirst(privateWindowsPrefix.count)).capitalizedFirst
                    )
                )
            case .button(let item) where item.action == .browserAudioSettings:
                more.rows.append(.entry(entry))
            default: plain.append(entry)
            }
        }
        for row in SettingsRow.group(plain) {
            guard case .toggle(let item, _) = row else {
                main.rows.append(row)
                continue
            }
            switch item.action {
            case .control(.toggleSteadySampling), .control(.toggleKeepUnreadAddressLocally):
                trials.rows.append(row)
            default: main.rows.append(row)
            }
        }
        return [main, more, trials]
    }

    static let driveNote =
        "When the archive is on, Recall checks the encrypted copy on Drive before removing older video and audio from this Mac."

    static let removalNote =
        "To remove all history from this Mac, open the data folder. Close connected apps and stop other Recall commands. Choose Quit & Close AI Connections in the Recall menu, or Quit Recall if none are open. Once Recall quits, move the folder to the Trash. Other copies may remain."

    static let privateWindowsPrefix = "Private windows "

    private static func diagnostics(_ entries: [MenuEntry]) -> [SettingsGroup] {
        let rows = SettingsRow.group(entries).map { row -> SettingsRow in
            guard case .entry(.info(let text)) = row else { return row }
            return SettingsRow.value(from: text) ?? row
        }
        return [SettingsGroup(rows: rows)]
    }
}
