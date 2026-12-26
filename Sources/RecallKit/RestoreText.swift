import Foundation
import RecallStorage

package enum RestoreText {
    package static func result(_ restored: RestoredHistory) -> String {
        guard let madeAt = restored.madeAt else {
            return "Recall found your history already on this Mac and unlocked it."
        }
        let when = madeAt.formatted(date: .abbreviated, time: .shortened)
        var text =
            "Your history is back, up to \(when). Up to 5 minutes of video before that can be "
            + "missing, and what an old Mac recorded after that isn’t in it. "
            + "Only deletes that reached Google Drive were applied. "
            + "Something you deleted while Recall couldn’t reach it can be back. If the "
            + "backup had settings, they replaced the ones here, so check Never Recorded and Hidden "
            + "from AI in Settings before you record. What you excluded on this Mac earlier, or on the old Mac after that "
            + "backup, may not be there."
        if restored.damagedBackups > 0 {
            text += " A newer backup was damaged, so Recall used this one."
        }
        return text
    }

    package static func recordings(_ restored: RestoredHistory, notPlaying: Int?) -> String {
        let isFromDrive = restored.madeAt != nil
        let place = isFromDrive ? "this backup has" : "this Mac and this backup have"
        let text =
            switch notPlaying {
            case nil:
                "Recall couldn’t check which video and audio is on Google Drive. Some may not play."
            case 0? where isFromDrive:
                "All video and audio in this history has a copy on Google Drive and plays from "
                    + "there."
            case 0?:
                "All video and audio in this history is on this Mac or has a copy on Google Drive."
            case 1?:
                "1 recording won’t play, because \(place) no usable copy of it. A storage limit may "
                    + "have removed it. If you used the older Google Drive setting, it may still be "
                    + "in that archive. The rest can play."
            case let count?:
                "\(count) recordings won’t play, because \(place) no usable copy of them. A storage "
                    + "limit may have removed them. If you used the older Google Drive setting, they "
                    + "may still be in its archive. The rest can play."
            }
        guard isFromDrive else { return text }
        return text + " Browser video that Recall saved without an address was never uploaded, so "
            + "it isn’t included."
    }

    package static func withoutWords(_ restored: RestoredHistory, _ clips: Int?) -> String? {
        let isFromDrive = restored.madeAt != nil
        switch clips {
        case nil: return "Recall couldn’t count the sound clips in this history without words."
        case (...0)?: return nil
        case 1?:
            return isFromDrive
                ? "1 sound clip in this history has no words, and Recall won’t add them."
                : "1 sound clip in this history has no words yet."
        case let clips?:
            return isFromDrive
                ? "\(clips) sound clips in this history have no words, and Recall won’t add them."
                : "\(clips) sound clips in this history have no words yet."
        }
    }

    package static let olderArchiveText =
        "This Google account also has video and audio from the older setting that kept old "
        + "recordings there. That setting doesn’t come back. Your time limits apply on "
        + "this Mac, and Recall can’t delete those copies from here. Settings → Storage says how."

    package static func olderArchive(in dataDirectory: URL) -> String? {
        DriveCopiesLeft.note(in: dataDirectory) == nil ? nil : olderArchiveText
    }

    package static func backUpToo(isFromDrive: Bool) -> String {
        "Back Up Everything is off on this Mac. Back Up This Mac turns it on with the same code and "
            + "sends an encrypted copy of this Mac’s history to Google Drive. "
            + (isFromDrive
                ? "Older recordings then take up room there twice until you remove the older "
                    + "backup. " : "")
            + "If you turn it on later in Settings → Storage, you get a new code to save."
    }

    package static func backingUp(isFromDrive: Bool) -> String {
        let started =
            "Your history is back, and this Mac’s first backup has started. It uses the same "
            + "recovery code."
        guard isFromDrive else {
            return started + " If this history came from another backup, keep that backup, and the "
                + "old Mac if you have one, until Settings → Storage says this Mac has its own "
                + "complete backup."
        }
        return started + " Keep the older backup until Settings → Storage says this Mac has its "
            + "own complete backup. If you have an old Mac, keep it too. "
            + FullBackupStatus.quitOldMac
    }

    package static let oldMacsBackup =
        "The backup it came from stays on Google Drive, and older recordings play from there. Keep "
        + "it until Settings → Storage says this Mac has its own complete backup. Something you "
        + "delete here can still be in the older one.\n\n"
        + "If you have an old Mac, keep it until then too. \(FullBackupStatus.quitOldMac) Recall "
        + "doesn’t record while it’s quit. If it runs there, it can delete recordings that this Mac "
        + "still needs."
}
