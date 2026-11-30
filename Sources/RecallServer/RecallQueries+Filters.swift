import Foundation

// Small read-only lists the search page fills its filters from.

extension RecallQueries {
    /// Apps that have saved screen text, the most recently seen first.
    public func apps(_ parameters: QueryParameters) throws -> NameList {
        try parameters.requireOnly(["limit"])
        let limit = try parameters.limit(default: 100, max: 500)
        return NameList(names: try database.moments.appNames(limit: limit))
    }

    /// Speaker labels in saved transcripts, the most recently heard first.
    public func speakers(_ parameters: QueryParameters) throws -> NameList {
        try parameters.requireOnly(["limit"])
        let limit = try parameters.limit(default: 100, max: 500)
        return NameList(names: try database.transcripts.speakerNames(limit: limit))
    }

    /// The search modes that work now, and why meaning search is off when
    /// it is. The first mode is the default.
    public func searchModes(_ parameters: QueryParameters) throws -> SearchModes {
        try parameters.requireOnly([])
        return SearchModes(modes: searcher.supportedModes, meaningNote: searcher.meaningNote)
    }
}

/// The answer of `GET /v1/apps` and `GET /v1/speakers`.
public struct NameList: Codable, Equatable, Sendable {
    public var names: [String]
}

/// The answer of `GET /v1/search/modes`.
public struct SearchModes: Codable, Equatable, Sendable {
    public var modes: [SearchMode]
    public var meaningNote: String?
}
