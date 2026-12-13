import CryptoKit
import Darwin
import Foundation
import RecallStorage

public struct DigestFolder: Sendable {
    public static let folderName = "digests"
    public static let sealedSuffix = ".md.enc"

    public struct Removal: Equatable, Sendable {
        public var sealed: [String] = []
        public var plain: [String] = []
        public var failures: [String] = []
    }

    public let url: URL
    public let calendar: Calendar
    public let plainFolder: URL?
    var requiresEnabledSetting = false
    private let files: LazyMediaFiles?
    private static let exportAttribute = "org.recall.digest-export"
    private static let intervalAttribute = "org.recall.digest-interval"
    private static let partialPrefix = ".recall-digest."
    private static let partialSuffix = ".partial"
    private static let recoverySuffix = ".recovery"

    private func exportOwner(day: String) -> Data {
        Data(SHA256.hash(data: Data("\(url.standardizedFileURL.path)/\(day)".utf8)))
    }

    public init(
        dataDirectory: URL,
        calendar: Calendar = .current,
        files: LazyMediaFiles? = nil,
        plainFolder: URL? = nil
    ) {
        url = dataDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
        self.calendar = calendar
        self.files = files
        self.plainFolder = plainFolder
    }

    public func fileURL(day: String) -> URL {
        url.appendingPathComponent(day + Self.sealedSuffix)
    }

    public func plainURL(day: String) -> URL? {
        plainFolder?.appendingPathComponent("\(day).md")
    }

