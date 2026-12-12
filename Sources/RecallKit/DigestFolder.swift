import Foundation

public struct DigestFolder: Sendable {
    public static let folderName = "digests"

    public let url: URL
    public let calendar: Calendar

    public init(dataDirectory: URL, calendar: Calendar = .current) {
        url = dataDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
        self.calendar = calendar
    }

    public func fileURL(day: String) -> URL {
        url.appendingPathComponent("\(day).md")
    }

    public func exists(day: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(day: day).path)
    }

    public func days() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".md") else { return nil }
            let day = String(name.dropLast(3))
            return DigestDay.interval(of: day, in: calendar) == nil ? nil : day
        }
        .sorted()
    }

    public func read(day: String, limit: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL(day: day)) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: limit + 1)) ?? Data()
        let text = String(decoding: data.prefix(limit), as: UTF8.self)
        return data.count > limit ? text + "\n\n(The digest was cut to fit.)" : text
    }

    @discardableResult
    public func write(_ markdown: String, day: String) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        let target = fileURL(day: day)
        let partial = url.appendingPathComponent(".\(day).\(UUID().uuidString).partial")
        guard
            fileManager.createFile(
                atPath: partial.path,
                contents: Data(markdown.utf8),
                attributes: [.posixPermissions: 0o600]
            )
        else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: partial.path])
        }
        guard rename(partial.path, target.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? fileManager.removeItem(at: partial)
            throw error
        }
        return target
    }

    public func delete(overlapping start: Date, to end: Date) throws -> [String] {
        var deleted: [String] = []
        for day in days() {
            guard let interval = DigestDay.interval(of: day, in: calendar),
                interval.start < end, interval.end > start
            else { continue }
            try FileManager.default.removeItem(at: fileURL(day: day))
            deleted.append(day)
        }
        return deleted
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

    public static func days(from start: Date, through end: Date, in calendar: Calendar) -> [String]
    {
        guard start <= end else { return [] }
        var days: [String] = []
        var cursor = calendar.startOfDay(for: start)
        while cursor <= end, days.count < 400 {
            days.append(name(of: cursor, in: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }
}
