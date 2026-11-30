/// Which running apps the system audio stream must not hear.
///
/// ScreenCaptureKit removes the sound of every app a filter excludes, so
/// excluding an app from the system audio filter keeps its sound out of
/// the recording. It only lists apps that have a window, though, and many
/// apps play from a helper process with no window (Chrome's audio runs in
/// "com.google.Chrome.helper"). A listed helper is excluded with its app;
/// sound from an unlisted one cannot be left out by itself, which is why
/// `AudioSilence.everything` exists.
public enum SystemAudioExclusions {
    /// The process IDs to exclude: every app in `running` whose bundle ID,
    /// or whose parent app's bundle ID, is in `silenced`. Case is ignored,
    /// like macOS does for bundle IDs.
    public static func processIDs(
        running: [(processID: Int32, bundleID: String)],
        silenced: Set<String>
    ) -> Set<Int32> {
        let wanted = silenced.map { $0.lowercased() }
        var excluded = Set<Int32>()
        for app in running {
            let bundleID = app.bundleID.lowercased()
            guard !bundleID.isEmpty else { continue }
            if wanted.contains(where: { bundleID == $0 || bundleID.hasPrefix($0 + ".") }) {
                excluded.insert(app.processID)
            }
        }
        return excluded
    }

    /// Silenced apps that are running but that ScreenCaptureKit does not
    /// list, so they cannot be left out one by one. It lists only apps with
    /// a window: a music app whose window was closed still plays. While any
    /// such app runs, system audio records nothing at all (fail closed).
    /// Only exact bundle IDs count here, so a browser's windowless helper
    /// processes do not silence everything.
    public static func unlistedSilencedApps(
        running: [String],
        listed: [String],
        silenced: Set<String>
    ) -> [String] {
        let wanted = Set(silenced.map { $0.lowercased() })
        let seen = Set(listed.map { $0.lowercased() })
        return running.filter { bundleID in
            let id = bundleID.lowercased()
            return wanted.contains(id) && !seen.contains(id)
        }
    }
}

/// What system audio must not hear right now.
public struct AudioSilence: Equatable, Sendable {
    /// Apps to leave out one by one.
    public var bundleIDs: Set<String>
    /// Hear nothing at all, because some sound we must not record cannot be
    /// left out by itself: a browser with a window we must not record plays
    /// from helper processes ScreenCaptureKit does not list.
    public var everything: Bool
    /// Why everything is silenced, for the status line.
    public var reason: String?

    public init(bundleIDs: Set<String>, everything: Bool = false, reason: String? = nil) {
        self.bundleIDs = bundleIDs
        self.everything = everything
        self.reason = reason
    }
}

/// Returns what system audio must not hear right now. The app passes one
/// that also checks every browser window (`SystemAudioPrivacy` in
/// RecallKit). Asked at start, every two seconds and when an app launches.
public typealias SilencedApps = @Sendable () async -> AudioSilence
