import Darwin
import Foundation

public struct LockCheckCalibration: Codable, Equatable, Sendable {
    public var build: String
    public var learnedAt: Date

    public init(build: String, learnedAt: Date) {
        self.build = build
        self.learnedAt = learnedAt
    }
}

public protocol LockCheckStore: AnyObject {
    func read() -> LockCheckCalibration?
    func write(_ calibration: LockCheckCalibration?)
}

public protocol SystemBuildSource: AnyObject {
    func build() -> String?
}

public final class FileLockCheckStore: LockCheckStore {
    public static let fileName = "lock-check.json"
    private let file: URL

    public init(dataDirectory: URL) {
        file = dataDirectory.appendingPathComponent(Self.fileName)
    }

    public func read() -> LockCheckCalibration? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LockCheckCalibration.self, from: data)
    }

    public func write(_ calibration: LockCheckCalibration?) {
        guard let calibration else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(calibration) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: file, options: .atomic)
    }
}

public final class MacOSBuild: SystemBuildSource {
    public init() {}

    public func build() -> String? {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0 else { return nil }
        let text = String(
            decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
        return text.isEmpty ? nil : text
    }
}

@MainActor
final class LockCheck {
    private let store: any LockCheckStore
    private let builds: any SystemBuildSource
    private let now: () -> Date
    private(set) var calibration: LockCheckCalibration?

    init(store: any LockCheckStore, builds: any SystemBuildSource, now: @escaping () -> Date) {
        self.store = store
        self.builds = builds
        self.now = now
        let saved = store.read()
        if let saved, saved.build == builds.build() {
            calibration = saved
        } else if saved != nil {
            store.write(nil)
        }
    }

    var line: String {
        calibration.map { "confirmed on this macOS build (\($0.build))" } ?? "notices only"
    }

    func readsUnlocked(_ seen: SessionProbe) -> Bool {
        if seen.showsUnlocked { return true }
        return calibration != nil && seen.screenLocked == nil && seen.onConsole == true
    }

    func lockNoticeArrived(_ seen: SessionProbe) {
        if seen.showsLocked {
            confirm()
        } else {
            revoke()
        }
    }

    func confirm() {
        guard calibration == nil, let build = builds.build() else { return }
        let learned = LockCheckCalibration(build: build, learnedAt: now())
        calibration = learned
        store.write(learned)
    }

    private func revoke() {
        guard calibration != nil else { return }
        calibration = nil
        store.write(nil)
    }
}
