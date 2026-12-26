import Darwin
import Foundation
import RecallStorage

package struct UpdateWatch: Sendable {
    static let longest = UpdateWayBackWatch.startingFor + UpdateWayBackWatch.silentFor

    private let watching: @Sendable () -> Bool
    private let uptime: @Sendable () -> TimeInterval
    private let pause: @Sendable () async -> Void

    package init(
        watching: @escaping @Sendable () -> Bool,
        uptime: @escaping @Sendable () -> TimeInterval = {
            TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
        },
        pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
    ) {
        self.watching = watching
        self.uptime = uptime
        self.pause = pause
    }

    package init(dataDirectory: URL, pid: Int32 = getpid()) {
        let store = UpdateWayBack(dataDirectory: dataDirectory)
        self.init(watching: {
            (ProcessLock.updateGuard.isHeld(in: dataDirectory) || Self.isStarting(store))
                && !Self.replaces(pid, store)
        })
    }

    private static func isStarting(_ store: UpdateWayBack) -> Bool {
        UpdateWayBack.exists(store.copy)
            && UpdateWayBackGuard.Platform.runsAnything(in: store.copy)
    }

    private static func replaces(_ pid: Int32, _ store: UpdateWayBack) -> Bool {
        guard let record = try? store.record(), record.owner == pid else { return false }
        return record.ownerStart == nil
            || record.ownerStart == UpdateProcessProbe.inspect(pid).start
    }

    package var isOn: Bool { watching() }

    package func end(while wanted: @MainActor @Sendable () -> Bool) async {
        let began = uptime()
        while watching(), uptime() - began < Self.longest, await wanted() {
            await pause()
        }
    }
}
