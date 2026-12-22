import AppKit
import RecallKit
import SwiftUI

@MainActor
struct SearchPanelRow: View {
    let item: SearchItem
    let query: String
    let selected: Bool
    var marked = false
    var phrase = false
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
            var parts = [name]
            if !item.foundBy.isEmpty, let site = Self.site(moment.url), site != name {
                parts.append(site)
            }
            if !moment.windowTitle.isEmpty && !parts.contains(moment.windowTitle) {
                parts.append(moment.windowTitle)
            }
            return parts.joined(separator: "  ·  ")
        case .audio(let record):
            return record.speaker == nil
                ? name : "\(name)  ·  \(record.stream == .mic ? "Microphone" : "System audio")"
        }
    }

    private static func site(_ address: String?) -> String? {
        guard let address, let parts = URLComponents(string: address),
            let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
            parts.user == nil, parts.password == nil,
            let host = parts.percentEncodedHost?.lowercased(), host.utf8.count <= 253,
            host.contains(".")
        else { return nil }
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-",
                label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { return nil }
        }
        return host
    }

    private var reason: String {
        if item.foundBy.contains(.keyword) {
            if phrase { return "Phrase" }
            return item.foundBy.contains(.meaning) ? "Keywords + meaning" : "Keywords"
        }
        return item.foundBy.contains(.meaning) ? "Meaning" : ""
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
        let snippet =
            item.foundBy.isEmpty
            ? item.snippet.replacingOccurrences(of: "**", with: "")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            : String(highlighted.characters)
        let similar = item.similar > 0 ? "\(item.similar) similar moments" : ""
        return [title, similar, reason, time, String(snippet.prefix(160))].filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private var fill: Color {
        if marked { return RecallPalette.selection.opacity(selected ? 0.36 : 0.27) }
        return selected
            ? RecallPalette.selection.opacity(0.16) : Color.primary.opacity(hovered ? 0.06 : 0)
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
                    if !reason.isEmpty {
                        Text(reason).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize()
                        Text("·").foregroundStyle(.secondary)
                    }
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

    var highlighted: AttributedString {
        let raw = item.snippet.isEmpty ? name : String(item.snippet.prefix(400))
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard item.foundBy.contains(.keyword), !query.isEmpty else {
            return AttributedString(flat)
        }
        let terms = query.split { !$0.isLetter && !$0.isNumber }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if phrase {
            var result = AttributedString(flat)
            let words = flat.split { !$0.isLetter && !$0.isNumber }
            guard !terms.isEmpty, terms.count <= words.count else { return result }
            for index in 0...(words.count - terms.count) {
                let group = words[index..<(index + terms.count)]
                guard
                    group.elementsEqual(
                        terms,
                        by: {
                            $0.compare($1, options: options) == .orderedSame
                        }
                    ),
                    let first = group.first, let last = group.last,
                    !flat[first.startIndex..<last.endIndex].contains("…"),
                    let span = Range(first.startIndex..<last.endIndex, in: result)
                else { continue }
                result[span].font = .system(size: 14, weight: .semibold)
                result[span].backgroundColor = Color.yellow.opacity(0.32)
            }
            return result
        }
        var result = AttributedString()
        let pieces = flat.components(separatedBy: "**")
        var closing = false
        for (index, text) in pieces.enumerated() {
            var piece = AttributedString(text)
            if index > 0, !closing, index + 1 < pieces.count,
                text.last?.isWhitespace == false,
                terms.prefix(12).contains(where: {
                    text.range(of: $0, options: options.union(.anchored)) != nil
                })
            {
                piece.font = .system(size: 14, weight: .semibold)
                piece.backgroundColor = Color.yellow.opacity(0.32)
                closing = true
            } else {
                if index > 0 && !closing { result += AttributedString("**") }
                closing = false
            }
            result += piece
        }
        return result
    }
}
