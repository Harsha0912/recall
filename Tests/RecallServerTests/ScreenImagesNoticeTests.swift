import RecallKit
import Testing

@testable import RecallServer

@Test func anAIAppIsToldThatScreenImagesComeWithALaterUpdate() {
    let note = VisualTool.unavailable
    #expect(note.hasPrefix("Unavailable. Nothing was shared."))
    #expect(note.contains("can't send screen images to AI apps yet"))
    #expect(note.contains("That comes with a later update."))
    #expect(note.contains("Do not assume permission is pending"))
}

@Test func theNoticesSayThatAChoiceMadeNowCountsLater() {
    for notice in [ScreenImagesNotice.person, ScreenImagesNotice.brief] {
        #expect(notice.hasPrefix("Images don’t work yet"))
        #expect(notice.contains("takes effect with a later update."))
    }
    #expect(ScreenImagesNotice.person.contains("Allow only what you want to share."))
}

@Test func aTestCardDoesNotSoundAsIfRealImagesWork() {
    for note in [VisualCheckTool.confirmedNote, VisualCheckTool.reviewNote] {
        #expect(note.contains("Real screen images aren't sent yet."))
    }
}
