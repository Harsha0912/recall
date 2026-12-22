import CryptoKit
import Foundation
import Testing

@testable import RecallStorage

private let zeroCode = RecoveryCode(secret: Data(repeating: 0, count: 16))

private func makeKeys() throws -> RecoveryKeys {
    try RecoveryKeys(database: DatabaseKey.random(), media: DatabaseKey.random())
}

private func redigested(_ locked: Data, _ change: (inout Data) -> Void) -> Data {
    var body = Data(locked.dropLast(SHA256.byteCount))
    change(&body)
    return body + Data(SHA256.hash(data: body))
}

@Test func recoveryCodeReadsBackHoweverItIsTyped() throws {
    for _ in 0..<200 {
        let code = RecoveryCode()
        let text = code.text
        let groups = text.split(separator: "-")
        #expect(groups.count == 7 && groups.allSatisfy { $0.count == 4 })
        #expect(try RecoveryCode(typed: text) == code)
        #expect(try RecoveryCode(typed: text.lowercased()) == code)
        #expect(try RecoveryCode(typed: groups.joined(separator: " ") + "\n") == code)
        #expect(try RecoveryCode(typed: text.replacingOccurrences(of: "-", with: "–")) == code)
        let lookalikes = text.replacingOccurrences(of: "0", with: "o")
            .replacingOccurrences(of: "1", with: "l")
        #expect(try RecoveryCode(typed: lookalikes) == code)
    }
}

@Test func recoveryCodesAreDifferentEachTime() {
    #expect(Set((0..<500).map { _ in RecoveryCode().text }).count == 500)
}

@Test func recoveryCodeFormatStaysReadableByLaterVersions() throws {
    let secret = Data((0..<16).map { UInt8($0 * 17) })
    #expect(RecoveryCode(secret: secret).text == "008J-4CT4-ANK7-F24S-NAXW-SQFE-ZZ9G")
    #expect(try RecoveryCode(typed: "008J-4CT4-ANK7-F24S-NAXW-SQFE-ZZ9G").secret == secret)
}

@Test func recoveryCodeCatchesTypingMistakes() throws {
    let text = RecoveryCode(secret: Data((0..<16).map { UInt8($0 * 17) })).text
    let compact = Array(text.filter { $0 != "-" })
    var missed = 0
    var tried = 0
    for index in compact.indices {
        for wrong in "0123456789ABCDEFGHJKMNPQRSTVWXYZ" where wrong != compact[index] {
            var typed = compact
            typed[index] = wrong
            tried += 1
            do {
                _ = try RecoveryCode(typed: String(typed))
                missed += 1
            } catch RecoveryCodeError.mistyped {}
        }
    }
    #expect(tried == 28 * 31)
    #expect(missed <= 3)
}

@Test func recoveryCodeRejectsTheWrongShape() {
    #expect(throws: RecoveryCodeError.wrongLength(0)) { try RecoveryCode(typed: " - ") }
    #expect(throws: RecoveryCodeError.wrongLength(27)) {
        try RecoveryCode(typed: String(zeroCode.text.dropLast()))
    }
    #expect(throws: RecoveryCodeError.wrongLength(29)) {
        try RecoveryCode(typed: zeroCode.text + "0")
    }
    for odd in ["U", "é", "🙂", "٣"] {
        #expect(throws: RecoveryCodeError.unknownCharacter) {
            try RecoveryCode(typed: odd + zeroCode.text.dropFirst())
        }
    }
}

@Test func recoveryCodeUnlocksBothKeysOnAnEmptyMac() throws {
    let oldMac = InMemoryKeyStore()
    let database = try oldMac.loadOrCreateKey(named: .database)
    let media = try oldMac.loadOrCreateKey(named: .media)
    let code = RecoveryCode()

    let locked = try RecoveryKeys(from: oldMac).locked(with: code)
    let restored = try RecoveryKeys(
        unlocking: locked,
        with: try RecoveryCode(typed: code.text)
    )

    #expect(restored.database == database)
    #expect(restored.media == media)
}

@Test func lockedKeysFormatStaysReadableByLaterVersions() throws {
    let locked = try #require(
        Data(
            base64Encoded:
                "UkNMSwGymg1ynYFUrtDU6XwkxotBAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9kZWZn"
                + "aGlqa2xtbm+OpYboc+LbS4JVw5CvszjPDrG2O9CWebxL+DhrEh6gOq6jOBJB7eFmjzp33+W9fLXb"
                + "9N3pevqrLeyUQV+opnypgJ00z5kVXxWQs1wxU+m85bBqC3PpVDmFeLrxeoIvkiNrZ0vPyd0+P9As"
                + "kkR8Pj4d"
        )
    )
    let keys = try RecoveryKeys(
        unlocking: locked,
        with: RecoveryCode(secret: Data((0..<16).map { UInt8($0 * 17) }))
    )
    #expect(keys.database == Data(repeating: 0xD1, count: 32))
    #expect(keys.media == Data(repeating: 0x3E, count: 32))
}

@Test func aWrongCodeOpensNothing() throws {
    let locked = try makeKeys().locked(with: RecoveryCode())
    #expect(throws: RecoveryKeysError.wrongCode) {
        try RecoveryKeys(unlocking: locked, with: RecoveryCode())
    }
}

@Test func aReplacedCodeNoLongerOpensTheNewFile() throws {
    let keys = try makeKeys()
    let old = RecoveryCode()
    let new = RecoveryCode()
    let replaced = try keys.locked(with: new)
    #expect(try RecoveryKeys(unlocking: replaced, with: new) == keys)
    #expect(throws: RecoveryKeysError.wrongCode) {
        try RecoveryKeys(unlocking: replaced, with: old)
    }
}

