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
    private let files: LazyMediaFiles?
    private static let exportAttribute = "org.recall.digest-export"
    private static let partialPrefix = ".recall-digest."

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

    public func read(day: String) throws -> String? {
        let file = fileURL(day: day)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let plaintext = try store().opened(Data(contentsOf: file))
        return String(decoding: plaintext, as: UTF8.self)
    }

    public func read(day: String, limit: Int) throws -> String? {
        guard let text = try read(day: day) else { return nil }
        let bytes = Data(text.utf8)
        guard bytes.count > limit else { return text }
        let cut = String(decoding: bytes.prefix(limit), as: UTF8.self)
        return cut + "\n\n(The digest was cut to fit.)"
    }

    @discardableResult
    public func write(_ markdown: String, day: String) throws -> URL {
        guard DigestDay.interval(of: day, in: calendar) != nil else {
            throw DigestFailure.notADay(day)
        }
        if let plainFolder, let plain = plainURL(day: day) {
            try Self.preparePlainFolder(plainFolder)
            try requireExportTarget(plain, day: day)
        }
        let sealed = try store().sealed(Data(markdown.utf8))
        try Self.makePrivateFolder(url)
        removeLeftovers()
        let target = fileURL(day: day)
        try Self.replace(target, with: sealed, in: url, name: day) {
            if let plainFolder, let plain = plainURL(day: day) {
                try Self.replace(
                    plain,
                    with: Data(markdown.utf8),
                    in: plainFolder,
                    name: day,
                    owner: exportOwner(day: day)
                )
            }
        }
        return target
    }

    public func delete(overlapping start: Date, to end: Date) -> Removal {
        removeFiles { interval in
            interval.start < end && interval.end > start
        }
    }

    public func removeLeftovers() {
        _ = removeFiles { _ in false }
    }

    private func removeFiles(including matches: (DateInterval) -> Bool) -> Removal {
        var removal = Removal()
        for plain in [false, true] {
            guard let folder = plain ? plainFolder : url else { continue }
            let suffix = plain ? ".md" : Self.sealedSuffix
            let names: [String]
            do {
                guard let type = try Self.fileType(folder) else { continue }
                guard type == S_IFDIR else { throw POSIXError(.ENOTDIR) }
                names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            } catch {
                removal.failures.append("Could not check digest folder \(folder.path): \(error)")
                continue
            }
            for name in names.sorted() {
                let temporaryDay = partialDay(name)
                let partial = temporaryDay != nil
                let day = temporaryDay ?? String(name.dropLast(suffix.count))
                if !partial {
                    guard name.hasSuffix(suffix),
                        let interval = DigestDay.interval(of: day, in: calendar),
                        matches(interval)
                    else { continue }
                }
                let file = folder.appendingPathComponent(name)
                do {
                    if plain {
                        guard try ownsExport(file, day: day) else {
                            removal.failures.append(
                                "Could not verify \(file.path). Plain text may remain. Check the file before removing it."
                            )
                            continue
                        }
                    } else if partial, try Self.fileType(file) != S_IFREG {
                        continue
                    }
                    try Self.unlinkFile(file)
                    if partial { continue }
                    if plain {
                        removal.plain.append(day)
                    } else {
                        removal.sealed.append(day)
                    }
                } catch {
                    removal.failures.append("\(file.path): \(error)")
                }
            }
        }
        return removal
    }

    private func partialDay(_ name: String) -> String? {
        guard name.hasPrefix(Self.partialPrefix), name.hasSuffix(".partial") else { return nil }
        let parts = name.dropFirst(Self.partialPrefix.count).dropLast(".partial".count)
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
        owner: Data? = nil,
        beforePublish: () throws -> Void = {}
    ) throws {
        let partial = folder.appendingPathComponent(
            "\(partialPrefix)\(name).\(UUID().uuidString).partial"
        )
        let descriptor = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer {
            close(descriptor)
            _ = unlink(partial.path)
        }
        if let owner { try markExport(descriptor, owner: owner, data: data) }
        try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: data)
        try beforePublish()
        if let owner {
            if renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
            guard errno == EEXIST else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try rewriteExport(target, data: data, owner: owner)
            return
        }
        guard rename(partial.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func rewriteExport(_ target: URL, data: Data, owner: Data) throws {
        let descriptor = open(target.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        guard try matchesExport(descriptor, at: target, owner: owner) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
        }
        guard fchmod(descriptor, 0o600) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try handle.truncate(atOffset: 0)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: data)
        try markExport(descriptor, owner: owner, data: data)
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
            name(of: start, in: calendar) == day,
            let end = calendar.date(byAdding: .day, value: 1, to: start)
        else { return nil }
        return DateInterval(start: start, end: end)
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
