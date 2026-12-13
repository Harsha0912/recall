import CryptoKit
import Foundation

public enum FindingPermission: Hashable, Sendable {
    case read, contribute, evidence, sources
}

public enum FindingSourceKind: String, Codable, Sendable {
    case observation, userDecision
}

public enum FindingError: Error, Equatable {
    case denied, invalid, conflict, unavailable
}

public struct FindingPreview: Codable, Sendable, Equatable {
    public let id: String
    public let revision: Int
    public let deleted: Bool
    public let author: String?
    public let sourceID: String?
    public let preview: String?
    public let kind: String?
    public let timestamp: Double?
    public let untrusted: Bool
}

public struct FindingPage: Codable, Sendable {
    public let items: [FindingPreview]
    public let cursor: String?
    public let hasMore: Bool
}

public struct FindingEvidence: Codable, Sendable {
    public let sourceID: String
    public let sourceKind: FindingSourceKind
    public let text: String
    public let finding: String
    public let untrusted: Bool
}

public final class FindingBank: @unchecked Sendable {
    private let db: Database
    private let now: @Sendable () -> Date
    private var grants: [UUID: FindingScope] = [:]
    private let cursorKey: SymmetricKey
    private let linked: Bool

    public convenience init(
        directory: URL,
        key: Data,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        try self.init(directory: directory, key: key, linked: false, now: now)
    }

    package convenience init(
        linkedDirectory: URL,
        key: Data,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        guard key.count == DatabaseKey.byteCount else { throw StorageError.badKeyLength(key.count) }
        let isolated = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key),
            info: Data("recall.findings.linked.v1".utf8),
            outputByteCount: DatabaseKey.byteCount
        )
        try self.init(
            directory: linkedDirectory,
            key: isolated.withUnsafeBytes { Data($0) },
            linked: true,
            now: now
        )
    }

    private init(
        directory: URL,
        key: Data,
        linked: Bool,
        now: @escaping @Sendable () -> Date
    ) throws {
        self.linked = linked
        guard directory.isFileURL else { throw FindingError.invalid }
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let attributes = try manager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
            attributes[.posixPermissions] as? Int == 0o700,
            attributes[.ownerAccountID] as? Int == Int(geteuid())
        else { throw FindingError.denied }
        let name = linked ? "linked-findings.sqlite" : "findings.sqlite"
        let url = directory.appendingPathComponent(name)
        let allowed = [name, name + "-journal"]
        let contents = try manager.contentsOfDirectory(atPath: directory.path)
        if linked && !contents.isEmpty && !contents.contains(name) { throw FindingError.denied }
        for name in contents {
            guard allowed.contains(name) else { throw FindingError.denied }
            let file = try manager.attributesOfItem(
                atPath: directory.appendingPathComponent(name).path
            )
            guard file[.type] as? FileAttributeType == .typeRegular,
                file[.referenceCount] as? Int == 1
            else { throw FindingError.denied }
        }
        db = try Database(url: url, key: key)
        if contents.isEmpty {
            let created = try manager.contentsOfDirectory(atPath: directory.path)
            guard created.allSatisfy({ allowed.contains($0) }) else { throw FindingError.denied }
        }
        self.now = now
        cursorKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key),
            info: Data("recall.findings.cursor.v1".utf8),
            outputByteCount: 32
        )
        try db.inTransaction {
            if linked && !contents.isEmpty {
                try db.execute("SELECT manifest, observation FROM manifest_links LIMIT 0")
            }
            try db.execute(FindingStore.schema)
            if linked { try db.execute(FindingStore.manifestSchema) }
            try FindingStore(db: db, now: now()).expire()
            try db.execute(FindingStore.sourceSchema)
        }
    }

    public func grant(
        author: String,
        project: String,
        permissions: Set<FindingPermission> = []
    ) throws -> FindingSession {
        try FindingStore.validate(author, bytes: 64)
        try FindingStore.validate(project, bytes: 64)
        let token = UUID()
        db.locked {
            grants[token] = FindingScope(author: author, project: project, permissions: permissions)
        }
        return FindingSession(bank: self, token: token)
    }

    public func revoke(_ session: FindingSession) throws {
        guard session.bank === self else { throw FindingError.denied }
        db.locked { grants[session.token] = nil }
    }

    public func register(
        project: String,
        text: String,
        expires: Date,
        kind: FindingSourceKind = .observation
    ) throws -> String {
        try afterExpiry { store in
            try FindingStore.validate(project, bytes: 64)
            try FindingStore.validate(text, bytes: 2048)
            return try store.register(project: project, text: text, expires: expires, kind: kind)
        }
    }

    package func registerManifest(
        project: String,
        text: String,
        observationIDs: [String]
    ) throws -> String {
        guard linked else { throw FindingError.denied }
        return try afterExpiry { store in
            try FindingStore.validate(project, bytes: 64)
            try FindingStore.validate(text, bytes: 2048)
            return try store.registerManifest(project: project, text: text, ids: observationIDs)
        }
    }

    public func remove(sourceID: String) throws {
        try afterExpiry { store in
            if linked { try store.withdrawManifests(for: sourceID, replacing: false) }
            try store.remove(sourceID)
        }
    }

    public func replace(sourceID: String, text: String, expires: Date) throws -> String {
        try afterExpiry { store in
            if linked { try store.withdrawManifests(for: sourceID, replacing: true) }
            return try store.replace(sourceID, text: text, expires: expires)
        }
    }

    fileprivate func allows(
        _ token: UUID,
        _ permission: FindingPermission,
        requiring evidence: Bool = false
    ) -> Bool {
        db.locked {
            guard let scope = grants[token], scope.permissions.contains(permission) else {
                return false
            }
            if evidence && !scope.permissions.contains(.evidence) { return false }
            return permission != .evidence || scope.permissions.contains(.read)
        }
    }

    fileprivate func access<T>(
        _ token: UUID,
        _ permission: FindingPermission,
        _ operation: (FindingStore, FindingScope, SymmetricKey) throws -> T
    ) throws -> T {
        try afterExpiry { store in
            guard allows(token, permission), let scope = grants[token] else {
                throw FindingError.denied
            }
            return try operation(store, scope, cursorKey)
        }
    }

    private func afterExpiry<T>(_ operation: (FindingStore) throws -> T) throws -> T {
        try db.inTransaction {
            let store = FindingStore(db: db, now: now())
            try store.expire()
            return Result {
                try db.inWriteScope { try operation(store) }
            }
        }.get()
    }
}

