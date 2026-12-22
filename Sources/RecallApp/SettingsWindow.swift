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

    var entries: [MenuEntry] {
        var snapshot = state
        snapshot.claudeLine = receipt
        var entries = section.entries(for: snapshot)
        if section == .advanced {
            entries += hotKeys.filter { !$0.hasPrefix("Search ") || state.searchHotKey == nil }.map(
                MenuEntry.info
            )
        }
        return entries
    }

    var groups: [SettingsGroup] { section.groups(entries) }

    @ObservationIgnored var endGuide: @MainActor () -> Void = { PermissionGuide.shared.close() }

    func setLogin(_ enabled: Bool) {
        do {
            if try login.setEnabled(enabled) == .requiresApproval { endGuide() }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Recall could not change Open at Login."
            alert.runModal()
        }
        refresh()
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
    var back: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            if !model.cleaningUp {
                sidebar.frame(width: PanelMetrics.sidebar)
                Divider().overlay(alignment: .top) {
                    PanelDragArea().frame(height: PanelMetrics.header)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(model.page == .remoteMCP ? "Remote MCP" : model.section.rawValue)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .allowsHitTesting(false)
                    .padding(.leading, PanelMetrics.edge)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: PanelMetrics.header)
                    .background(PanelDragArea())
                    .zIndex(1)
                if model.page == .remoteMCP, let remote = model.remote {
                    RemoteAccessView(access: remote)
                        .scrollContentBackground(.hidden)
                        .contentMargins(.top, 0, for: .scrollContent)
                        .padding(.top, -PanelMetrics.lift)
                } else {
                    pane
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .onChange(of: model.section) { model.refresh() }
        .onChange(of: model.page) { if model.page != nil { sidebarFocused = false } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if model.page != nil {
                    SettingsBackButton(
                        place: SettingsSection.aiApps.rawValue,
                        action: model.closePage
                    )
                } else if let back {
                    SettingsBackButton(place: "Search", action: back)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, PanelMetrics.tight)
            .frame(height: PanelMetrics.header)
            .background(PanelDragArea())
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
                    SettingsIcon(section: section)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 0, for: .scrollContent)
            .accessibilityLabel("Settings sections")
            .focused($sidebarFocused)
            .onAppear {
                sidebarFocused = model.page == nil
                Task { sidebarFocused = model.page == nil }
            }
        }
    }

    private var pane: some View {
        Form {
            if model.section == .general, model.groups.isEmpty { Section { login } }
            if model.section == .advanced, let shortcut = model.quickSearchShortcut {
                Section { QuickSearchShortcutRow(shortcut: shortcut) }
            }
            if model.section == .advanced, let marker = model.contextRange {
                ContextRangeSettings(controller: marker)
            }
            if model.section == .permissions { permissionRows }
            if model.section == .aiApps {
                Section {
                    firstSearch
                    AgentInstructionsView()
                }
            }
            if model.section == .storage {
                StorageSummary(measure: model.storage, limitNote: model.state.storageLimitNote)
            }
            ForEach(Array(model.groups.enumerated()), id: \.offset) { index, group in
                section(group, first: index == 0)
                if index == 0, model.section == .recording, let meetings = model.meetings {
                    MeetingSettings(
                        controller: meetings,
                        manual: model.state.control.callMode,
                        review: { model.handle(.reviewMeeting($0)) }
                    )
                }
                if index == 0, model.section == .recording {
                    OwnWindowSettings(choice: model.state.control.ownWindows) {
                        model.handle(.control(.recordOwnWindows($0)))
                    }
                }
            }
            if model.section == .hiddenApps { HiddenAppsSection(model: model) }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .padding(.top, -PanelMetrics.lift)
        .id(model.section)
        .id(model.presentation)
    }

    private func section(_ group: SettingsGroup, first: Bool) -> some View {
        Section {
            if first, model.section == .general { login }
            ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .entry(.info(let text)):
                    Text(verbatim: text)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .entry(.button(let item)):
                    control(item).disabled(!item.isEnabled)
                case .toggle(let item, let note):
                    toggle(item, note: note).disabled(!item.isEnabled)
                case .value(let name, let value):
                    LabeledContent(name) {
                        Text(verbatim: value)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .updateChoice(let items):
                    updateChoice(items)
                default: EmptyView()
                }
            }
        } header: {
            if let title = group.title { Text(title) }
        } footer: {
            if let footer = group.footer { SettingsNote(footer) }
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
            Section {
                ForEach(OnboardingStep.steps(for: permissions)) { step in
                    LabeledContent {
                        Label {
                            Text(step.isDone ? "Granted" : "Not granted")
                        } icon: {
                            Image(
                                systemName: step.isDone
                                    ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(step.isDone ? .green : .orange)
                            .accessibilityHidden(true)
                        }
                        if step.isDone || !PermissionGuide.guided.contains(step.permission) {
                            Button("Review…") {
                                PermissionGuide.shared.open(step.permission)
                            }
                            .accessibilityLabel("Review \(step.title) in System Settings")
                        } else {
                            Button("Allow…") {
                                Task { await PermissionGuide.shared.begin(step.permission) }
                            }
                            .accessibilityLabel("Allow \(step.title)")
                        }
                    } label: {
                        Text(step.title)
                        Text(step.why)
                        if !step.isDone, let note = step.note { Text(note) }
                    }
                }
            }
        }
        Section {
            Button("Recheck Permissions") { model.refresh() }
        }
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

    private func toggle(_ item: MenuButton, note: String?) -> some View {
        Toggle(
            isOn: Binding(
                get: { item.isChecked },
                set: { if $0 != item.isChecked { model.handle(item.action) } }
            )
        ) {
            Text(item.title)
            if let note {
                Text(verbatim: note).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func control(_ item: MenuButton) -> some View {
        HStack {
            Button(item.title) { model.handle(item.action) }
            if let shortcut = item.shortcut {
                Spacer()
                Text(shortcut.symbols).foregroundStyle(.secondary)
            }
        }
    }
}

struct SettingsIcon: View {
    let section: SettingsSection

    var body: some View {
        Image(systemName: section.symbol)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(
                section.tint.gradient,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

private struct SettingsBackButton: View {
    let place: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                    .frame(width: 20)
                Text(place)
            }
            .padding(.horizontal, 7)
            .frame(height: PanelMetrics.control)
            .background(
                .primary.opacity(hovered ? 0.07 : 0),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .padding(.horizontal, PanelMetrics.gap - PanelMetrics.tight)
            .frame(height: PanelMetrics.back)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Back to \(place) (Escape)")
        .accessibilityLabel("Back to \(place)")
        .accessibilityIdentifier(
            place == "Search" ? "recall.settings.search" : "recall.settings.back"
        )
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
