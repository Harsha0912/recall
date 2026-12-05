import Foundation

public enum HardwareTier: String, Codable, Sendable {
    case light
    case heavy

    public static let heavyTierMinimumBytes: UInt64 = 16 * 1024 * 1024 * 1024

    public static func forMemory(bytes: UInt64) -> HardwareTier {
        if bytes < heavyTierMinimumBytes {
            return .light
        }
        return .heavy
    }

    public static func current() -> HardwareTier {
        forMemory(bytes: ProcessInfo.processInfo.physicalMemory)
    }
}
