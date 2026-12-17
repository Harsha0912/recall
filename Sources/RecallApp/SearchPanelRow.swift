import AppKit
import RecallKit
import SwiftUI

@MainActor
struct SearchPanelRow: View {
    let item: SearchItem
    let query: String
    let selected: Bool
    var marked = false
    @State private var hovered = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    private static let icons = NSCache<NSString, NSImage>()

    private var name: String {
        switch item.source {
        case .screen(let moment):
            moment.appName.isEmpty ? "Screen" : moment.appName
        case .audio(let record):
            record.speaker ?? (record.stream == .mic ? "Microphone" : "System audio")
        }
    }

    private var title: String {
        switch item.source {
        case .screen(let moment):
            moment.windowTitle.isEmpty || moment.windowTitle == name
                ? name : "\(name)  ·  \(moment.windowTitle)"
        case .audio(let record):
            record.speaker == nil
                ? name : "\(name)  ·  \(record.stream == .mic ? "Microphone" : "System audio")"
        }
    }

    private var appIcon: NSImage? {
        guard case .screen(let moment) = item.source, !moment.bundleID.isEmpty else { return nil }
        let key = moment.bundleID as NSString
        if let image = Self.icons.object(forKey: key) { return image }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: moment.bundleID)
        else {
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        Self.icons.countLimit = 128
        Self.icons.setObject(image, forKey: key)
        return image
    }

    private var time: String {
        let date = item.time
        let clock = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return clock }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday, \(clock)" }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    var summary: String {
        let snippet = item.snippet.replacingOccurrences(of: "**", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let similar = item.similar > 0 ? "\(item.similar) similar moments" : ""
        return [title, similar, time, String(snippet.prefix(160))].filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private var fill: Color {
        if marked { return Color.accentColor.opacity(selected ? 0.36 : 0.27) }
        return selected
            ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovered ? 0.06 : 0)
    }

    var body: some View {
        HStack(spacing: 13) {
            icon.frame(width: 35, height: 35).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(title).lineLimit(1).truncationMode(.tail)
                        .font(.system(size: 13, weight: .semibold))
                    if item.similar > 0 {
                        Text("+\(item.similar)").font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.primary.opacity(0.08), in: Capsule())
                            .accessibilityLabel("\(item.similar) similar moments")
                    }
                    Spacer(minLength: 6)
                    Text(time).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize().help(item.time.formatted(date: .complete, time: .standard))
                }
                Text(highlighted).font(.system(size: 14)).lineLimit(1)
                    .foregroundStyle(.primary.opacity(0.86))
            }
            if differentiate && marked { Image(systemName: "checkmark.circle.fill") }
            if differentiate && selected { Image(systemName: "chevron.right") }
        }
        .padding(.horizontal, 13).frame(height: 66)
        .background(fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    @ViewBuilder private var icon: some View {
        if let appIcon {
            Image(nsImage: appIcon).resizable().scaledToFit()
        } else {
            let speech = if case .audio = item.source { true } else { false }
            Image(systemName: speech ? "waveform" : "macwindow")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(speech ? Color.indigo : Color.secondary)
                .frame(width: 32, height: 32)
                .background(
                    (speech ? Color.indigo : .secondary).opacity(0.13),
                    in: RoundedRectangle(cornerRadius: 9)
                )
        }
    }

    private var highlighted: AttributedString {
        let raw = item.snippet.isEmpty ? name : String(item.snippet.prefix(400))
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !query.isEmpty else { return AttributedString(flat) }
        let clean = flat.replacingOccurrences(of: "**", with: "")
        var result = AttributedString(clean)
        for token in query.split(whereSeparator: \.isWhitespace).prefix(12) {
            var start = clean.startIndex
            while start < clean.endIndex,
                let match = clean.range(
                    of: String(token),
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: start..<clean.endIndex
                ),
                match.upperBound > start, let span = Range(match, in: result)
            {
                result[span].font = .system(size: 14, weight: .semibold)
                result[span].backgroundColor = Color.yellow.opacity(0.32)
                start = match.upperBound
            }
        }
        return result
    }
}
