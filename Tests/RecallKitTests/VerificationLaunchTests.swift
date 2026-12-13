import Foundation
import RecallKeychain
import Testing

@testable import RecallKit

@Test func verificationLaunchRejectsReopenWithoutEnvironment() {
    #expect(!VerificationLaunch.allowed(marked: true, environment: [:], home: "/fixture"))
    #expect(VerificationLaunch.allowed(marked: false, environment: [:], home: "/fixture"))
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
            VerificationLaunch.allowed(marked: true, environment: environment, home: home)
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
