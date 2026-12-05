import RecallAudio
import RecallCore
import RecallScreen

public enum SystemAudioPrivacy {
    public static func silence(
        exclusions: ExclusionList,
        memory: BrowserAddressMemory? = nil
    ) async -> AudioSilence {
        silence(from: await AudioPrivacySurvey.current(exclusions: exclusions, memory: memory))
    }

    static func silence(from privacy: AudioPrivacy) -> AudioSilence {
        var whilePlaying: [PlaybackSilence] = []
        var covered = Set<AudioDoubt>()
        for browser in privacy.browsers {
            let mappable =
                PlaybackMapping.isMappable(browserBundleID: browser.bundleID)
                && browser.doubts.allSatisfy { $0.situation != nil }
            guard mappable else { continue }
            covered.formUnion(browser.doubts)
            whilePlaying.append(
                PlaybackSilence(
                    processID: browser.processID,
                    bundleID: browser.bundleID,
                    name: browser.name,
                    situation: browser.situation,
                    fallback: AudioPrivacy(excludedBundleIDs: [], doubts: browser.doubts).reason
                        ?? "privacy"
                )
            )
        }
        let kept = privacy.doubts.filter { !covered.contains($0) }
        return AudioSilence(
            bundleIDs: privacy.excludedBundleIDs,
            everything: !kept.isEmpty,
            reason: AudioPrivacy(excludedBundleIDs: [], doubts: kept).reason,
            details: privacy.unreadWindows.map(\.line),
            whilePlaying: whilePlaying
        )
    }
}