@Test func everyDamagedOrShortenedKeyFileIsRefused() throws {
    let code = RecoveryCode()
    let locked = try makeKeys().locked(with: code)
    #expect(locked.count == RecoveryKeys.lockedBytes)
    for index in locked.indices {
        var damaged = locked
        damaged[index] ^= 1
        let flipped = index < 4 ? RecoveryKeysError.notRecoveryKeys : .damaged
        #expect(throws: flipped) {
            try RecoveryKeys(unlocking: damaged, with: code)
        }
        let cut = index <= 4 ? RecoveryKeysError.notRecoveryKeys : .damaged
        #expect(throws: cut) {
            try RecoveryKeys(unlocking: locked.prefix(index), with: code)
        }
    }
    #expect(throws: RecoveryKeysError.damaged) {
        try RecoveryKeys(unlocking: locked + Data([0]), with: code)
    }
    #expect(throws: RecoveryKeysError.damaged) {
        try RecoveryKeys(unlocking: locked.dropLast(), with: code)
    }
    #expect(throws: RecoveryKeysError.notRecoveryKeys) {
        try RecoveryKeys(unlocking: Data(), with: code)
    }
}

@Test func aFileChangedOnPurposeIsRefusedEvenWithAFreshChecksum() throws {
    let code = RecoveryCode()
    let locked = try makeKeys().locked(with: code)
    for index in 5..<(locked.count - SHA256.byteCount) {
        let forged = redigested(locked) { $0[index] ^= 1 }
        #expect(throws: RecoveryKeysError.wrongCode) {
            try RecoveryKeys(unlocking: forged, with: code)
        }
    }
    #expect(throws: RecoveryKeysError.unsupportedVersion(2)) {
        try RecoveryKeys(unlocking: redigested(locked) { $0[4] = 2 }, with: code)
    }
}

@Test func aKeyFileSaysWhichKeysItHoldsWithoutTheCode() throws {
    let keys = try makeKeys()
    let locked = try keys.locked(with: RecoveryCode())
    #expect(try RecoveryKeys.fingerprint(ofLocked: locked) == keys.fingerprint)
    #expect(
        try RecoveryKeys(database: keys.database, media: keys.media).fingerprint
            == keys.fingerprint
    )
    #expect(try makeKeys().fingerprint != keys.fingerprint)
    let halves = [
        try RecoveryKeys(database: keys.database, media: DatabaseKey.random()),
        try RecoveryKeys(database: DatabaseKey.random(), media: keys.media),
        try RecoveryKeys(database: keys.media, media: keys.database),
    ]
    #expect(halves.allSatisfy { $0.fingerprint != keys.fingerprint })
    #expect(throws: RecoveryKeysError.damaged) {
        try RecoveryKeys.fingerprint(ofLocked: locked.dropLast())
    }
}

@Test func lockingTwiceNeverRepeatsBytes() throws {
    let keys = try makeKeys()
    let code = RecoveryCode()
    let first = try keys.locked(with: code)
    let second = try keys.locked(with: code)
    let salts = 21..<53
    #expect(first[salts] != second[salts])
    #expect(first.dropFirst(53).prefix(92) != second.dropFirst(53).prefix(92))
}

@Test func missingOrOddKeysAreReportedInsteadOfCreated() throws {
    let store = InMemoryKeyStore()
    #expect(throws: RecoveryKeysError.missingKey(.database)) { try RecoveryKeys(from: store) }
    #expect(try store.readKey(named: .database) == nil)
    _ = try store.loadOrCreateKey(named: .database)
    #expect(throws: RecoveryKeysError.missingKey(.media)) { try RecoveryKeys(from: store) }
    #expect(try store.readKey(named: .media) == nil)
    #expect(throws: StorageError.self) {
        try RecoveryKeys(database: Data(count: 31), media: DatabaseKey.random())
    }
}

@Test func neitherTheCodeNorAKeyShowsUpInLogsOrErrors() throws {
    let code = RecoveryCode()
    let keys = try makeKeys()
    let locked = try keys.locked(with: code)
    var shown = [
        "\(code)", String(reflecting: code), "\(keys)", String(reflecting: keys),
        "\([code])", "\(Optional(keys) as Any)",
    ]
    dump(code, to: &shown[0])
    dump(keys, to: &shown[2])
    for typed in [String(code.text.dropLast()), code.text + "0", "U" + code.text] {
        do { _ = try RecoveryCode(typed: typed) } catch { shown += ["\(error)"] }
    }
    do { _ = try RecoveryKeys(unlocking: locked, with: RecoveryCode()) } catch {
        shown += ["\(error)"]
    }
    #expect("\(code)" == "RecoveryCode(hidden)")
    #expect(String(reflecting: code) == "RecoveryCode(hidden)")
    #expect("\(keys)" == "RecoveryKeys(hidden)")
    #expect(String(reflecting: keys) == "RecoveryKeys(hidden)")
    #expect(Mirror(reflecting: code).children.isEmpty)
    #expect(Mirror(reflecting: keys).children.isEmpty)
    let secrets = [code.secret, keys.database, keys.media]
    let hidden =
        code.text.split(separator: "-").map(String.init)
        + secrets.map { $0.base64EncodedString() }
        + secrets.map { $0.map { String(format: "%02x", $0) }.joined() }
        + secrets.map { "\(Array($0))" }
    for text in shown {
        for secret in hidden { #expect(!text.contains(secret)) }
    }
    #expect(locked.range(of: keys.database) == nil && locked.range(of: keys.media) == nil)
    #expect(locked.range(of: code.secret) == nil)
}
