import AppKit

enum SoundMark {
    static let browsers: Set<String> = [
        "com.google.Chrome",
        "com.microsoft.edgemac",
        "com.brave.Browser",
    ]

    private static let endings = [" \u{1F50A}", " \u{1F507}"]

    static func removed(from title: String, bundleID: String) -> String? {
        guard browsers.contains(bundleID), let ending = endings.first(where: title.hasSuffix),
            title.count > ending.count
        else { return nil }
        return String(title.dropLast(ending.count))
    }

    static func removed(
        from title: String,
        processID: Int32,
        bundleIDOf: (Int32) -> String? = {
            NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
        }
    ) -> String? {
        guard endings.contains(where: title.hasSuffix),
            let bundleID = bundleIDOf(processID)
        else { return nil }
        return removed(from: title, bundleID: bundleID)
    }
}

extension ScreenWindow {
    func marked(by bundleID: String?) -> ScreenWindow {
        var window = self
        window.titleWithoutSoundMark = bundleID.flatMap {
            SoundMark.removed(from: title, bundleID: $0)
        }
        return window
    }
}
