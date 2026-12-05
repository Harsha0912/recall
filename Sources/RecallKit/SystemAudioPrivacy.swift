import RecallAudio
import RecallCore
import RecallScreen

public enum SystemAudioPrivacy {
    public static func silence(exclusions: ExclusionList) async -> AudioSilence {
        let privacy = await AudioPrivacySurvey.current(exclusions: exclusions)
        return AudioSilence(
            bundleIDs: privacy.excludedBundleIDs,
            everything: privacy.browserInDoubt,
            reason: privacy.doubt?.reason,
            details: privacy.unreadWindows.map(\.line)
        )
    }
}
