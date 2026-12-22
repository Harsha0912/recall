import AppKit
import SwiftUI

enum RecallPalette {
    struct Tone: Equatable {
        let light: UInt32
        let dark: UInt32
        let lightContrast: UInt32
        let darkContrast: UInt32

        func value(dark isDark: Bool, contrast: Bool) -> UInt32 {
            if contrast { return isDark ? darkContrast : lightContrast }
            return isDark ? dark : light
        }
    }

    static let accentTone = Tone(
        light: 0x2a63c4,
        dark: 0x82b7ea,
        lightContrast: 0x1f4f9f,
        darkContrast: 0xa6cdf0
    )
    static let buttonTone = Tone(
        light: 0x2a63c4,
        dark: 0x3a74d4,
        lightContrast: 0x1f4f9f,
        darkContrast: 0x3a74d4
    )
    static let recordingTone = Tone(
        light: 0xb93325,
        dark: 0xff6b57,
        lightContrast: 0x8f2318,
        darkContrast: 0xff8472
    )

    static let accentColor = color(accentTone, followsMacAccent: true)
    static let buttonColor = color(buttonTone, followsMacAccent: true)
    static let recordingColor = color(recordingTone, followsMacAccent: false)

    static let accent = Color(nsColor: accentColor)
    static let button = Color(nsColor: buttonColor)
    static let selection = button
    static let recording = Color(nsColor: recordingColor)

    static func macAccentChosen(
        stored: (String) -> Any? = { UserDefaults.standard.object(forKey: $0) }
    ) -> Bool {
        stored("AppleAccentColor") != nil
    }

    static func color(
        _ tone: Tone,
        followsMacAccent: Bool,
        accentChosen: @escaping @Sendable () -> Bool = { macAccentChosen() },
        moreContrast: @escaping @Sendable () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        }
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            if followsMacAccent, accentChosen() { return .controlAccentColor }
            let match = appearance.bestMatch(from: [
                .aqua, .darkAqua, .accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua,
            ])
            let hex = tone.value(
                dark: match == .darkAqua || match == .accessibilityHighContrastDarkAqua,
                contrast: match == .accessibilityHighContrastAqua
                    || match == .accessibilityHighContrastDarkAqua || moreContrast()
            )
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xff) / 255,
                green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255,
                alpha: 1
            )
        }
    }
}
