import Foundation

public struct DriveFile: Equatable, Sendable, Decodable {
    public var id: String
    public var name: String
    public var size: Int64?
    public var md5Checksum: String?
    public var createdTime: String?

    public init(
        id: String,
        name: String,
        size: Int64? = nil,
        md5Checksum: String? = nil,
        createdTime: String? = nil
    ) {
        self.id = id
        self.name = name
        self.size = size
        self.md5Checksum = md5Checksum
        self.createdTime = createdTime
    }

    enum CodingKeys: String, CodingKey {
        case id, name, size, md5Checksum, createdTime
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        size = try values.decodeIfPresent(String.self, forKey: .size).flatMap { Int64($0) }
        md5Checksum = try values.decodeIfPresent(String.self, forKey: .md5Checksum)
        createdTime = try values.decodeIfPresent(String.self, forKey: .createdTime)
    }
}
