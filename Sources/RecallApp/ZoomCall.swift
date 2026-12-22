import AppKit
import Darwin

nonisolated enum ZoomCall {
    struct Program: Equatable, Sendable {
        let path: String
        let user: uid_t
        let started: Double
    }

    static let helper = "CptHost"

    static func isRunning(zoom: Program, bundle: String, others: [Program]) -> Bool {
        let folder = bundle.hasSuffix("/") ? bundle : bundle + "/"
        guard zoom.path.hasPrefix(folder) else { return false }
        return others.contains { other in
            other.path.hasPrefix(folder) && other.path.hasSuffix("/" + helper)
                && other.user == zoom.user && other.started >= zoom.started
        }
    }

    static func isRunning(pid: Int32) -> Bool {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
            return false
        }
        return isRunning(pid: pid, bundle: bundle)
    }

    static func isRunning(pid: Int32, bundle: URL) -> Bool {
        guard let real = realpath(bundle.path, nil) else { return false }
        defer { free(real) }
        let bundle = String(cString: real)
        guard let zoom = program(pid) else { return false }
        return isRunning(zoom: zoom, bundle: bundle, others: helpers())
    }

    static func helpers() -> [Program] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard found > 0 else { return [] }
        return pids.prefix(Int(found)).compactMap { pid in
            guard pid > 0, name(pid) == helper else { return nil }
            return program(pid)
        }
    }

    static func program(_ pid: Int32) -> Program? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return nil }
        return Program(
            path: String(decoding: path.prefix(Int(length)), as: UTF8.self),
            user: info.pbi_uid,
            started: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        )
    }

    private static func name(_ pid: Int32) -> String? {
        var bytes = [UInt8](repeating: 0, count: 64)
        let length = proc_name(pid, &bytes, UInt32(bytes.count))
        guard length > 0 else { return nil }
        return String(decoding: bytes.prefix(Int(length)), as: UTF8.self)
    }
}
