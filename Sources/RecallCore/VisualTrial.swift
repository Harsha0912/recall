public struct VisualTrial: Equatable, Codable, Sendable {
    public var steadySampling: Bool
    public var keepUnreadAddressLocally: Bool
    public var checkedBrowserWindows: Bool

    public init(
        steadySampling: Bool = false,
        keepUnreadAddressLocally: Bool = false,
        checkedBrowserWindows: Bool = false
    ) {
        self.steadySampling = steadySampling
        self.keepUnreadAddressLocally = keepUnreadAddressLocally
        self.checkedBrowserWindows = checkedBrowserWindows
    }

    public static let off = VisualTrial()

    public var recordsEvidence: Bool { steadySampling || keepUnreadAddressLocally }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        steadySampling = Self.isOn(container, .steadySampling)
        keepUnreadAddressLocally = Self.isOn(container, .keepUnreadAddressLocally)
        checkedBrowserWindows = Self.isOn(container, .checkedBrowserWindows)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(steadySampling, forKey: .steadySampling)
        try container.encode(keepUnreadAddressLocally, forKey: .keepUnreadAddressLocally)
        if checkedBrowserWindows {
            try container.encode(true, forKey: .checkedBrowserWindows)
        }
    }

    private static func isOn(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys)
        -> Bool
    {
        (try? container.decodeIfPresent(Bool.self, forKey: key)) == true
    }

    private enum CodingKeys: String, CodingKey {
        case steadySampling, keepUnreadAddressLocally, checkedBrowserWindows
    }
}
