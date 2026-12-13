import Foundation
import RecallCore
import RecallKeychain
import Testing

@testable import RecallKit

@Test func verificationLaunchRejectsReopenWithoutEnvironment() {
    let marked = VerificationLaunch.resolve(
        environment: [:],
        info: ["RecallVerificationOnly": true]
    )
    #expect(marked == nil)
    let normal = VerificationLaunch.resolve(environment: [:], info: [:])
    #expect(normal?.audio.streams == [.mic, .system])
}

@Test func verificationLaunchRequiresIsolatedOverrides() throws {
    try staged { app in
        let home = app.root.deletingLastPathComponent().path
        let valid = [
            "RECALL_TEST_HOOKS": "1",
            "RECALL_KEYCHAIN_SERVICE": "example.fixture",
            "RECALL_DATA_DIR": app.root.path,
            "RECALL_MODELS_DIR": home + "/models",
        ]
        func allowed(_ environment: [String: String]) -> Bool {
            VerificationLaunch.resolve(
                environment: environment,
                info: ["RecallVerificationOnly": true],
                home: home
            ) != nil
        }
        #expect(allowed(valid))
        for key in valid.keys {
            for value: String? in [nil, "", "  "] {
                var changed = valid
                changed[key] = value
                #expect(!allowed(changed))
            }
        }
        try FileManager.default.createDirectory(
            atPath: home + "/models",
            withIntermediateDirectories: false
        )
        #expect(allowed(valid))
        var changed = valid
        changed["RECALL_TEST_HOOKS"] = "0"
        #expect(!allowed(changed))
        changed = valid
        changed["RECALL_KEYCHAIN_SERVICE"] = KeychainKeyStore.standardService
        #expect(!allowed(changed))
        changed = valid
        changed["RECALL_MODELS_DIR"] = app.root.path + "/Contents"
        #expect(!allowed(changed))
        let alias = home + "/alias"
        try FileManager.default.createSymbolicLink(
            atPath: alias,
            withDestinationPath: app.root.path
        )
        for key in ["RECALL_DATA_DIR", "RECALL_MODELS_DIR"] {
            for path in [
                "relative", "~/data", "/", home, home + "/Recall", home + "/recall/child",
                home + "/Library/Application Support/Recall/models", home + "/models/../Recall",
                alias,
            ] {
                changed = valid
                changed[key] = path
                #expect(!allowed(changed))
            }
        }
    }
}

@Test func verificationLaunchMarkerExcludesUpdates() throws {
    try staged { app in
        var marked = app
        marked.info["RecallVerificationOnly"] = true
        try marked.save()
        #expect(throws: UpdateIdentity.Failure.invalidBundle) {
            try UpdateIdentity(check: signed).inspect(bundle: marked.root)
        }
    }
}

@Test func verificationLaunchNoMicRequiresSignedIsolatedOptIn() throws {
    try staged { app in
        let home = app.root.deletingLastPathComponent().path
        let key = "RECALL_VERIFICATION_NO_MIC"
        let request = [
            "RECALL_TEST_HOOKS": "1",
            "RECALL_KEYCHAIN_SERVICE": "example.fixture",
            "RECALL_DATA_DIR": app.root.path,
            "RECALL_MODELS_DIR": home + "/models",
            key: "1",
        ]
        let marker = "RecallVerificationOnly"
        let revision = "RecallVerificationRevision"
        let info: [String: Any] = [marker: true, revision: String(repeating: "a", count: 40)]
        func launch(
            _ environment: [String: String],
            _ identity: [String: Any],
            signed: Bool = true
        ) -> VerificationLaunch? {
            VerificationLaunch.resolve(
                environment: environment,
                info: identity,
                home: home,
                signed: { signed }
            )
        }
        let allowed = try #require(launch(request, info))
        #expect(allowed.omitsMicrophone)
        #expect(allowed.browserVerification() != nil)
        #expect(allowed.audio.streams == [.system])
        #expect(!allowed.audio.keepsSilence)
        #expect(launch(request, [:]) == nil)
        #expect(launch(request, info, signed: false) == nil)
        #expect(launch(request, [marker: true]) == nil)
        #expect(launch(request, [marker: true, revision: "invalid"]) == nil)
        for flag in [false, 1, "true"] as [Any] {
            var changed = info
            changed[marker] = flag
            #expect(launch(request, changed) == nil)
        }
        for field in request.keys where field != key {
            var changed = request
            changed[field] = nil
            #expect(launch(changed, info) == nil)
        }
        for value in ["", "0", "true", " 1", "1 "] {
            var changed = request
            changed[key] = value
            #expect(launch(changed, info) == nil)
        }
        var normal = request
        normal[key] = nil
        #expect(launch(normal, info)?.audio.streams == [.mic, .system])
        #expect(launch(normal, info)?.browserVerification() == nil)
    }
}
