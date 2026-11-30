/// Makes captured text safe to print in a terminal.
///
/// Window titles, URLs and screen text come from other apps, so anyone can
/// put bytes in them. Printed raw, an escape sequence such as `ESC [ 2 J`
/// could clear the screen, change the window title or hide text, and a bidi
/// override could make a line read differently from what it holds.
public enum TerminalText {
    /// Removes control characters and bidi controls. Tabs and line breaks
    /// become a space, so words on either side stay apart. CR LF counts as
    /// one line break.
    public static func clean(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            defer { previous = scalar }
            if scalar == "\n", previous == "\r" {
                continue
            }
            if isSpaceLike(scalar) {
                scalars.append(" ")
            } else if !isUnsafe(scalar) {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    private static func isSpaceLike(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        // C0 controls (ESC is 0x1B), DEL and C1 controls (CSI is 0x9B).
        case 0x00...0x1F, 0x7F...0x9F: true
        // Arabic letter mark, left-to-right and right-to-left marks.
        case 0x061C, 0x200E, 0x200F: true
        // Bidi embeddings, overrides and isolates.
        case 0x202A...0x202E, 0x2066...0x2069: true
        default: false
        }
    }
}
