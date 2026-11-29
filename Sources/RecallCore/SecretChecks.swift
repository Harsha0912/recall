import Foundation

/// Small checks that redaction rules use to tell a real secret from a false alarm.
public enum SecretChecks {
    /// True when `candidate` holds 13 to 19 digits that pass the Luhn checksum.
    ///
    /// Every real card number passes Luhn. Most other long numbers, like order
    /// numbers and timestamps, fail it, so they are left alone.
    public static func isCardNumber(_ candidate: String) -> Bool {
        let digits = candidate.compactMap { $0.wholeNumberValue }
        guard (13...19).contains(digits.count) else { return false }
        return passesLuhn(digits)
    }

    /// The Luhn checksum: from the right, double every second digit, add up all
    /// digits, and the total must be a multiple of 10.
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

    /// True when `candidate` looks random enough to be a generated secret.
    ///
    /// Used for `token = value` style lines, where the name alone is not
    /// enough proof. `token = aaaaaaaaaaaaaaaaaaaaaaaa` is not a secret;
    /// `token = 9fQ2xL7pW1...` probably is.
    public static func looksRandom(_ candidate: String) -> Bool {
        let hasLetter = candidate.contains { $0.isLetter }
        let hasDigit = candidate.contains { $0.isNumber }
        return hasLetter && hasDigit && entropyBitsPerCharacter(candidate) >= 3.5
    }

    /// Shannon entropy: how many bits of surprise each character carries.
    /// English words score around 2 to 3. Random base64 scores above 4.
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