    public func exists(day: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(day: day).path)
    }

    public func days() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(Self.sealedSuffix) else { return nil }
            let day = String(name.dropLast(Self.sealedSuffix.count))
            return DigestDay.interval(of: day, in: calendar) == nil ? nil : day
        }
        .sorted()
    }

    var plainIdentity: Data? {
        var info = stat()
        guard let plainFolder, lstat(plainFolder.path, &info) == 0,
            info.st_mode & S_IFMT == S_IFDIR
        else { return nil }
        let birth = info.st_birthtimespec
        let identity =
            "\(info.st_ino)/\(birth.tv_sec)/\(birth.tv_nsec)/\(plainFolder.standardizedFileURL.path)"
        return Data(SHA256.hash(data: Data(identity.utf8)))
    }

    var hasDigestDirectory: Bool {
        get throws { try Self.fileType(url) != nil }
    }

    func sealedDays(overlapping range: DateInterval) throws -> Set<String> {
        guard let kind = try Self.fileType(url) else { return [] }
        guard kind == S_IFDIR else { throw POSIXError(.ENOTDIR) }
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
        return Set(
            names.compactMap { name in
                let day =
                    temporaryDay(name, suffix: Self.recoverySuffix)
                    ?? (name.hasSuffix(Self.sealedSuffix)
                        ? String(name.dropLast(Self.sealedSuffix.count)) : nil)
                guard let day,
                    let interval = possibleInterval(url.appendingPathComponent(name), day: day),
                    interval.start < range.end, interval.end > range.start
                else { return nil }
                return day
            }
        )
    }

    private func possibleInterval(_ file: URL, day: String) -> DateInterval? {
        if let stored = Self.readInterval(file, day: day) { return stored.interval }
        var utc = calendar
        utc.timeZone = .gmt
        guard let nominal = DigestDay.interval(of: day, in: utc) else { return nil }
        return DateInterval(
            start: nominal.start.addingTimeInterval(-18 * 3600),
            end: nominal.end.addingTimeInterval(18 * 3600)
        )
    }

    public func read(day: String) throws -> String? {
        let directory = url.deletingLastPathComponent()
        return try DigestStateFile.locked(in: directory) {
            guard exists(day: day), try !DigestStateFile.read(in: directory).isDeleted(day)
            else { return nil }
            return try decrypt(day: day)
        }
    }

    struct SealedFile: Equatable {
        let device: dev_t
        let inode: ino_t
        let bytes: Data
    }

    enum Publication {
        case create
        case replace(SealedFile)
        case manual
    }

    enum SealedExchange {
        case publish
        case restore
    }

    struct TargetChanged: Error {}

    struct InterruptedExchange: Error, CustomStringConvertible {
        var description: String {
            "A digest changed during publication. A displaced file was kept in the digest folder."
        }
    }

    private static let sealedLimit = 1024 * 1024

    func sealedFile(day: String) throws -> SealedFile {
        try Self.sealedFile(fileURL(day: day))
    }

    private static func sealedFile(_ file: URL) throws -> SealedFile {
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let descriptor = open(file.path, flags)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        guard info.st_size >= 0, info.st_size <= Self.sealedLimit else {
            throw POSIXError(.EFBIG)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let size = Int(info.st_size)
        let bytes = try handle.read(upToCount: size + 1) ?? Data()
        guard bytes.count == size else { throw POSIXError(.EIO) }
        return SealedFile(device: info.st_dev, inode: info.st_ino, bytes: bytes)
    }

    private func decrypt(day: String) throws -> String {
        let sealed = try sealedFile(day: day)
        let plaintext = try store().opened(sealed.bytes)
        return String(decoding: plaintext, as: UTF8.self)
    }

    public func read(day: String, limit: Int) throws -> String? {
        guard let text = try read(day: day) else { return nil }
        let bytes = Data(text.utf8)
        guard bytes.count > limit else { return text }
        let cut = String(decoding: bytes.prefix(limit), as: UTF8.self)
        return cut + "\n\n(The digest was cut to fit.)"
    }

    public func checkConsent() throws {
        guard requiresEnabledSetting || plainFolder != nil else { return }
        let settings = try ConfigFile.load(dataDirectory: url.deletingLastPathComponent()).digest
        guard settings.isEnabled, settings.plainTextFolderURL()?.path == plainFolder?.path
        else { throw DigestFailure.settingsChanged }
    }

    @discardableResult
    public func write(
        _ markdown: String,
        day: String,
        shouldStop: () -> Bool = { false }
    ) throws -> URL {
        try write(markdown, day: day, coverage: nil, publication: .manual, shouldStop: shouldStop)
            .url
    }

    func write(
        _ markdown: String,
        day: String,
        coverage: DateInterval?,
        publication: Publication,
        beforeSealedExchange: (SealedExchange) -> Void = { _ in },
        shouldStop: () -> Bool
    ) throws -> (url: URL, sealed: Data) {
        func authorize() throws {
            try checkConsent()
            guard !shouldStop() else { throw DigestFailure.stopped }
        }
        guard let interval = DigestDay.interval(of: day, in: calendar) else {
            throw DigestFailure.notADay(day)
        }
        let mayReplaceExport: Bool
        switch publication {
        case .create:
            guard !exists(day: day) else { throw TargetChanged() }
            try requireNewExport(day: day)
            mayReplaceExport = false
        case .replace:
            guard exists(day: day) else { throw DigestFailure.missingSealedDigest(day) }
            mayReplaceExport = true
        case .manual:
            mayReplaceExport = true
        }
        if let plainFolder, let plain = plainURL(day: day) {
            try Self.preparePlainFolder(plainFolder)
            if mayReplaceExport { try requireExportTarget(plain, day: day) }
            try checkConsent()
        }
        let sealed = try store().sealed(Data(markdown.utf8))
        guard sealed.count <= Self.sealedLimit else { throw POSIXError(.EFBIG) }
        try Self.makePrivateFolder(url)
        removeLeftovers()
        let target = fileURL(day: day)
        let directory = url.deletingLastPathComponent()
        var cleanup = try DigestCleanup.read(in: directory)
        let exportIdentity = plainIdentity
        if plainFolder != nil, exportIdentity == nil { throw DigestFailure.settingsChanged }
        let metadata = Self.intervalData(
            interval,
            coverage: coverage,
            day: day,
            generation: cleanup.generation
        )
        let existing = try Self.fileType(target)
        if case .create = publication, existing != nil { throw TargetChanged() }
        if let existing {
            guard existing == S_IFREG, Self.readInterval(target, day: day) != nil
            else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
            }
            _ = try decrypt(day: day)
        }
        let original: SealedFile?
        if case .replace(let expected) = publication {
            original = expected
        } else {
            original = nil
        }
        try Self.replace(
            target,
            with: sealed,
            in: url,
            name: day,
            metadata: metadata,
            replacing: existing != nil,
            original: original,
            beforeSealedExchange: beforeSealedExchange,
            authorize: authorize
        )
        if let plainFolder, let plain = plainURL(day: day) {
            do {
                guard let exportIdentity, plainIdentity == exportIdentity else {
                    throw DigestFailure.settingsChanged
                }
                try authorize()
                if mayReplaceExport {
                    try requireExportTarget(plain, day: day)
                } else {
                    try requireNewExport(day: day)
                }
                try cleanup.publishExport(
                    identity: exportIdentity,
                    day: day,
                    coverage: coverage ?? interval,
                    in: directory
                ) {
                    try Self.replace(
                        plain,
                        with: Data(markdown.utf8),
                        in: plainFolder,
                        name: day,
                        metadata: metadata,
                        owner: exportOwner(day: day),
                        replacing: mayReplaceExport,
                        authorize: {
                            try authorize()
                            guard plainIdentity == exportIdentity else {
                                throw DigestFailure.settingsChanged
                            }
                        }
                    )
                }
            } catch {
                throw DigestFailure.exportFailed("Check the export folder and file access.")
            }
        }
        return (target, sealed)
    }

    public func delete(overlapping start: Date, to end: Date) -> Removal {
        guard start < end else { return removeFiles(overlapping: nil) }
        return removeFiles(overlapping: DateInterval(start: start, end: end))
    }

    public func removeLeftovers() {
        _ = removeFiles(overlapping: nil)
    }

    func removeFiles(
        overlapping range: DateInterval?,
        retrying pending: [DigestCleanup.Entry] = [],
        plainIdentity: Data? = nil
    ) -> Removal {
        var removal = Removal()
        for plain in [false, true] {
            guard let folder = plain ? plainFolder : url else { continue }
            let retries = plain ? pending.filter { $0.matchesPlainFolder(plainIdentity) } : pending
            let suffix = plain ? ".md" : Self.sealedSuffix
            let names: [String]
            do {
                if plain, plainIdentity != nil, self.plainIdentity != plainIdentity {
                    throw DigestFailure.settingsChanged
                }
                guard let type = try Self.fileType(folder) else { continue }
                guard type == S_IFDIR else { throw POSIXError(.ENOTDIR) }
                names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            } catch {
                removal.failures.append(
                    "Could not check the digest folder. Check folder access and retry deletion."
                )
                continue
            }
            for name in names.sorted() {
                let partialDay = temporaryDay(name, suffix: Self.partialSuffix)
                let recoveryDay = plain ? nil : temporaryDay(name, suffix: Self.recoverySuffix)
                let day = partialDay ?? recoveryDay ?? String(name.dropLast(suffix.count))
                let file = folder.appendingPathComponent(name)
                if partialDay == nil {
                    guard range != nil || !retries.isEmpty,
                        recoveryDay != nil || name.hasSuffix(suffix)
                    else { continue }
                    if let stored = Self.readInterval(file, day: day) {
                        let overlaps =
                            range.map {
                                stored.interval.start < $0.end && stored.interval.end > $0.start
                            } ?? false
                        guard
                            overlaps
                                || retries.contains(where: {
                                    $0.covers(stored.interval, writtenAt: stored.generation)
                                })
                        else { continue }
                    } else {
                        guard let possible = possibleInterval(file, day: day),
                            range.map({ possible.start < $0.end && possible.end > $0.start })
                                == true
                                || retries.contains(where: { $0.covers(possible, writtenAt: 0) })
                        else { continue }
                        let warning = plain ? "Plain text may remain." : "A digest may remain."
                        removal.failures.append(
                            "Missing or invalid recording interval for \(name). \(warning) Check this file manually."
                        )
                        continue
                    }
                }
                do {
                    if plain {
                        guard try ownsExport(file, day: day) else {
                            removal.failures.append(
                                "Could not verify \(name). Plain text may remain. Check the file before removing it."
                            )
                            continue
                        }
                    } else if partialDay != nil || recoveryDay != nil,
                        try Self.fileType(file) != S_IFREG
                    {
                        continue
                    }
                    try Self.unlinkFile(file)
                    if partialDay != nil { continue }
                    if plain {
                        removal.plain.append(day)
                    } else {
                        removal.sealed.append(day)
                    }
                } catch {
                    removal.failures.append(
                        "Could not remove \(name). Check file access and retry deletion."
                    )
                }
            }
        }
        removal.sealed = Set(removal.sealed).sorted()
        return removal
    }

    private func temporaryDay(_ name: String, suffix: String) -> String? {
        guard name.hasPrefix(Self.partialPrefix), name.hasSuffix(suffix) else { return nil }
        let parts = name.dropFirst(Self.partialPrefix.count).dropLast(suffix.count)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, DigestDay.interval(of: String(parts[0]), in: calendar) != nil,
            UUID(uuidString: String(parts[1])) != nil
        else { return nil }
        return String(parts[0])
    }

    private func ownsExport(_ file: URL, day: String) throws -> Bool {
        guard try Self.fileType(file) == S_IFREG else { return false }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return try Self.matchesExport(descriptor, at: file, owner: exportOwner(day: day))
    }

    private static func exportIdentity(_ inode: ino_t, size: off_t, owner: Data) -> Data {
        owner + Data("/\(inode)/\(size)/".utf8)
    }

    private static func matchesExport(_ descriptor: Int32, at file: URL, owner: Data) throws -> Bool
    {
        var info = stat()
        guard fstat(descriptor, &info) == 0,
            info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
        else { return false }
        let identity = exportIdentity(info.st_ino, size: info.st_size, owner: owner)
        let count = identity.count + SHA256.Digest.byteCount
        var found = [UInt8](repeating: 0, count: count)
        guard fgetxattr(descriptor, exportAttribute, &found, count, 0, 0) == count,
            found.starts(with: identity)
        else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        var current = stat()
        return Data(found) == identity + Data(hash.finalize())
            && lstat(file.path, &current) == 0 && current.st_dev == info.st_dev
            && current.st_ino == info.st_ino && current.st_nlink == 1
    }

    private static func markExport(_ descriptor: Int32, owner: Data, data: Data) throws {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let marker =
            exportIdentity(info.st_ino, size: off_t(data.count), owner: owner)
            + Data(SHA256.hash(data: data))
        let result = marker.withUnsafeBytes {
            fsetxattr(descriptor, exportAttribute, $0.baseAddress, $0.count, 0, 0)
        }
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func requireNewExport(day: String) throws {
        if let plain = plainURL(day: day), try Self.fileType(plain) != nil {
            throw DigestFailure.missingSealedDigest(day)
        }
    }

    private func requireExportTarget(_ target: URL, day: String) throws {
        guard try Self.fileType(target) != nil else { return }
        guard try ownsExport(target, day: day) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
        }
    }

    private static func fileType(_ file: URL) throws -> mode_t? {
        var information = stat()
        guard lstat(file.path, &information) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return information.st_mode & S_IFMT
    }

    private static func unlinkFile(_ file: URL) throws {
        guard unlink(file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func preparePlainFolder(_ folder: URL) throws {
        if let type = try fileType(folder) {
            guard type == S_IFDIR else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: folder.path])
            }
            return
        }
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func store() throws -> EncryptedFileStore {
        guard let files else { throw DigestFailure.noKey }
        return try files.store()
    }

    private static func makePrivateFolder(_ folder: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    private static func replace(
        _ target: URL,
        with data: Data,
        in folder: URL,
        name: String,
        metadata: Data,
        owner: Data? = nil,
        replacing: Bool = false,
        original: SealedFile? = nil,
        beforeSealedExchange: (SealedExchange) -> Void = { _ in },
        authorize: () throws -> Void
    ) throws {
        let suffix = original == nil ? partialSuffix : recoverySuffix
        let partial = folder.appendingPathComponent(
            "\(partialPrefix)\(name).\(UUID().uuidString)\(suffix)"
        )
        let descriptor = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var removePartial = true
        defer {
            close(descriptor)
            if removePartial { _ = unlink(partial.path) }
        }
        try setInterval(descriptor, metadata: metadata)
        if let owner { try markExport(descriptor, owner: owner, data: data) }
        try authorize()
        try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: data)
        try authorize()
        if let owner {
            if renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
            guard errno == EEXIST, replacing else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try rewriteExport(
                target,
                data: data,
                owner: owner,
                metadata: metadata,
                authorize: authorize
            )
            return
        }
        if let original {
            let generated = try sealedFile(partial)
            guard (try? sealedFile(target)) == original else { throw TargetChanged() }
            beforeSealedExchange(.publish)
            let swap = UInt32(RENAME_SWAP)
            guard renamex_np(partial.path, target.path, swap) == 0 else {
                if errno == ENOENT { throw TargetChanged() }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            removePartial = false
            if (try? sealedFile(partial)) == original {
                removePartial = true
                return
            }
            guard (try? sealedFile(target)) == generated else { throw InterruptedExchange() }
            beforeSealedExchange(.restore)
            guard renamex_np(partial.path, target.path, swap) == 0,
                (try? sealedFile(partial)) == generated
            else { throw InterruptedExchange() }
            removePartial = true
            throw TargetChanged()
        }
        let flags = replacing ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(partial.path, target.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func rewriteExport(
        _ target: URL,
        data: Data,
        owner: Data,
        metadata: Data,
        authorize: () throws -> Void
    ) throws {
        let descriptor = open(target.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        guard try matchesExport(descriptor, at: target, owner: owner) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
        }
        try authorize()
        guard fchmod(descriptor, 0o600) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        guard fremovexattr(descriptor, intervalAttribute, 0) == 0 || errno == ENOATTR else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try handle.truncate(atOffset: 0)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: data)
        try markExport(descriptor, owner: owner, data: data)
        try setInterval(descriptor, metadata: metadata)
    }

    private static func intervalData(
        _ interval: DateInterval,
        coverage: DateInterval?,
        day: String,
        generation: UInt64
    )
        -> Data
    {
        let start = Int64(interval.start.timeIntervalSince1970)
        let end = Int64(interval.end.timeIntervalSince1970)
        var fields = "\(start) \(end)"
        if let coverage, coverage != interval {
            fields +=
                " \(generation) \(coverage.start.timeIntervalSinceReferenceDate) \(coverage.end.timeIntervalSinceReferenceDate)"
        } else if generation != 0 {
            fields += " \(generation)"
        }
        let bounds = Data(fields.utf8)
        return Data(SHA256.hash(data: Data(day.utf8) + bounds)) + bounds
    }

    private static func setInterval(_ descriptor: Int32, metadata: Data) throws {
        let result = metadata.withUnsafeBytes {
            fsetxattr(descriptor, intervalAttribute, $0.baseAddress, $0.count, 0, 0)
        }
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func readInterval(_ file: URL, day: String)
        -> (interval: DateInterval, generation: UInt64)?
    {
        var bytes = [UInt8](repeating: 0, count: 192)
        let count = getxattr(file.path, intervalAttribute, &bytes, 192, 0, XATTR_NOFOLLOW)
        let prefix = SHA256.Digest.byteCount
        guard count > prefix else { return nil }
        let bounds = Data(bytes[prefix..<count])
        guard bytes.prefix(prefix).elementsEqual(SHA256.hash(data: Data(day.utf8) + bounds))
        else { return nil }
        let parts = String(decoding: bounds, as: UTF8.self).split(separator: " ")
        guard parts.count == 2 || parts.count == 3 || parts.count == 5,
            let start = Int64(parts[0]), let end = Int64(parts[1]), start < end,
            let generation = parts.count >= 3 ? UInt64(parts[2]) : 0
        else { return nil }
        let interval = DateInterval(
            start: Date(timeIntervalSince1970: Double(start)),
            end: Date(timeIntervalSince1970: Double(end))
        )
        guard parts.count == 5 else { return (interval, generation) }
        guard let first = Double(parts[3]), let last = Double(parts[4]),
            first.isFinite, last.isFinite,
            first <= interval.start.timeIntervalSinceReferenceDate,
            last >= interval.end.timeIntervalSinceReferenceDate
        else { return nil }
        let coverage = DateInterval(
            start: Date(timeIntervalSinceReferenceDate: first),
            end: Date(timeIntervalSinceReferenceDate: last)
        )
        return (coverage, generation)
    }
}

public enum DigestDay {
    public static func name(of date: Date, in calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func interval(of day: String, in calendar: Calendar = .current) -> DateInterval? {
        guard day.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil else { return nil }
        let numbers = day.split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        let wanted = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])
        guard let start = calendar.date(from: wanted),
            name(of: start, in: calendar) == day
        else { return nil }
        return calendar.dateInterval(of: .day, for: start)
    }

    public static func days(from start: Date, until end: Date, in calendar: Calendar) -> [String] {
        guard start < end else { return [] }
        var days: [String] = []
        var cursor = calendar.startOfDay(for: start)
        while cursor < end, days.count < 400 {
            days.append(name(of: cursor, in: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }
}
