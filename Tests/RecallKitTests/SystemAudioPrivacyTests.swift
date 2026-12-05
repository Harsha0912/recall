import RecallScreen
import Testing

@testable import RecallKit

@Test func theSilenceReasonNamesEveryKindOfWindowInDoubt() {
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: [.privateWindow(app: "Google Chrome"), .blockedSite(app: "Google Chrome")]
    )

    let silence = SystemAudioPrivacy.silence(from: privacy)

    #expect(silence.everything)
    #expect(
        silence.reason == "a private window in Google Chrome and a blocked site in Google Chrome"
    )
}
