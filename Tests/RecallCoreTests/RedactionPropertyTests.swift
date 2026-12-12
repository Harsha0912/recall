import Foundation
import Testing

@testable import RecallCore

private let redactor = Redactor()
private let alphanumerics = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
private let base64 = alphanumerics + "+/"
private let digits = "0123456789"
private let spaces = [" ", "\t", "\u{00A0}", "\u{2007}", "\u{202F}", "\u{3000}"]
private let zeroWidths = ["\u{200B}", "\u{2060}", "\u{FEFF}"]
private let words = ["the", "note", "for", "team", "see", "below", "ok", "done", "copy", "use"]
private let separators = [" ", "\n", "\t", "\u{00A0}", "\u{3000}", ", ", " (", ") ", "\"", "'"]

private func generator(_ seed: UInt64) -> SeededGenerator {
    SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
}

private func pick(_ options: [String], _ rng: inout SeededGenerator) -> String {
    options.randomElement(using: &rng) ?? ""
}

private func random(
    _ alphabet: String,
    _ counts: ClosedRange<Int>,
    _ rng: inout SeededGenerator
) -> String {
    let count = Int.random(in: counts, using: &rng)
    return String((0..<count).compactMap { _ in alphabet.randomElement(using: &rng) })
}

private func code(_ rng: inout SeededGenerator) -> String {
    random("ABCDEFGHJKLMNPQRSTUVWXYZ", 2...2, &rng) + random("23456789", 2...2, &rng)
        + random("ABCDEFGHJKLMNPQRSTUVWXYZ23456789", 4...8, &rng)
}

private func gap(_ rng: inout SeededGenerator) -> String {
    let count = Int.random(in: 1...3, using: &rng)
    return (0..<count).map { _ in pick(spaces + zeroWidths, &rng) }.joined()
}

private func spelled(_ word: String, _ rng: inout SeededGenerator) -> String {
    guard Bool.random(using: &rng) else { return word }
    let cut = word.index(word.startIndex, offsetBy: Int.random(in: 1..<word.count, using: &rng))
    return String(word[..<cut]) + pick(zeroWidths, &rng) + String(word[cut...])
}

private func placed(_ secret: String, _ rng: inout SeededGenerator) -> String {
    let before = (0..<Int.random(in: 0...3, using: &rng)).map { _ in
        pick(words, &rng) + pick(separators, &rng)
    }
    let after = (0..<Int.random(in: 0...3, using: &rng)).map { _ in
        pick(separators, &rng) + pick(words, &rng)
    }
    return before.joined() + secret + after.joined()
}

@discardableResult
private func expectMasked(
    _ text: String,
    secrets: [String],
    idempotent: Bool = true,
    with redact: (String) -> String
) -> String {
    let once = redact(text)
    let leaked = secrets.filter { once.contains($0) }
    #expect(leaked.isEmpty, "\(text.debugDescription) became \(once.debugDescription)")
    #expect(
        !idempotent || redact(once) == once,
        "redacting \(once.debugDescription) again changed it"
    )
    return once
}

