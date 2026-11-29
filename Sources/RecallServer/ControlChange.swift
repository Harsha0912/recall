import Foundation

/// The body of `POST /v1/control`: `{"paused": true}`, `{"callMode": false}`
/// or both. Anything else is a clear error, so a typo never silently
/// leaves recording on.
struct ControlChange: Equatable {
    var paused: Bool?
    var callMode: Bool?

    static func decode(_ body: Data) throws -> ControlChange {
        guard let object = try? JSONSerialization.jsonObject(with: body),
            let fields = object as? [String: Any]
        else {
            throw APIError.badRequest(#"The body must be JSON like {"paused": true}."#)
        }
        let unknown = fields.keys.filter { $0 != "paused" && $0 != "callMode" }.sorted()
        guard unknown.isEmpty else {
            throw APIError.badRequest(
                "Unknown field \(unknown.joined(separator: ", ")). Allowed: paused, callMode."
            )
        }
        let change = ControlChange(
            paused: try boolean(fields["paused"], name: "paused"),
            callMode: try boolean(fields["callMode"], name: "callMode")
        )
        guard change.paused != nil || change.callMode != nil else {
            throw APIError.badRequest("Send paused, callMode or both.")
        }
        return change
    }

    /// JSONSerialization turns `true` and `1` into the same NSNumber, so we
    /// check the number's real type to accept only true and false.
    private static func boolean(_ value: Any?, name: String) throws -> Bool? {
        guard let value else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw APIError.badRequest("\(name) must be true or false.")
        }
        return number.boolValue
    }
}
