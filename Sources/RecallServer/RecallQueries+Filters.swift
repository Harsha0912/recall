import Foundation

extension RecallQueries {
    public func apps(_ parameters: QueryParameters) throws -> NameList {
        try parameters.requireOnly(["limit"])
        let limit = try parameters.limit(default: 100, max: 500)
        return NameList(names: try database.moments.appNames(limit: limit))
    }

    public func speakers(_ parameters: QueryParameters) throws -> NameList {
        try parameters.requireOnly(["limit"])
        let limit = try parameters.limit(default: 100, max: 500)
        return NameList(names: try database.transcripts.speakerNames(limit: limit))
    }

    public func searchModes(_ parameters: QueryParameters) throws -> SearchModes {
        try parameters.requireOnly([])
        return SearchModes(modes: searcher.supportedModes, meaningNote: searcher.meaningNote)
    }
}

public struct NameList: Codable, Equatable, Sendable {
    public var names: [String]
}

public struct SearchModes: Codable, Equatable, Sendable {
    public var modes: [SearchMode]
    public var meaningNote: String?
}