private func token(_ rng: inout SeededGenerator) -> (prefix: String, body: String) {
    let dashed = alphanumerics + "_-"
    let misread = alphanumerics + "|\u{D8}"
    switch Int.random(in: 0...13, using: &rng) {
    case 0:
        return (
            "g" + "h" + pick(["p", "o", "u", "s", "r"], &rng) + "_", random(misread, 36...44, &rng)
        )
    case 1: return ("github" + "_pat_", random(misread + "_", 22...60, &rng))
    case 2: return ("s" + "k-", random(dashed, 20...60, &rng))
    case 3:
        return (
            pick(["AK", "AS"], &rng) + "IA",
            random(digits + "ABCDEFGHIJKLMNOPQRSTUVWXYZ", 16...16, &rng)
        )
    case 4: return ("AI" + "za", random(dashed, 35...35, &rng))
    case 5:
        let prefix = pick(["xoxb", "x0xb", "xoxp", "xoxe", "x0xa", "xapp"], &rng) + "-"
        return (prefix, random(misread + "-", 10...50, &rng))
    case 6:
        return ("gl" + "pat-", random(dashed, 20...40, &rng) + pick(["", ".01.0x1ab2c3d4e"], &rng))
    case 7: return ("wh" + "sec_", random(base64 + "=", 24...48, &rng))
    case 8: return ("GO" + "CSPX-", random(dashed, 24...40, &rng))
    case 9: return ("h" + "f_", random(alphanumerics, 30...40, &rng))
    case 10:
        let prefix = pick(["sk", "pk", "rk"], &rng) + pick(["_live_", "_test_"], &rng)
        return (prefix, random(alphanumerics, 16...40, &rng))
    case 11:
        return ("S" + "G.", random(dashed, 22...22, &rng) + "." + random(dashed, 43...43, &rng))
    case 12: return ("np" + "m_", random(alphanumerics, 36...36, &rng))
    default:
        let parts = (0..<3).map { _ in random(dashed, 5...30, &rng) }
        return ("ey" + "J", parts[0] + ".ey" + "J" + parts[1] + "." + parts[2])
    }
}

@Test(arguments: 1...200)
func generatedTokensAreMaskedWhereverTheyStand(seed: UInt64) {
    var rng = generator(seed)
    let (prefix, body) = token(&rng)
    let text = placed(prefix + body, &rng)
    expectMasked(
        text,
        secrets: [String(body.prefix(10)), String(body.suffix(10))],
        with: redactor.redact
    )
}

private func passwordValue(_ pieces: [String], _ rng: inout SeededGenerator) -> String {
    let closes = Bool.random(using: &rng)
    switch Int.random(in: 0...2, using: &rng) {
    case 0: return pieces.joined()
    case 1: return "'" + pieces.joined(separator: " ") + (closes ? "'" : "")
    default:
        let inner = pieces.joined(separator: pick([" ", "\\\"", " \\\" "], &rng))
        return "\"" + inner + (closes ? "\"" : "")
    }
}

