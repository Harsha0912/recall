import Foundation

extension VisualTool {
    static let endpointsField = "endpoints"

    static let endpointsRules =
        "endpoints must be true or false, with since and until, and no at, region or request."

    static let endpointsSchema: JSONValue = .object([
        "type": "boolean",
        "description": .string(
            "Only with since and until. true shares just the first and the last eligible still "
                + "of the interval, on one display, for a before and after comparison. false or "
                + "omitted shares the usual selection. One still comes back when only one is "
                + "eligible. Two stills do not show what happened between them. Refused with "
                + "at, region or request."
        ),
    ])

    static func endpoints(in arguments: [String: JSONValue]) throws -> (
        rest: [String: JSONValue], wanted: Bool
    ) {
        guard let asked = arguments[endpointsField] else { return (arguments, false) }
        var rest = arguments
        rest[endpointsField] = nil
        guard case .bool(let wanted) = asked, rest["since"] != nil, rest["until"] != nil,
            rest["at"] == nil, rest["region"] == nil, rest["request"] == nil
        else { throw APIError.badRequest(endpointsRules) }
        return (rest, wanted)
    }

    static func endpoints(of candidates: [Int64]) -> [Int64] {
        guard candidates.count > 2, let first = candidates.first, let last = candidates.last
        else { return candidates }
        return [first, last]
    }
}
