import RecallAudio
import RecallCore
import RecallScreen

public enum SystemAudioPrivacy {
    public static func silence(exclusions: ExclusionList) async -> AudioSilence {
        silence(from: await AudioPrivacySurvey.current(exclusions: exclusions))
    }

    static func silence(from privacy: AudioPrivacy) -> AudioSilence {
        AudioSilence(
            bundleIDs: privacy.excludedBundleIDs,
            everything: privacy.browserInDoubt,
            reason: privacy.reason,
            details: privacy.unreadWindows.map(\.line)
        )
    }
}
