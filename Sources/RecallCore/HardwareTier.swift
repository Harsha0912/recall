import Foundation

/// How much work this Mac can take on for transcription.
///
/// An 8 GB MacBook Air must stay responsive, so it gets small models.
/// A machine with lots of memory can run bigger, more accurate models.
public enum HardwareTier: String, Codable, Sendable {
    case light
    case heavy

    /// Macs with less memory than this get the light tier.
    public static let heavyTierMinimumBytes: UInt64 = 16 * 1024 * 1024 * 1024

    /// Picks a tier from a memory size in bytes.
    ///
    /// Tests call this with made-up numbers, so they do not depend on the
    /// machine that runs them.
    public static func forMemory(bytes: UInt64) -> HardwareTier {
        if bytes < heavyTierMinimumBytes {
            return .light
        }
        return .heavy
    }

    /// Picks a tier for the Mac we are running on right now.
    public static func current() -> HardwareTier {
        forMemory(bytes: ProcessInfo.processInfo.physicalMemory)
    }
}