private func curlCredentials(_ pieces: [String], _ rng: inout SeededGenerator) -> String {
    let user = pick(
        ["admin", "''", "\"\"", "'admin'", "\"my user\"", "'a:b'", #""ad\"min""#, #"'a'"b""#],
        &rng
    )
    let spaced = pieces.joined(separator: " ")
    let quote = pick(["'", "\""], &rng)
    switch Int.random(in: 0...4, using: &rng) {
    case 0: return user + ":" + pieces.joined()
    case 1: return quote + "admin:" + spaced + (Bool.random(using: &rng) ? quote : "")
    case 2: return "\"admin:" + pieces.joined(separator: "\\\"") + "\""
    case 3:
        let name = pick(["admin\\:", "ad\\" + quote + "min:"], &rng)
        return quote + name + pieces.joined() + quote
    default:
        let open = pick(["'", "\"", "$'"], &rng)
        return user + ":" + open + spaced + (open == "\"" ? "\"" : "'")
    }
}

private func passwordInContext(_ pieces: [String], _ rng: inout SeededGenerator) -> String {
    let word = spelled(
        pick(["password", "Password", "PASSWORD", "passwd", "pwd", "passphrase"], &rng),
        &rng
    )
    let value = passwordValue(pieces, &rng)
    switch Int.random(in: 0...8, using: &rng) {
    case 0:
        let name =
            Bool.random(using: &rng)
            ? pick(["", "db_", "user"], &rng) + word
            : pick(["DB", "SMTP"], &rng) + spelled("_PASS", &rng)
        let quote = pick(["", "\""], &rng)
        let gaps = (gap(&rng), gap(&rng))
        return quote + name + quote + gaps.0 + pick([":", "="], &rng) + gaps.1 + value
    case 1:
        let gaps = (gap(&rng), gap(&rng))
        return "my " + spelled(pick(["password", "passcode", "passphrase"], &rng), &rng) + gaps.0
            + pick(["is", "was"], &rng) + pick(["", ":"], &rng) + gaps.1 + value
    case 2:
        return "app" + pick(spaces, &rng) + "--" + pick(["", "db-"], &rng) + word + gap(&rng)
            + value + " -v"
    case 3:
        let head = pick(
            [" ", " -s ", " https://x.example \\\n  ", " https://x.example \\\r\n  "],
            &rng
        )
        let flag = pick(["-u", "--user"], &rng) + (Bool.random(using: &rng) ? "=" : gap(&rng))
        return "curl" + head + flag + curlCredentials(pieces, &rng)
            + pick(["", " https://x.example"], &rng)
    case 4:
        let head = pick(["mysql -u root", "mysqldump shop \\\n ", "mysqladmin \\\r\n "], &rng)
        return head + pick(spaces + zeroWidths, &rng) + "-p" + value + " shop"
    case 5:
        let header = pick(["", "Authorization: ", "-H 'Authorization: "], &rng)
        return header + pick(["Bearer", "bearer"], &rng) + gap(&rng) + pieces.joined(separator: ".")
            + "x" + code(&rng)
    case 6:
        let quote = pick(["", "\"", "'"], &rng)
        let padding = pick(["", "=", "=="], &rng)
        return quote + "Authorization" + quote + ":" + gap(&rng) + quote + "Basic" + gap(&rng)
            + pieces.joined() + padding + quote
    case 7:
        let name = pick(["password", "db_password", "DB_PASS"], &rng)
        return "<\(name)>" + pieces.joined(separator: " ") + "</\(name)>"
    default:
        return pick(["https", "postgres", "redis"], &rng) + "://admin:" + pieces.joined()
            + "@db.example.com/x"
    }
}

@Test(arguments: 1...200)
func generatedPasswordsAreMaskedAfterAnyGap(seed: UInt64) {
    var rng = generator(seed)
    let pieces = (0..<Int.random(in: 1...3, using: &rng)).map { _ in code(&rng) }
    let text = placed(passwordInContext(pieces, &rng), &rng)
    expectMasked(text, secrets: pieces, idempotent: false, with: redactor.redact)
}

@Test(arguments: 1...200)
func secretsInEscapedAddressesAreMasked(seed: UInt64) {
    var rng = generator(seed)
    let secrets: [String]
    let target: String
    switch Int.random(in: 0...2, using: &rng) {
    case 0:
        secrets = groups(cardNumber(&rng), sizes: [4, 4, 4, 4])
        target = "q=" + secrets.joined(separator: pick(["+", "%20", "%2520", "%2B", "-"], &rng))
    case 1:
        secrets = (0..<Int.random(in: 1...3, using: &rng)).map { _ in code(&rng) }
        let name = pick(["pwd", "password", "pass"], &rng)
        target = name + "=" + secrets.joined(separator: pick(["+", "%20", "%2B"], &rng))
    default:
        secrets = (0..<Int.random(in: 1...3, using: &rng)).map { _ in code(&rng) }
        let name = pick(["token", "access_token", "code"], &rng)
        target = name + "=" + secrets.joined(separator: pick(["+", "%2F", ""], &rng))
    }
    let junk = pick(["off=100%", "x=%zz", "x=%C3", "x=%", "p=a%2Fb", "hl=en"], &rng)
    let query = [target, junk].shuffled(using: &rng).joined(separator: "&")
    expectMasked(
        "https://www.example.com/search?" + query,
        secrets: secrets,
        with: redactor.redactURL
    )
}

private func number(_ prefix: String, length: Int, _ rng: inout SeededGenerator) -> String {
    let start = prefix.compactMap(\.wholeNumberValue)
    let middle = (start.count..<length - 1).map { _ in Int.random(in: 0...9, using: &rng) }
    let check = (0...9).first { SecretChecks.passesLuhn(start + middle + [$0]) } ?? 0
    return (start + middle + [check]).map(String.init).joined()
}

private func cardNumber(_ rng: inout SeededGenerator, length: Int = 16) -> String {
    let prefixes = [
        "4", "51", "55", "2221", "2720", "34", "37", "6011", "65", "35", "2200", "2204", "81", "82",
    ]
    return number(pick(prefixes, &rng), length: length, &rng)
}

private func groups(_ number: String, sizes: [Int]) -> [String] {
    var rest = Substring(number)
    var result: [String] = []
    for size in sizes where !rest.isEmpty {
        result.append(String(rest.prefix(size)))
        rest = rest.dropFirst(size)
    }
    return rest.isEmpty ? result : result + [String(rest)]
}

private func phone(_ separator: String, _ rng: inout SeededGenerator) -> String {
    random("23456789", 1...1, &rng) + random(digits, 2...2, &rng) + separator
        + random(digits, 3...3, &rng) + separator + random(digits, 4...4, &rng)
}

@Test(arguments: 1...200)
func generatedCardsAreMaskedWholeInAnyLayout(seed: UInt64) {
    var rng = generator(seed)
    let card = cardNumber(&rng, length: Int.random(in: 13...19, using: &rng))
    let amex = card.count == 15 && Bool.random(using: &rng)
    let parts = groups(card, sizes: amex ? [4, 6, 5] : [4, 4, 4, 4])
    let wide = (parts.last?.count ?? 0) >= 3 && Bool.random(using: &rng)
    let separator =
        wide
        ? pick(["    ", "      ", " \t - \t "], &rng)
        : pick(["", " ", "-", ".", " - ", "  ", "\u{00A0}", "\n"], &rng)
    let standard = card.count == 16 || amex
    let columns = wide && standard
    let before =
        columns
        ? pick(["", random(digits, 1...3, &rng) + separator], &rng)
        : wide ? "" : pick(["", phone("-", &rng) + "\n", phone(" ", &rng) + " "], &rng)
    let after =
        wide
        ? pick(
            ["", separator + random(digits, 1...2, &rng), " 1", "      12/28"]
                + (columns ? [separator + random(digits, 3...3, &rng) + separator + "12/27"] : []),
            &rng
        )
        : pick(["", " " + random(digits, 1...3, &rng)], &rng)
    let text = placed(before + parts.joined(separator: separator) + after, &rng)
    let output = redactor.redact(text)
    let allowedDigits = (before + after).filter(\.isNumber).count
    #expect(
        output.contains("[REDACTED:card]") && output.filter(\.isNumber).count <= allowedDigits,
        "\(text.debugDescription) became \(output.debugDescription)"
    )
    #expect(
        redactor.redact(output) == output,
        "redacting \(output.debugDescription) again changed it"
    )
}

