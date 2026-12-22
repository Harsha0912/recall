import Foundation

struct BackupNames: Hashable, Sendable {
    enum Kind: String, Sendable {
        case keys, history, deletions
    }

    static let root = "backup"
    static let manifestName = "manifest"

    let owner: String
    let line: UUID

    init(owner fingerprint: Data, line: UUID) {
        self.init(owner: Self.owner(fingerprint), line: line)
    }

    init(owner: String, line: UUID) {
        self.owner = owner
        self.line = line
    }

    init?(containing name: String) {
        let parts = Self.parts(of: name)
        guard parts.count > 4, parts[0] == Self.root, !parts[1].isEmpty,
            let line = UUID(uuidString: parts[2]), line.uuidString == parts[2]
        else { return nil }
        owner = parts[1]
        self.line = line
    }

    static func owner(_ fingerprint: Data) -> String {
        fingerprint.map { String(format: "%02x", $0) }.joined()
    }

    var base: String { "\(Self.root)/\(owner)/\(line.uuidString)/" }

    func folder(_ kind: Kind) -> String { base + kind.rawValue + "/" }

    func holds(_ name: String, as kind: Kind) -> Bool { name.hasPrefix(folder(kind)) }

    func keys(_ id: UUID) -> String { folder(.keys) + id.uuidString }

    func backup(_ id: UUID) -> String { folder(.history) + id.uuidString + "/" }

    func manifest(_ id: UUID) -> String { backup(id) + Self.manifestName }

    func part(_ index: Int, of id: UUID) -> String {
        backup(id) + String(format: "part-%06d", index)
    }

    func deletion(_ deletion: BackupDeletion) -> String {
        let source = deletion.restoredFrom.map { $0.backup.uuidString + "/" } ?? ""
        return folder(.deletions) + source + String(deletion.number)
    }

    func parseDeletion(_ name: String) -> (number: Int, restoredFrom: UUID?)? {
        guard holds(name, as: .deletions) else { return nil }
        let rest = Self.parts(of: String(name.dropFirst(folder(.deletions).count)))
        guard let number = rest.last.flatMap({ Int($0) }), number > 0, rest.count < 3 else {
            return nil
        }
        guard rest.count == 2 else { return (number, nil) }
        return UUID(uuidString: rest[0]).map { (number, $0) }
    }

    func backupID(ofFile name: String) -> UUID? {
        guard holds(name, as: .history) else { return nil }
        return Self.parts(of: String(name.dropFirst(folder(.history).count))).first
            .flatMap(UUID.init)
    }

    func backupID(ofManifest name: String) -> UUID? {
        let rest = Self.parts(of: String(name.dropFirst(folder(.history).count)))
        guard holds(name, as: .history), rest.count == 2, rest[1] == Self.manifestName else {
            return nil
        }
        return UUID(uuidString: rest[0])
    }

    private static func parts(of name: String) -> [String] {
        name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    }
}
