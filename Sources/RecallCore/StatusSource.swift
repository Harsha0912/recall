public protocol StatusSource: AnyObject, Sendable {
    var name: String { get }

    func statusLine() async -> String

    func statusDetails() async -> [String]
}

extension StatusSource {
    public func statusDetails() async -> [String] { [] }
}
