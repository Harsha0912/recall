import Foundation

public struct DriveAccount: Equatable, Sendable {
    public var id: String
    public var limit: Int64?
    public var usage: Int64
    public var name: String?

    public init(id: String, limit: Int64?, usage: Int64, name: String? = nil) {
        self.id = id
        self.limit = limit
        self.usage = usage
        self.name = name
    }

    public var free: Int64? { limit.map { max(0, $0 - usage) } }
}

extension DriveClient {
    static let aboutPath = "/drive/v3/about"

    public func account() async throws -> DriveAccount {
        struct About: Decodable {
            struct User: Decodable {
                var permissionId: String?
                var emailAddress: String?
            }
            struct Quota: Decodable {
                var limit: String?
                var usage: String?
            }
            var user: User?
            var storageQuota: Quota?
        }
        let fields = "user(permissionId,emailAddress),storageQuota(limit,usage)"
        let (body, _) = try await send(
            try await request("GET", Self.aboutPath, ["fields": fields])
        )
        let about = try JSONDecoder().decode(About.self, from: body)
        guard let id = about.user?.permissionId, !id.isEmpty else { throw DriveError.noAccount }
        return DriveAccount(
            id: id,
            limit: about.storageQuota?.limit.flatMap(Int64.init),
            usage: about.storageQuota?.usage.flatMap(Int64.init) ?? 0,
            name: about.user?.emailAddress
        )
    }
}
