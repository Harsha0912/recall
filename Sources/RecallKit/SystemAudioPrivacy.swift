import RecallAudio
import RecallCore
import RecallScreen

/// What system audio must not hear, for the app and `recall audio record`:
/// the exclusion list's apps one by one, and nothing at all while a
/// browser window is in doubt (`AudioPrivacySurvey`).
public enum SystemAudioPrivacy {
    public static func silence(exclusions: ExclusionList) async -> AudioSilence {
        let privacy = await AudioPrivacySurvey.current(exclusions: exclusions)
        return AudioSilence(
            bundleIDs: privacy.excludedBundleIDs,
            everything: privacy.browserInDoubt,
            reason: privacy.browserInDoubt
                ? "a browser window is private, blocked or unreadable" : nil
        )
    }
}
