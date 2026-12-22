import Darwin
import Foundation
import RecallKit

enum StuckApp {
    static func isOpen(_ status: AppStatus, path: (Int32) -> String? = executable) -> Bool {
        guard let app = status.appPath, let running = path(status.pid) else { return false }
        return running.hasPrefix(app + "/")
    }

    static func executable(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
