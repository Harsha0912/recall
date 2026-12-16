import Foundation

struct UpdateChannel: Equatable, Sendable {
    let name: String
    let reviewKey: Data
    let sequence: UInt64

    init?(info: [String: Any]) throws {
        if info["RecallUpdateChannel"] == nil, info["RecallUpdateReviewKey"] == nil,
            info["RecallUpdateSequence"] == nil
        {
            return nil
        }
        guard let name = info["RecallUpdateChannel"] as? String,
            name.utf8.count <= 64, name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._-]*/) != nil,
            let encoded = info["RecallUpdateReviewKey"] as? String, encoded.utf8.count == 44,
            let key = Data(base64Encoded: encoded), key.count == 32,
            key.base64EncodedString() == encoded, key.contains(where: { $0 != 0 }),
            let raw = info["RecallUpdateSequence"] as? String,
            let number = UInt64(raw), number > 0, String(number) == raw
        else { throw UpdateIdentity.Failure.invalidBundle }
        self.name = name
        self.reviewKey = key
        self.sequence = number
    }

    func permits(
        _ next: Self?,
        review: (payload: UpdateAssessment.Review, key: Data)?
    ) -> Bool {
        guard let next, name == next.name, reviewKey == next.reviewKey, sequence < next.sequence
        else { return false }
        guard let review else { return true }
        return review.key == reviewKey && review.payload.channel == name
            && review.payload.installedSequence == sequence
            && review.payload.candidateSequence == next.sequence
    }
}
