enum PrivateWindowsLine {
    static func words(_ records: Bool) -> String {
        records ? "recorded" : "left out"
    }

    static func text(configured: Bool) -> String {
        let how =
            configured
            ? "\"recordPrivateWindows\": true in config.json"
            : "the default; set \"recordPrivateWindows\": true in config.json to record them"
        return "Private windows: \(words(configured)) (\(how))"
    }

    static func mismatch(configured: Bool?, running: Bool?) -> String? {
        guard let configured, let running, configured != running else { return nil }
        return "Private windows: the running app still has them \(words(running)). "
            + "To apply config.json, look at the Recall menu. "
            + "Unless it says Pause Not Saved, quit and reopen Recall."
    }
}
