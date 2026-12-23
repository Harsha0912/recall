import Foundation
import RecallStorage

package enum SavedCodeCheck: Equatable, Sendable {
    case incomplete, wrong, right

    package static let endLength = 4

    package init(_ typed: String, for code: RecoveryCode) {
        let entered = Self.plain(typed)
        let whole = Self.plain(code.text)
        if entered == whole || entered == String(whole.suffix(Self.endLength)) {
            self = .right
        } else if entered.count < Self.endLength || whole.hasPrefix(entered) {
            self = .incomplete
        } else {
            self = .wrong
        }
    }

    private static func plain(_ text: String) -> String {
        String(
            text.uppercased().compactMap { character -> Character? in
                switch character {
                case "O": "0"
                case "I", "L": "1"
                default: character.isLetter || character.isNumber ? character : nil
                }
            }
        )
    }
}