@Test(arguments: 1...200)
func ordinaryNumbersAndLabelsAreKept(seed: UInt64) {
    var rng = generator(seed)
    let style = pick(["-", " ", "."], &rng)
    let phones = (0..<Int.random(in: 2...8, using: &rng)).map { _ in phone(style, &rng) }
    let shortNumbers = (0..<4).map { _ in
        pick(words + ["curl", "mysql"], &rng) + " "
            + random(digits, 1...12, &rng)
    }
    let length = Int.random(in: 13...19, using: &rng)
    let prefixes = ["0", "1", "7", "9", "80", "83", "89", "2199", "2205", "2220", "2721", "2999"]
    let reference = number(pick(prefixes, &rng), length: length, &rng)
    let shownReference =
        length == 16 ? groups(reference, sizes: [4, 4, 4, 4]).joined(separator: style) : reference
    let lines = [
        phones.joined(separator: pick(["\n", "\r\n"], &rng)),
        shortNumbers.joined(separator: " ") + " ok",
        "ref " + shownReference + " ok",
        "Password:"
            + (0..<Int.random(in: 0...3, using: &rng)).map { _ in pick(spaces, &rng) }.joined()
            + "\nForgot your password?",
    ]
    let text = lines.shuffled(using: &rng).joined(separator: "\n")
    let output = redactor.redact(text)
    #expect(output == text, "\(text.debugDescription) became \(output.debugDescription)")
}

