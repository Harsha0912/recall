import Foundation

enum ChangingTitle {
    static func onlySpinsOrCounts(_ title: String, since checked: String) -> Bool {
        if title == checked { return true }
        let rest = steadyPart(title)
        return !rest.isEmpty && rest == steadyPart(checked)
    }

    static func steadyPart(_ title: String) -> String {
        var part = String.UnicodeScalarView()
        var inNumber = false
        var afterSpace = true
        for scalar in title.unicodeScalars {
            if isSpinner(scalar) { continue }
            if isDigit(scalar) {
                if !inNumber { part.append("0") }
                inNumber = true
                afterSpace = false
                continue
            }
            inNumber = false
            guard scalar == " " else {
                part.append(scalar)
                afterSpace = false
                continue
            }
            if !afterSpace { part.append(scalar) }
            afterSpace = true
        }
        if part.last == " " { part.removeLast() }
        return String(part)
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar)
    }

    private static func isSpinner(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2800...0x28FF, 0x25D0...0x25D7, 0x25DC...0x25E1, 0x25F4...0x25F7, 0x2720...0x274B,
            0x00B7, 0x25CB, 0x25CF:
            true
        default: false
        }
    }
}
