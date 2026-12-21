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

    static func asked(_ arguments: [String: JSONValue], regions: Bool) throws -> (
        call: VisualCall, region: VisualRegion?, endpoints: Bool
    ) {
        guard let flag = arguments[endpointsField] else {
            let usual = try request(arguments, regions: regions)
            return (usual.call, usual.region, false)
        }
        var rest = arguments
        rest[endpointsField] = nil
        let usual = try request(rest, regions: regions)
        guard case .bool(let wanted) = flag, case .ask(.interval, _) = usual.call,
            usual.region == nil
        else { throw APIError.badRequest(endpointsRules) }
        return (usual.call, nil, wanted)
    }

    static func endpoints(of candidates: [Int64]) -> [Int64] {
        guard candidates.count > 2, let first = candidates.first, let last = candidates.last
        else { return candidates }
        return [first, last]
    }
}
