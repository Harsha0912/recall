import Darwin

public struct ProcessUsage: Sendable {
    public var cpuSeconds: Double
    public var energyJoules: Double?

    public static func current() -> ProcessUsage {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu =
            seconds(usage.ru_utime) + seconds(usage.ru_stime)
        return ProcessUsage(cpuSeconds: cpu, energyJoules: energyJoules())
    }

    public static func threadCPUSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }

    private static func seconds(_ time: timeval) -> Double {
        Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000
    }

    private static func energyJoules() -> Double? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0, info.ri_energy_nj > 0 else { return nil }
        return Double(info.ri_energy_nj) / 1_000_000_000
    }
}
