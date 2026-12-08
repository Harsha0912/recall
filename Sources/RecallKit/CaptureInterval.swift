import RecallCore

/// Checks the `--interval` value of `recall capture`.
public enum CaptureInterval {
    /// True when `seconds` is a real number of at least
    /// `UserSettings.minimumCaptureInterval`.
    ///
    /// `nan` and `inf` parse as numbers, so they need their own check. Every
    /// comparison with NaN is false, so `nan < 0.5` let it through and the
    /// capture loop then spun without waiting.
    public static func isValid(_ seconds: Double) -> Bool {
        seconds.isFinite && seconds >= UserSettings.minimumCaptureInterval
    }
}
