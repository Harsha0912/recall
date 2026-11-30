import CoreGraphics
import Foundation
import RecallScreen
import RecallStorage

extension RecallQueries {
    /// `GET /v1/frame?at=` only answers with a frame this close to `at`, so
    /// a time with no video never shows a picture from days away.
    static let nearestFrameWindow: TimeInterval = 600

    /// The times and ids of kept frames in a time range, oldest first. The
    /// search page lists these, then fetches each picture by id.
    public func frames(_ parameters: QueryParameters) throws -> FrameList {
        try parameters.requireOnly(["since", "until", "display", "limit"])
        let range = try parameters.timeRange(defaultSpan: Self.defaultSpan)
        let display = try displayID(parameters)
        let limit = try parameters.limit(default: 300, max: 1_000)
        let frames = try database.video.frames(from: range.since, to: range.until)
            .filter { display == nil || $0.displayID == display }
        return FrameList(
            frames: frames.prefix(limit).compactMap(FrameEntry.init),
            hasMore: frames.count > limit
        )
    }

    /// One frame as a JPEG: the one with `id`, or the one closest to `at`.
    ///
    /// The segment is decrypted to a 0600 temporary file only while the
    /// picture is read, and `FrameReader` deletes it before returning.
    /// Nothing is cached, on disk or in memory.
    public func frameImage(_ parameters: QueryParameters) async throws -> FrameImage {
        try parameters.requireOnly(["at", "id", "display"])
        let frame = try findFrame(parameters)
        guard let mediaFiles else {
            throw APIError.notFound("This server cannot read the visual record.")
        }
        let reader = FrameReader(database: database, files: try mediaFiles.store())
        let image: CGImage
        do {
            image = try await reader.image(of: frame)
        } catch {
            throw APIError(
                status: 500,
                code: "frame_unreadable",
                message: "Could not read frame \(frame.id ?? 0): \(error)"
            )
        }
        guard let jpeg = FrameImage.jpegData(image) else {
            throw APIError(status: 500, code: "frame_unreadable", message: "Could not encode.")
        }
        return FrameImage(frame: frame, jpeg: jpeg)
    }

    private func findFrame(_ parameters: QueryParameters) throws -> FrameRecord {
        switch (try parameters.string("id"), try parameters.time("at")) {
        case (let idText?, nil):
            return try frame(idText: idText)
        case (nil, let at?):
            return try frame(near: at, displayID: try displayID(parameters))
        default:
            throw APIError.badRequest("Pass either id (a frame id) or at (a time).")
        }
    }

    private func frame(idText: String) throws -> FrameRecord {
        guard let id = Int64(idText), id >= 1 else {
            throw APIError.badRequest("id must be a whole number of 1 or more.")
        }
        guard let frame = try database.video.frame(id: id) else {
            throw APIError.notFound("No frame with id \(id).")
        }
        return frame
    }

    private func frame(near date: Date, displayID: UInt32?) throws -> FrameRecord {
        let frame = try database.video.frame(nearest: date, displayID: displayID)
        guard let frame, abs(frame.capturedAt.timeIntervalSince(date)) <= Self.nearestFrameWindow
        else {
            throw APIError.notFound(
                "No frame within 10 minutes of that time. The visual record may be off, "
                    + "or Screen Recording may not be allowed."
            )
        }
        return frame
    }

    private func displayID(_ parameters: QueryParameters) throws -> UInt32? {
        guard let text = try parameters.string("display") else { return nil }
        guard let display = UInt32(text) else {
            throw APIError.badRequest("display must be a display ID, a whole number.")
        }
        return display
    }
}

/// The answer of `GET /v1/frames`.
public struct FrameList: Codable, Equatable, Sendable {
    public var frames: [FrameEntry]
    /// True when `limit` cut the list.
    public var hasMore: Bool
}

/// One kept frame, without its picture.
public struct FrameEntry: Codable, Equatable, Sendable {
    public var id: Int64
    public var capturedAt: Date
    public var displayID: UInt32

    init?(_ frame: FrameRecord) {
        guard let id = frame.id else { return nil }
        self.id = id
        capturedAt = frame.capturedAt
        displayID = frame.displayID
    }
}
