import AppKit
import RecallCore
import RecallKit
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPage {
    case remoteMCP
}

@MainActor
@Observable
final class SettingsModel {
    var section = SettingsSection.general {
        didSet {
            closePage()
            if section != .advanced { quickSearchShortcut?.cancel() }
            if section != .aiApps { firstSearchExpanded = false }
        }
    }
    var firstSearchExpanded = false
    private(set) var page: SettingsPage?
    var remote: (any RemoteSetupModel)?
    @ObservationIgnored var pageChanged: @MainActor () -> Void = {}
    var cleaningUp: Bool { page == .remoteMCP && remote?.quitBlocked == true }
    var state = MenuState()
    var loginStatus = LoginItemStatus.notFound
    var permissions: PermissionReport?
    var receipt: String?
    var hiddenApps: [ActiveAppHide] = []
    var hiddenAppsUnavailable = false
    private let dataDirectory: URL
    var hotKeys: [String] = []
    var quickSearchShortcut: QuickSearchShortcut?
    var contextRange: ContextRangeController?
    var meetings: MeetingController?
    var presentation = UUID()
    private let check: () -> PermissionReport
    private let login: LoginItem
    private let usage: () -> String?
    let storage: @Sendable () async throws -> StorageSnapshot
    let handle: (MenuAction) -> Void

    init(
        login: LoginItem = .system,
        check: @escaping () -> PermissionReport = Permissions.current,
        dataDirectory: URL,
        storage: (@Sendable () async throws -> StorageSnapshot)? = nil,
        usage: @escaping () -> String?,
        handle: @escaping (MenuAction) -> Void
    ) {
        self.dataDirectory = dataDirectory
        self.check = check
        self.login = login
        self.storage = storage ?? { try await StorageSnapshot.measure(in: dataDirectory) }
        self.usage = usage
        self.handle = handle
    }

    func present(_ section: SettingsSection, state: MenuState) {
        self.state = state
        presentation = UUID()
        self.section = section
        firstSearchExpanded = section == .aiApps
    }

    func openRemote() {
        guard let remote else { return }
        remote.setupFocused()
        guard page != .remoteMCP else { return }
        section = .aiApps
        firstSearchExpanded = false
        page = .remoteMCP
        pageChanged()
    }

    func closePage() {
        guard page != nil else { return }
        page = nil
        remote?.setupClosed()
        pageChanged()
    }

    func focused() {
        if page == .remoteMCP { remote?.setupFocused() }
        refresh()
    }

    func refresh() {
        switch section {
        case .general:
            loginStatus = login.status
            if state.localUpdate != nil { handle(.checkLocalUpdate) }
        case .permissions: permissions = check()
        case .aiApps: receipt = usage()
        case .hiddenApps:
            do {
                hiddenApps = try ConfigFile.load(dataDirectory: dataDirectory).claudeHidden
                    .activeAppHides()
                hiddenAppsUnavailable = false
            } catch {
                hiddenApps = []
                hiddenAppsUnavailable = true
            }
        default: break
        }
    }

    var shown: MenuState {
        var shown = state
        if let meetings { shown.meeting = meetings.status }
        return shown
    }

    var entries: [MenuEntry] {
        var snapshot = shown
        snapshot.claudeLine = receipt
        var entries = section.entries(for: snapshot)
        if section == .advanced {
            entries += hotKeys.filter { !$0.hasPrefix("Search ") || state.searchHotKey == nil }.map(
                MenuEntry.info
            )
        }
        return entries
    }

    var rows: [SettingsRow] { SettingsRow.group(entries) }

    func setLogin(_ enabled: Bool) {
        do {
            try login.setEnabled(enabled)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Recall could not change Open at Login."
            alert.runModal()
        }
        refresh()
    }
}

enum SettingsRow: Equatable {
    case entry(MenuEntry)
    case updateChoice([MenuButton])

    static func group(_ entries: [MenuEntry]) -> [SettingsRow] {
        var rows: [SettingsRow] = []
        for entry in entries {
            guard case .button(let item) = entry, item.updateConsent != nil else {
                rows.append(.entry(entry))
                continue
            }
            if case .updateChoice(let items) = rows.last {
                rows[rows.count - 1] = .updateChoice(items + [item])
            } else {
                rows.append(.updateChoice([item]))
            }
        }
        return rows
    }
}

