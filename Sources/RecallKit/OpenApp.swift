import Darwin
import Foundation

extension AppStatus {
    public func isOpenButSilent(executable: (Int32) -> String? = Self.executable) -> Bool {
        guard lifecycle?.asleep != true, state != .paused, state != .error, let appPath,
            let running = executable(pid)
        else { return false }
        return running.hasPrefix(appPath + "/")
    }

    public static func executable(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
