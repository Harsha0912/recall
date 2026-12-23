import CryptoKit
import Darwin
import Foundation
import notify

package final class UnsavedPauseSignal: Sendable {
    private let token: Int32?

    package init(dataDirectory: URL) {
        var token: Int32 = 0
        let status = notify_register_check(Self.name(for: dataDirectory), &token)
        self.token = status == NOTIFY_STATUS_OK ? token : nil
    }

    deinit {
        if let token { notify_cancel(token) }
    }

    package var isOn: Bool {
        get {
            var state: UInt64 = 0
            guard let token, notify_get_state(token, &state) == NOTIFY_STATUS_OK else {
                return false
            }
            return state == 1
        }
        set {
            if let token { notify_set_state(token, newValue ? 1 : 0) }
        }
    }

    static func name(for dataDirectory: URL) -> String {
        let digest = SHA256.hash(data: Data(realPath(dataDirectory.standardizedFileURL).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return "user.uid.\(getuid()).io.github.harsha0912.recall.unsaved-pause.\(digest)"
    }

    private static func realPath(_ folder: URL) -> String {
        if let found = realpath(folder.path, nil) {
            defer { free(found) }
            return String(cString: found)
        }
        let parent = folder.deletingLastPathComponent()
        guard parent.path != folder.path else { return folder.path }
        return URL(filePath: realPath(parent)).appending(path: folder.lastPathComponent).path
    }
}