extension MenuButton {
    var updateConsent: UpdateConsent? {
        if case .setUpdateConsent(let consent) = action { consent } else { nil }
    }
}

struct SettingsView: View {
    @FocusState private var sidebarFocused: Bool
    @Bindable var model: SettingsModel

    var body: some View {
        HStack(spacing: 0) {
            if !model.cleaningUp {
                sidebar
                Divider()
            }
<<<<<<< 3fc73210ca1b1cd28743dbc9b42a6ec18be25107
            if model.page == .remoteMCP, let remote = model.remote {
                VStack(alignment: .leading, spacing: 0) {
                    title("Remote MCP", below: 4)
                    RemoteAccessView(access: remote)
=======
            .listStyle(.sidebar)
            .frame(width: 178)
            .accessibilityLabel("Settings sections")
            .focused($sidebarFocused)
            .onAppear { sidebarFocused = true }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(model.section.rawValue)
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    .padding([.horizontal, .top], 20)
                Form {
                    if model.section == .general { login }
                    if model.section == .advanced, let shortcut = model.quickSearchShortcut {
                        QuickSearchShortcutRow(shortcut: shortcut)
                    }
                    if model.section == .advanced, let marker = model.contextRange {
                        ContextRangeSettings(controller: marker)
                    }
                    if model.section == .recording, let meetings = model.meetings {
                        MeetingSettings(
                            controller: meetings,
                            manual: model.state.control.callMode,
                            caption: model.shown.meetingCaption,
                            review: { model.handle(.reviewMeeting($0)) }
                        )
                    }
                    if model.section == .permissions { permissionRows }
                    if model.section == .aiApps {
                        firstSearch
                        AgentInstructionsView()
                    }
                    if model.section == .storage { StorageSummary(measure: model.storage) }
                    ForEach(Array(model.rows.enumerated()), id: \.offset) { _, row in
                        switch row {
                        case .entry(.info(let text)):
                            Text(verbatim: text)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .entry(.button(let item)):
                            control(item).disabled(!item.isEnabled)
                        case .updateChoice(let items):
                            updateChoice(items)
                        default: EmptyView()
                        }
                    }
                    if model.section == .hiddenApps { HiddenAppsSection(model: model) }
                    if model.section == .storage && model.state.googleDrive != nil {
                        Text(
                            "When the archive is on, Recall checks the encrypted copy on Drive before removing older video and audio from this Mac."
                        )
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
>>>>>>> 4845b66898964aaca01a20c4e654b357ca722cb5
                }
            } else {
                pane
            }
        }
        .onChange(of: model.section) { model.refresh() }
        .onChange(of: model.page) { if model.page != nil { sidebarFocused = false } }
    }

    private func title(_ text: String, below: CGFloat = 16) -> some View {
        Text(text)
            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, below)
    }

    private var sidebar: some View {
        List(
            SettingsSection.allCases,
            selection: Binding<SettingsSection?>(
                get: { model.section },
                set: { if let section = $0 { model.section = section } }
            )
        ) { section in
            Label {
                Text(section.rawValue)
            } icon: {
                Image(systemName: section.symbol)
                    .frame(width: 24, height: 20)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
        }
        .listStyle(.sidebar)
        .frame(width: 178)
        .accessibilityLabel("Settings sections")
        .focused($sidebarFocused)
        .onAppear { sidebarFocused = model.page == nil }
    }

    private var pane: some View {
        VStack(alignment: .leading, spacing: 0) {
            title(model.section.rawValue)
            Form {
                if model.section == .general { login }
                if model.section == .advanced, let shortcut = model.quickSearchShortcut {
                    QuickSearchShortcutRow(shortcut: shortcut)
                }
                if model.section == .advanced, let marker = model.contextRange {
                    ContextRangeSettings(controller: marker)
                }
                if model.section == .recording, let meetings = model.meetings {
                    MeetingSettings(
                        controller: meetings,
                        manual: model.state.control.callMode,
                        review: { model.handle(.reviewMeeting($0)) }
                    )
                }
                if model.section == .recording {
                    OwnWindowSettings(choice: model.state.control.ownWindows) {
                        model.handle(.control(.recordOwnWindows($0)))
                    }
                }
                if model.section == .permissions { permissionRows }
                if model.section == .aiApps {
                    firstSearch
                    AgentInstructionsView()
                }
                if model.section == .storage { StorageSummary(measure: model.storage) }
                ForEach(Array(model.rows.enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .entry(.info(let text)):
                        Text(verbatim: text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .entry(.button(let item)):
                        control(item).disabled(!item.isEnabled)
                    case .updateChoice(let items):
                        updateChoice(items)
                    default: EmptyView()
                    }
                }
                if model.section == .hiddenApps { HiddenAppsSection(model: model) }
                if model.section == .storage && model.state.googleDrive != nil {
                    Text(
                        "When the archive is on, Recall checks the encrypted copy on Drive before removing older video and audio from this Mac."
                    )
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .id(model.section)
            .id(model.presentation)
        }
    }

    private var firstSearch: some View {
        let check = FirstSearchCheck(model.state)
        return DisclosureGroup(FirstSearchCheck.title, isExpanded: $model.firstSearchExpanded) {
            Text(check.local).fixedSize(horizontal: false, vertical: true)
            if let search = check.search { control(search) }
            if let client = check.client {
                Text(client)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var login: some View {
        Toggle(
            "Open at Login",
            isOn: Binding(
                get: { model.loginStatus == .enabled || model.loginStatus == .requiresApproval },
                set: { model.setLogin($0) }
            )
        )
        .disabled(model.loginStatus == .notFound)
        if model.loginStatus == .requiresApproval || model.loginStatus == .notFound {
            Text(LoginItem.describe(model.loginStatus))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var permissionRows: some View {
        if let permissions = model.permissions {
            ForEach(OnboardingStep.steps(for: permissions)) { step in
                LabeledContent(step.title) {
                    Text(step.isDone ? "Granted" : "Not granted")
                    Button("Review…") {
                        if let url = step.permission.settingsURL { NSWorkspace.shared.open(url) }
                    }
                    .accessibilityLabel("Review \(step.title) in System Settings")
                }
                if !step.isDone, let note = step.note {
                    Text(note).foregroundStyle(.secondary).fixedSize(
                        horizontal: false,
                        vertical: true
                    )
                }
            }
        }
        Button("Recheck Permissions") { model.refresh() }
    }

    private func updateChoice(_ items: [MenuButton]) -> some View {
        let chosen = items.first(where: \.isChecked)?.updateConsent
        return Picker(
            "Updates",
            selection: Binding<UpdateConsent?>(
                get: { chosen },
                set: {
                    if let consent = $0, consent != chosen {
                        model.handle(.setUpdateConsent(consent))
                    }
                }
            )
        ) {
            ForEach(items, id: \.title) { item in
                Text(item.title).tag(item.updateConsent)
            }
        }
        .pickerStyle(.radioGroup)
    }

    @ViewBuilder private func control(_ item: MenuButton) -> some View {
        switch item.action {
        case .control(.toggleCallMode), .control(.toggleVisualRecord),
            .control(.toggleSteadySampling), .control(.toggleKeepUnreadAddressLocally),
            .toggleGoogleDrive, .toggleLocalServer, .toggleScreenImages:
            Toggle(
                item.title,
                isOn: Binding(
                    get: { item.isChecked },
                    set: { if $0 != item.isChecked { model.handle(item.action) } }
                )
            )
        default:
            HStack {
                Button(item.title) { model.handle(item.action) }
                if let shortcut = item.shortcut {
                    Spacer()
                    Text(shortcut.symbols).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AgentInstructionsView: View {
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(FirstSearchCheck.agentTitle).font(.headline)
                Spacer()
                Button("Save Instructions…") {
                    failed = false
                    saving = true
                }
            }
            Text(
                "Need help with setup? Attach this text file to a new chat. "
                    + "It contains no history or connection details."
            )
            .fixedSize(horizontal: false, vertical: true)
            if failed {
                Text("Couldn’t save the instructions. Try another folder.")
            }
        }
        .fileExporter(
            isPresented: $saving,
            item: FirstSearchCheck.agentInstructions,
            contentTypes: [.utf8PlainText],
            defaultFilename: "Recall setup.txt"
        ) { result in
            if case .failure = result { failed = true }
        }
    }
}
