import SwiftUI

@MainActor
final class ContextPreviewModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready(String)
        case copied(String)
        case failed(String)
    }

    @Published private(set) var phase = Phase.loading

    var note: String? {
        switch phase {
        case .ready(let note), .copied(let note): note
        case .loading, .failed: nil
        }
    }

    var canCopy: Bool {
        if case .ready = phase { return true }
        return false
    }

    var size: String? {
        guard let note else { return nil }
        return note.count == 1 ? "1 character" : "\(note.count.formatted()) characters"
    }

    func show(_ note: String) {
        guard phase == .loading else { return }
        phase = .ready(note)
    }

    func fail(_ reason: String) {
        guard phase == .loading else { return }
        let line = reason.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        phase = .failed(line.isEmpty ? "Something went wrong." : line)
    }

    func copy() -> String? {
        guard case .ready(let note) = phase else { return nil }
        phase = .copied(note)
        return note
    }
}
