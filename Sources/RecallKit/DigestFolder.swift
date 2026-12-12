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
        let sealed = try store().sealed(Data(markdown.utf8))
        try Self.makePrivateFolder(url)
        removeLeftovers()
        let target = fileURL(day: day)
        try Self.replace(target, with: sealed, in: url, name: day)
        if let plainFolder, let plain = plainURL(day: day) {
            try Self.makePrivateFolder(plainFolder)
            try Self.replace(plain, with: Data(markdown.utf8), in: plainFolder, name: day)
        }
        return target
    }

    public func delete(overlapping start: Date, to end: Date) -> Removal {
        var removal = Removal()
        removeLeftovers()
        let plainDays =
            plainFolder.map { folder in
                ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                    .filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }
            } ?? []
        for day in Set(days() + plainDays).sorted() {
            guard let interval = DigestDay.interval(of: day, in: calendar),
                interval.start < end, interval.end > start
            else { continue }
            if exists(day: day) {
                do {
                    try FileManager.default.removeItem(at: fileURL(day: day))
                    removal.sealed.append(day)
                } catch {
                    removal.failures.append("\(fileURL(day: day).path): \(error)")
                }
            }
            if let plain = plainURL(day: day), FileManager.default.fileExists(atPath: plain.path) {
                do {
                    try FileManager.default.removeItem(at: plain)
                    removal.plain.append(day)
                } catch {
                    removal.failures.append("\(plain.path): \(error)")
                }
            }
        }
        return removal
    }

    public func removeLeftovers() {
        for folder in [url, plainFolder].compactMap({ $0 }) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix(".") && name.hasSuffix(".partial") {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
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

    private static func replace(_ target: URL, with data: Data, in folder: URL, name: String)
        throws
    {
        let partial = folder.appendingPathComponent(".\(name).\(UUID().uuidString).partial")
        guard
            FileManager.default.createFile(
                atPath: partial.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            )
        else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: partial.path])
        }
        guard rename(partial.path, target.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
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
