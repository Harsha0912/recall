import Foundation
import Testing

@testable import RecallStorage

/// Runs only on a developer's Mac. GitHub's macOS runners have no unlocked
/// login keychain by default, so Keychain calls there fail or hang.
/// GitHub Actions sets the `CI` environment variable on every run.
private let isRunningInCI = ProcessInfo.processInfo.environment["CI"] != nil

@Test(.enabled(if: !isRunningInCI, "Needs a login keychain; skipped in CI"))
func keychainStoreSavesAndReadsBackAKey() throws {
    // A throwaway service name, so this never touches the real Recall key.
    let store = KeychainKeyStore(service: "io.github.harsha0912.recall.tests.\(UUID().uuidString)")
    defer { try? store.deleteKey() }

    #expect(try store.readKey() == nil)
    let key = try store.loadOrCreateKey()
    #expect(key.count == DatabaseKey.byteCount)
    #expect(try store.readKey() == key)

    let replacement = DatabaseKey.random()
    try store.writeKey(replacement)
    #expect(try store.readKey() == replacement)

    let media = try store.loadOrCreateKey(named: .media)
    defer { try? store.deleteKey(named: .media) }
    #expect(media != replacement)
    #expect(try store.readKey(named: .media) == media)

    try store.deleteKey()
    #expect(try store.readKey() == nil)
    #expect(try store.readKey(named: .media) == media)
}

@Test func keychainServiceFollowsTheEnvironmentOverride() {
    #expect(KeychainKeyStore.service(from: [:]) == "io.github.harsha0912.recall")
    #expect(
        KeychainKeyStore.service(from: ["RECALL_KEYCHAIN_SERVICE": ""])
            == "io.github.harsha0912.recall"
    )
    let throwaway = ["RECALL_KEYCHAIN_SERVICE": "io.github.harsha0912.recall.test-run"]
    #expect(KeychainKeyStore.service(from: throwaway) == "io.github.harsha0912.recall.test-run")
}
