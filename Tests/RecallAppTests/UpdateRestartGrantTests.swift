import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallServer

struct UpdateRestartGrantTests {
    private func files(in folder: URL) throws -> [String: Data] {
        let names = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        var found: [String: Data] = [:]
        for name in names {
            let url = folder.appendingPathComponent(name)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder),
                !isFolder.boolValue
            else { continue }
            found[name] = try Data(contentsOf: url)
        }
        return found
    }

    private func recipient(_ kind: VisualClientKind, _ id: UUID, team: String) -> VisualRecipient {
        VisualRecipient(
            client: VisualClient(
                kind: kind.rawValue,
                launcher: VisualCodeIdentity(team: team, identifier: "com.example.client")
            ),
            registration: id,
            session: UUID()
        )
    }

    @Test @MainActor func anUpdateRequestAndRestartLeaveImageGrantsAndRevocationsAlone() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-update-grants-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VisualRegistrations(dataDirectory: folder)
        let granted = try store.register(.codex, now: .now)
        let grant = VisualImageGrant(team: "TEAMID1234", identifier: "com.example.client")
        try store.setFullAccess(grant, for: granted)
        let revoked = try store.register(.claudeCode, now: .now)
        _ = try store.revoke(.claudeCode)
        let control = RecordingControl(dataDirectory: folder)
        try control.write(RecordingState(paused: true))
        let controlBefore = try Data(contentsOf: control.fileURL)
        let ownFiles = { (name: String) in
            name == AppStatusFile.fileName || name.hasPrefix(UpdateNowBox.folderName + "/")
        }
        let before = try files(in: folder).filter { !ownFiles($0.key) }

        let launch = UUID()
        let box = UpdateNowBox(dataDirectory: folder)
        let sent = UpdateNowRequest(action: .start, requestedAt: .now, launchID: launch)
        try box.post(sent)
        #expect(box.take(launch: launch, now: .now).fresh == [sent])
        let updating = AppUpdateMenuState(
            availability: .ready(feed: URL(fileURLWithPath: "/")),
            consent: .off,
            canCheck: true,
            nowStep: .restarting("2.1")
        )
        var status = AppStatus(
            pid: 4100,
            version: RecallVersion.current,
            accessibilityTrusted: true,
            state: .paused,
            writtenAt: .now
        )
        status.appUpdate = updating.report(at: .now)
        try AppStatusFile.write(status, in: folder)

        let after = try files(in: folder).filter { !ownFiles($0.key) }
        #expect(after == before)
        #expect(try Data(contentsOf: control.fileURL) == controlBefore)
        #expect(try control.read().paused)

        let reopened = VisualRegisteredTrust(
            relay: nil,
            registrations: VisualRegistrations(dataDirectory: folder)
        )
        #expect(
            reopened.permission(for: recipient(.codex, granted.id, team: "TEAMID1234"))
                == .full(grant.id)
        )
        #expect(reopened.permission(for: recipient(.codex, granted.id, team: "OTHERTEAM1")) == nil)
        #expect(
            reopened.permission(for: recipient(.claudeCode, revoked.id, team: "TEAMID1234")) == nil
        )
        #expect(
            try VisualRegistrations(dataDirectory: folder).registration(for: .claudeCode) == nil
        )
    }
}
