import AppKit
import Darwin
import os

nonisolated enum ZoomCall {
    struct Program: Equatable, Sendable {
        var pid: Int32 = 0
        let path: String
        let user: uid_t
        let started: Double
    }

    static let helperName = "CptHost"

    static func helper(of zoom: Program, bundle: String, others: [Program]) -> Program? {
        let folder = bundle.hasSuffix("/") ? bundle : bundle + "/"
        guard zoom.path.hasPrefix(folder) else { return nil }
        return others.filter { other in
            other.path.hasPrefix(folder) && other.path.hasSuffix("/" + helperName)
                && other.user == zoom.user && other.started >= zoom.started
        }.max { $0.started < $1.started }
    }

    static func call(of pid: Int32) -> MeetingEndpoint? {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL,
            let program = helper(of: pid, bundle: bundle)
        else { return nil }
        var identity = Hasher()
        identity.combine(program.pid)
        identity.combine(program.started)
        return MeetingEndpoint(app: .zoom, pid: pid, call: identity.finalize())
    }

    static func helper(of pid: Int32, bundle: URL) -> Program? {
        guard let real = realpath(bundle.path, nil) else { return nil }
        defer { free(real) }
        let bundle = String(cString: real)
        guard let zoom = program(pid) else { return nil }
        return helper(of: zoom, bundle: bundle, others: helpers())
    }

    static func helpers() -> [Program] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard found > 0 else { return [] }
        return pids.prefix(Int(found)).compactMap { pid in
            guard pid > 0, name(pid) == helperName else { return nil }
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
            pid: pid,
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

nonisolated final class ZoomGap: Sendable {
    static let shared = ZoomGap()

    private let last = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    private let isInCall: @Sendable (Int32) -> Bool

    init(isInCall: @escaping @Sendable (Int32) -> Bool = { ZoomCall.call(of: $0) != nil }) {
        self.isInCall = isInCall
    }

    func check(_ calls: [MeetingEndpoint], isQuiet: Bool) -> Bool {
        if let call = calls.first {
            last.withLock { $0 = call.pid }
            return false
        }
        guard isQuiet, let pid = last.withLock({ $0 }) else { return false }
        guard !isInCall(pid) else { return true }
        last.withLock { $0 = nil }
        return false
    }
}
