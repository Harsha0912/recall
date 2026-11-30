/// Which running apps the system audio stream must not hear.
///
/// ScreenCaptureKit removes the sound of every app a filter excludes, so
/// excluding an app from the system audio filter keeps its sound out of
/// the recording. Apps play sound from helper processes too (Chrome's
/// audio runs in "com.google.Chrome.helper"), so a helper whose bundle ID
/// starts with the app's bundle ID and a dot is excluded with it.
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
}

/// Returns the bundle IDs whose sound must not be recorded right now. The
/// app passes one that also silences a browser while it has a private
/// window, a blocked site or a page it cannot check (`AudioPrivacySurvey`
/// in RecallScreen). Asked at start and every two seconds while system
/// audio records.
public typealias SilencedApps = @Sendable () async -> Set<String>
