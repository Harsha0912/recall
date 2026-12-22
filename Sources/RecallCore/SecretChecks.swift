import Foundation

public enum SecretChecks {
    public static func isCardNumber(_ candidate: String) -> Bool {
        isCardNumber(digits: candidate.compactMap { $0.wholeNumberValue })
    }

    public static func isCardNumber(digits: [Int]) -> Bool {
        guard (13...19).contains(digits.count) else { return false }
        return startsLikeACard(digits) && passesLuhn(digits)
    }

    package static func startsLikeACard(_ digits: [Int]) -> Bool {
        guard let first = digits.first else { return false }
        if (3...6).contains(first) {
            return true
        }
        let firstTwo = digits.prefix(2).reduce(0) { $0 * 10 + $1 }
        let firstFour = digits.prefix(4).reduce(0) { $0 * 10 + $1 }
        return (81...82).contains(firstTwo)
            || (2200...2204).contains(firstFour)
            || (2221...2720).contains(firstFour)
    }

    public static func passesLuhn(_ digits: [Int]) -> Bool {
        var sum = 0
        for (index, digit) in digits.reversed().enumerated() {
            if index % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }

    private static let digitWords: Set<String> = [
        "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
    ]

    public static func digitCount(_ candidate: String) -> Int {
        let words = candidate.split { !$0.isLetter && !$0.isNumber }
        return words.reduce(0) { count, word in
            let isDigitWord = digitWords.contains(word.lowercased())
            return count + (isDigitWord ? 1 : word.filter { $0.isASCII && $0.isNumber }.count)
        }
    }

    public static func looksRandom(_ candidate: String) -> Bool {
        let hasLetter = candidate.contains { $0.isLetter }
        let hasDigit = candidate.contains { $0.isNumber }
        return hasLetter && hasDigit && entropyBitsPerCharacter(candidate) >= 3.5
    }

    public static func looksLikeStrongPassword(_ candidate: String) -> Bool {
        var lowercase = 0
        var uppercase = 0
        var digits = 0
        var symbols = 0
        for character in candidate {
            if character.isLowercase {
                lowercase += 1
            } else if character.isUppercase {
                uppercase += 1
            } else if character.isNumber {
                digits += 1
            } else if character.unicodeScalars.contains(where: {
                $0.properties.generalCategory != .format
            }) {
                symbols += 1
            }
        }
        let kinds = [lowercase, uppercase, digits, symbols]
        guard kinds.reduce(0, +) >= 12, entropyBitsPerCharacter(candidate) >= 3 else {
            return false
        }
        let mixesThreeKinds = digits > 0 && kinds.filter { $0 > 0 }.count >= 3
        return mixesThreeKinds || [lowercase, uppercase, digits].filter { $0 >= 3 }.count >= 2
    }

    public static func entropyBitsPerCharacter(_ text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for character in text {
            counts[character, default: 0] += 1
        }
        let total = Double(text.count)
        return counts.values.reduce(0) { entropy, count in
            let probability = Double(count) / total
            return entropy - probability * log2(probability)
        }
    }
}
