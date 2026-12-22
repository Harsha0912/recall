import Foundation
import RecallStorage

extension PresentRows {
    package func has(_ source: SearchItem.Source) -> Bool {
        switch source {
        case .screen(let moment): has(moment.id)
        case .audio(let record): has(record)
        }
    }
}

extension RecallDatabase {
    package func present(_ sources: [SearchItem.Source]) throws -> PresentRows {
        var screens: [UUID] = []
        var speech: [Int64] = []
        for source in sources {
            switch source {
            case .screen(let moment): screens.append(moment.id)
            case .audio(let record): if let id = record.id { speech.append(id) }
            }
        }
        return try present(moments: screens, transcripts: speech)
    }
}
