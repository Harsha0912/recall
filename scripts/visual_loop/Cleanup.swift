import Foundation
import LocalAuthentication
import Security

guard CommandLine.arguments.count == 2,
    let folder = CommandLine.arguments.last,
    folder.wholeMatch(of: /recall-loop-[0-9a-f]{16}/) != nil,
    let session = ProcessInfo.processInfo.environment["RECALL_KEYCHAIN_SERVICE"],
    session == "org.example.recall.visual-test." + folder,
    ProcessInfo.processInfo.environment["RECALL_DATA_DIR"] == "/private/tmp/\(folder)/data",
    ProcessInfo.processInfo.environment["RECALL_VERIFICATION_NO_MIC"] == "1"
else { exit(2) }

let policy = LAContext()
policy.interactionNotAllowed = true
var failed = false
for account in ["database-key", "media-key"] {
    let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: session,
        kSecAttrAccount: account,
        kSecUseAuthenticationContext: policy,
    ]
    let status = SecItemDelete(query as CFDictionary)
    if status != errSecSuccess && status != errSecItemNotFound { failed = true }
}
exit(failed ? 1 : 0)
