import Foundation

/// The one JSON style the server writes: ISO 8601 dates, sorted keys, and
/// no escaped slashes, so URLs in results stay readable.
///
/// Output has no line breaks, which the MCP stdio transport needs: one
/// message per line.
enum ServerJSON {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static var prettyEncoder: JSONEncoder {
        let encoder = encoder
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        return encoder
    }
}