@Test(arguments: 1...200)
func privateKeyBodiesAreMaskedBehindAnyLinePrefix(seed: UInt64) {
    var rng = generator(seed)
    let marker = pick(
        ["", "  ", "    ", "\t", "> ", "> > ", "- ", "* ", "+ ", "1. ", "12. "],
        &rng
    )
    let rest = Bool.random(using: &rng) ? marker : String(repeating: " ", count: marker.count)
    let label = pick(
        ["RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY", "PGP PRIVATE KEY BLOCK"],
        &rng
    )
    let body =
        (0..<Int.random(in: 1...4, using: &rng)).map { _ in random(base64, 64...64, &rng) }
        + [random(base64, 8...40, &rng) + pick(["", "=", "=="], &rng)]
    let checksum =
        label.hasPrefix("PGP") && Bool.random(using: &rng)
        ? ["=" + random(base64, 4...4, &rng)] : []
    let hasBegin = Bool.random(using: &rng)
    let hasEnd = !hasBegin || Bool.random(using: &rng)
    let keyLines =
        (hasBegin ? ["-----BEGIN " + label + "-----"] : [])
        + body.map { $0 + pick(["", "  ", "\t"], &rng) } + checksum
        + (hasEnd ? ["-----END " + label + "-----"] : [])
    let above =
        ["Keys:"]
        + (0..<Int.random(in: 0...3, using: &rng)).map { _ in
            pick(["- ", "* ", "+ ", "1. ", "> "], &rng)
                + pick(["Inbox", "Sent", "keep", "this", "cheers"], &rng)
        }
    let below = hasEnd ? [pick(["Thanks", "after", "  cert: none"], &rng)] : []
    let prefixed = keyLines.enumerated().map { ($0.offset == 0 ? marker : rest) + $0.element }
    let text = (above + prefixed + below).joined(separator: pick(["\n", "\r\n"], &rng))
    let secrets = body.flatMap { [String($0.prefix(12)), String($0.suffix(12))] }
    let output = expectMasked(text, secrets: secrets, with: redactor.redact)
    let kept = (above + below).filter { !output.contains($0) }
    #expect(kept.isEmpty, "\(text.debugDescription) lost \(kept)")
}

@Test(arguments: 1...200)
func puttyPrivateLinesAreMaskedAtAnyIndent(seed: UInt64) {
    var rng = generator(seed)
    let indents = ["", "  ", "    ", "\t"]
    let privateLines = (0..<Int.random(in: 1...6, using: &rng)).map { _ in
        random(base64 + "=", 8...64, &rng)
    }
    let mac = random("0123456789abcdef", 64...64, &rng)
    let lines =
        [
            "ppk: |", "Public-Lines: 1", random(base64, 64...64, &rng),
            "Private-Lines: \(privateLines.count)",
        ]
        + privateLines.map { $0 + pick(["", " ", "\t"], &rng) } + ["Private-MAC: " + mac]
    let text = lines.map { pick(indents, &rng) + $0 }.joined(separator: "\n") + "\nafter"
    let secrets = privateLines.flatMap { [String($0.prefix(12)), String($0.suffix(12))] } + [mac]
    let output = expectMasked(text, secrets: secrets, with: redactor.redact)
    #expect(
        output.contains("Public-Lines: 1") && output.hasSuffix("\nafter"),
        "\(output.debugDescription)"
    )
}
