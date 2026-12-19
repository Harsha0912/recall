import Foundation
import RecallCore

struct PasswordLines {
    private var exact = Set<String>()
    private var editable: [String: [String]] = [:]

    mutating func remember(_ secret: Redactor.Secret, sameTitle: Bool) {
        guard secret.mask == RedactionRule.passwordAssignment.mask,
            let value = Self.comparison(secret.text.trimmingCharacters(in: .whitespaces))
        else { return }
        exact.insert(value)
        if sameTitle && value.count >= 8 {
            editable[String(value.prefix(8)), default: []].append(value)
        }
    }

    func additionalMasks(in text: String) -> [Redactor.Secret] {
        guard !exact.isEmpty else { return [] }
        var seen = Set<String>()
        var masks = [Redactor.Secret]()
        for line in text.split(whereSeparator: \.isNewline) {
            let token = line.trimmingCharacters(in: .whitespaces)
            guard let value = Self.comparison(token), matches(value),
                seen.insert(token).inserted
            else { continue }
            masks.append(Redactor.Secret(text: token, mask: RedactionRule.passwordAssignment.mask))
        }
        return masks
    }

    static func maskStandalone(_ secrets: [Redactor.Secret], in text: String) -> String {
        let values = Set(secrets.map(\.text))
        var output = ""
        var start = text.startIndex
        for line in text.split(whereSeparator: \.isNewline) {
            let token = line.trimmingCharacters(in: .whitespaces)
            guard values.contains(token), let range = line.range(of: token, options: .literal)
            else { continue }
            output += text[start..<range.lowerBound]
            output += RedactionRule.passwordAssignment.mask
            start = range.upperBound
        }
        guard start != text.startIndex else { return text }
        output += text[start...]
        return output
    }

    private func matches(_ value: String) -> Bool {
        if exact.contains(value) { return true }
        guard value.count >= 8, let candidates = editable[String(value.prefix(8))] else {
            return false
        }
        return candidates.contains { value.hasPrefix($0) || $0.hasPrefix(value) }
    }

    private static func comparison(_ token: String) -> String? {
        guard !token.isEmpty, token.utf8.count <= 512, !token.contains(where: \.isWhitespace)
        else { return nil }
        let visible = token.unicodeScalars.filter { $0.properties.generalCategory != .format }
        let value = String(String.UnicodeScalarView(visible))
        return value.count >= 4 ? value : nil
    }
}
