import RecallCore

public enum CaptureInterval {
    public static func isValid(_ seconds: Double) -> Bool {
        seconds.isFinite && seconds >= UserSettings.minimumCaptureInterval
    }
}