struct FindingScope {
    let author: String
    let project: String
    let permissions: Set<FindingPermission>
}

public struct FindingSession: Sendable {
    fileprivate let bank: FindingBank
    fileprivate let token: UUID

    public func allows(_ permission: FindingPermission) -> Bool {
        bank.allows(token, permission)
    }

    package func write(
        _ parse: () throws -> (requestID: String, action: FindingWrite, text: String)
    ) throws -> FindingPreview {
        try bank.access(token, .contribute) { store, scope, _ in
            let input = try parse()
            return try store.write(scope, input.requestID, input.action, input.text)
        }
    }

    public func contribute(requestID: String, sourceID: String, text: String) throws
        -> FindingPreview
    {
        try write { (requestID, .create(sourceID), text) }
    }

    public func correct(
        requestID: String,
        id: String,
        revision: Int,
        text: String
    ) throws -> FindingPreview {
        try write { (requestID, .correct(id, revision), text) }
    }

    public func search(
        query: String,
        cursor: String? = nil,
        limit: Int = 5
    ) throws -> FindingPage {
        try bank.access(token, .read) { store, scope, key in
            try FindingStore.validate(query, bytes: 128)
            return try store.page(scope, key, query, cursor, limit)
        }
    }

    public func changes(cursor: String? = nil, limit: Int = 5) throws -> FindingPage {
        try bank.access(token, .read) { store, scope, key in
            try store.page(scope, key, nil, cursor, limit)
        }
    }

    package var allowsSourceEvidence: Bool {
        bank.allows(token, .sources, requiring: true)
    }

    public func sourceChanges(cursor: String? = nil, limit: Int = 2) throws -> FindingSourcePage {
        try bank.access(token, .sources) { store, scope, key in
            try store.sourcePage(scope, key, cursor, limit)
        }
    }

    public func sourceEvidence(sourceID: String) throws -> FindingSourceEvidence {
        try bank.access(token, .sources) { store, scope, _ in
            guard scope.permissions.contains(.evidence) else { throw FindingError.denied }
            return try store.sourceEvidence(scope, sourceID)
        }
    }

    public func evidence(id: String) throws -> FindingEvidence {
        try bank.access(token, .evidence) { store, scope, _ in
            try store.evidence(scope, id)
        }
    }
}
