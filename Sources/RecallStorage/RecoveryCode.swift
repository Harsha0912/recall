import CryptoKit
import Foundation

public struct RecoveryCode: Equatable, Sendable {
    static let secretBytes = 16
    static let characterCount = 28
    static let groupSize = 4
    private static let checkBits = 12
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    let secret: Data

    public init() {
        secret = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    init(secret: Data) {
        precondition(secret.count == Self.secretBytes)
        self.secret = secret
    }

    public init(typed text: String) throws {
        var values: [UInt8] = []
        for character in text.uppercased() where !Self.isSeparator(character) {
            guard let value = Self.value(of: character) else {
                throw RecoveryCodeError.unknownCharacter
            }
            values.append(value)
        }
        guard values.count == Self.characterCount else {
            throw RecoveryCodeError.wrongLength(values.count)
        }
        let bits = values.flatMap { value in (0..<5).reversed().map { value >> $0 & 1 } }
        let secret = Data(
            stride(from: 0, to: Self.secretBytes * 8, by: 8).map { start in
                bits[start..<start + 8].reduce(0) { $0 << 1 | $1 }
            }
        )
        guard Array(bits.suffix(Self.checkBits)) == Self.check(for: secret) else {
            throw RecoveryCodeError.mistyped
        }
        self.secret = secret
    }

    public var text: String {
        let bits = secret.flatMap(Self.bits) + Self.check(for: secret)
        let characters = stride(from: 0, to: bits.count, by: 5).map { start in
            Self.alphabet[bits[start..<start + 5].reduce(0) { $0 << 1 | Int($1) }]
        }
        return stride(from: 0, to: characters.count, by: Self.groupSize)
            .map { String(characters[$0..<$0 + Self.groupSize]) }
            .joined(separator: "-")
    }

    private static func check(for secret: Data) -> [UInt8] {
        let digest = SHA256.hash(data: Data("recall recovery code 1".utf8) + secret)
        return Array(digest.flatMap(bits).prefix(checkBits))
    }

    private static func bits(of byte: UInt8) -> [UInt8] {
        (0..<8).reversed().map { byte >> $0 & 1 }
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || "-\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}".contains(character)
    }

    private static func value(of character: Character) -> UInt8? {
        let known: Character =
            switch character {
            case "O": "0"
            case "I", "L": "1"
            default: character
            }
        return alphabet.firstIndex(of: known).map(UInt8.init)
    }
}

extension RecoveryCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "RecoveryCode(hidden)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum RecoveryCodeError: Error, Equatable, Sendable, CustomStringConvertible {
    case unknownCharacter
    case wrongLength(Int)
    case mistyped

    public var description: String {
        switch self {
        case .unknownCharacter:
            "A recovery code has only letters and numbers, and never the letter U."
        case .wrongLength(let count):
            "A recovery code has \(RecoveryCode.characterCount) letters and numbers. "
                + "This one has \(count)."
        case .mistyped:
            "That recovery code has a typing mistake. Check each group and try again."
        }
    }
}
