import CryptoKit
import Foundation
import ImageIO
import Observation
import RecallKit
import UniformTypeIdentifiers

struct ShareRecipient: Hashable, Sendable {
    let app: AIApp
    let registration: UUID
}

enum ShareWithheld: UInt8, Hashable, Sendable {
    case privacyRule
    case notSaved

    var message: String {
        switch self {
        case .privacyRule: "Withheld by a privacy rule"
        case .notSaved: "No saved screen"
        }
    }
}

struct ShareStill: Hashable, Sendable {
    static let byteLimit = 196_608
    static let edgeLimit = 768

    let frameID: Int64
    let displayID: UInt32
    let capturedAt: Date
    let jpeg: Data
    let width: Int
    let height: Int

    init?(frameID: Int64, displayID: UInt32, capturedAt: Date, jpeg: Data) {
        guard jpeg.count <= Self.byteLimit, let size = Self.canonicalSize(jpeg),
            max(size.width, size.height) <= Self.edgeLimit,
            let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
            CGImageSourceGetCount(source) == 1,
            CGImageSourceGetStatus(source) == .statusComplete,
            let image = CGImageSourceCreateImageAtIndex(
                source,
                0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            ),
            image.width == size.width, image.height == size.height
        else { return nil }
        self.frameID = frameID
        self.displayID = displayID
        self.capturedAt = capturedAt
        self.jpeg = jpeg
        width = size.width
        height = size.height
    }

    private static func canonicalSize(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var index = 2
        var size: (width: Int, height: Int)?
        var defined = Set<UInt8>()
        var used = Set<UInt8>()
        var scanned = false
        while index + 1 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            if marker == 0xD9 {
                return scanned && index + 2 == bytes.count && defined == used ? size : nil
            }
            guard !scanned, index + 3 < bytes.count else { return nil }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            let end = index + 2 + length
            guard length >= 2, end <= bytes.count else { return nil }
            let body = bytes[(index + 4)..<end]
            let start = body.startIndex
            switch marker {
            case 0xE0:
                guard index == 2, body.count == 14, body.starts(with: Array("JFIF\0".utf8)),
                    body[start + 12] == 0, body[start + 13] == 0
                else { return nil }
            case 0xDB:
                guard let keys = quantizationKeys(body), defined.isDisjoint(with: keys) else {
                    return nil
                }
                defined.formUnion(keys)
            case 0xC4:
                guard let keys = huffmanKeys(body), defined.isDisjoint(with: keys) else {
                    return nil
                }
                defined.formUnion(keys)
            case 0xDD:
                guard body.count == 2 else { return nil }
            case 0xC0:
                guard size == nil, body.count >= 6, body[start] == 8 else { return nil }
                let count = Int(body[start + 5])
                let height = Int(body[start + 1]) << 8 | Int(body[start + 2])
                let width = Int(body[start + 3]) << 8 | Int(body[start + 4])
                guard [1, 3].contains(count), body.count == 6 + 3 * count, width > 0, height > 0
                else { return nil }
                for component in 0..<count {
                    used.insert(body[start + 8 + 3 * component])
                }
                size = (width, height)
            case 0xDA:
                guard size != nil, !body.isEmpty else { return nil }
                let count = Int(body[start])
                guard count >= 1, body.count == 4 + 2 * count,
                    Array(body.suffix(3)) == [0, 63, 0]
                else { return nil }
                for component in 0..<count {
                    let tables = body[start + 2 + 2 * component]
                    used.insert(0x10 | tables >> 4)
                    used.insert(0x14 | tables & 0x0F)
                }
                index = end
                while index + 1 < bytes.count,
                    bytes[index] != 0xFF || bytes[index + 1] == 0
                        || (0xD0...0xD7).contains(bytes[index + 1])
                {
                    index += 1
                }
                scanned = true
                continue
            default:
                return nil
            }
            index = end
        }
        return nil
    }

    private static func quantizationKeys(_ body: ArraySlice<UInt8>) -> Set<UInt8>? {
        var keys = Set<UInt8>()
        var index = body.startIndex
        while index < body.endIndex {
            let info = body[index]
            guard info >> 4 <= 1, info & 0x0F <= 3, keys.insert(info & 0x0F).inserted else {
                return nil
            }
            index += 1 + 64 * Int(info >> 4 + 1)
        }
        return index == body.endIndex && !keys.isEmpty ? keys : nil
    }

    private static func huffmanKeys(_ body: ArraySlice<UInt8>) -> Set<UInt8>? {
        var keys = Set<UInt8>()
        var index = body.startIndex
        while index < body.endIndex {
            let info = body[index]
            guard info >> 4 <= 1, info & 0x0F <= 3, index + 17 <= body.endIndex,
                keys.insert(0x10 | (info >> 4) << 2 | info & 0x0F).inserted
            else { return nil }
            let total = body[(index + 1)..<(index + 17)].reduce(0) { $0 + Int($1) }
            guard total <= 256 else { return nil }
            index += 17 + total
        }
        return index == body.endIndex && !keys.isEmpty ? keys : nil
    }
}

enum ShareFrame: Hashable, Sendable {
    case screen(ShareStill)
    case withheld(capturedAt: Date, reason: ShareWithheld)

    var capturedAt: Date {
        switch self {
        case .screen(let still): still.capturedAt
        case .withheld(let capturedAt, _): capturedAt
        }
    }
}

struct ShareFingerprint: Hashable, Sendable {
    let digest: Data
}

struct ShareMaterial: Hashable, Sendable {
    static let frameLimit = 3
    static let span: TimeInterval = 60

    let time: Date
    let recipient: ShareRecipient
    let frames: [ShareFrame]
    let fingerprint: ShareFingerprint

    init?(time: Date, recipient: ShareRecipient, frames: [ShareFrame]) {
        let stills = frames.compactMap { frame -> ShareStill? in
            guard case .screen(let still) = frame else { return nil }
            return still
        }
        guard (1...Self.frameLimit).contains(frames.count),
            zip(frames, frames.dropFirst()).allSatisfy({ $0.capturedAt < $1.capturedAt }),
            let first = frames.first?.capturedAt, let last = frames.last?.capturedAt,
            last.timeIntervalSince(first) <= Self.span,
            frames.allSatisfy({ abs($0.capturedAt.timeIntervalSince(time)) <= Self.span }),
            Set(stills.map(\.displayID)).count <= 1,
            Set(stills.map(\.frameID)).count == stills.count
        else { return nil }
        self.time = time
        self.recipient = recipient
        self.frames = frames
        fingerprint = Self.fingerprint(time: time, recipient: recipient, frames: frames)
    }

    var screenCount: Int {
        frames.count(where: { if case .screen = $0 { true } else { false } })
    }

    var summary: String {
        let shared =
            switch screenCount {
            case 0: "Nothing to share"
            case 1: "1 screen"
            default: "\(screenCount) screens"
            }
        let withheld = frames.count - screenCount
        return withheld == 0 ? shared : "\(shared), \(withheld) withheld"
    }

    private static func fingerprint(
        time: Date,
        recipient: ShareRecipient,
        frames: [ShareFrame]
    ) -> ShareFingerprint {
        var hasher = SHA256()
        func add(_ value: UInt64) {
            withUnsafeBytes(of: value.bigEndian) { hasher.update(bufferPointer: $0) }
        }
        func add(_ data: Data) {
            add(UInt64(data.count))
            hasher.update(data: data)
        }
        func add(_ id: UUID) { withUnsafeBytes(of: id.uuid) { hasher.update(bufferPointer: $0) } }
        func add(_ date: Date) { add(date.timeIntervalSinceReferenceDate.bitPattern) }
        add(Data("recall.share.v3".utf8))
        add(time)
        add(Data(recipient.app.rawValue.utf8))
        add(recipient.registration)
        add(UInt64(frames.count))
        for frame in frames {
            switch frame {
            case .screen(let still):
                add(0)
                add(UInt64(bitPattern: still.frameID))
                add(UInt64(still.displayID))
                add(still.capturedAt)
                add(still.jpeg)
            case .withheld(let capturedAt, let reason):
                add(1)
                add(capturedAt)
                add(UInt64(reason.rawValue))
            }
        }
        return ShareFingerprint(digest: Data(hasher.finalize()))
    }
}

enum ShareRefusal: Hashable, Sendable {
    case expired
    case stale
    case unavailable
    case failed
    case timedOut

    var message: String {
        switch self {
        case .expired: "This preview expired. Nothing was approved."
        case .stale: "These screens changed after the preview. Nothing was approved."
        case .unavailable: "This connection is no longer available. Nothing was approved."
        case .failed: "Recall couldn’t save this approval. Nothing was approved."
        case .timedOut: "No confirmation arrived in time. Recall withdrew the approval."
        }
    }
}

enum ShareHandoff: Hashable, Sendable {
    case confirmed
    case refused(ShareRefusal)
}

struct ShareSubmission: Hashable, Sendable {
    let id: UUID
    let material: ShareMaterial
}

@MainActor
protocol ShareApprovalSink: AnyObject {
    func record(_ submission: ShareSubmission) async -> ShareHandoff
    func revoke(_ submission: ShareSubmission)
}

enum ShareApprovalState: Hashable, Sendable {
    case empty
    case reviewing(ShareMaterial)
    case submitting(ShareMaterial)
    case approved(ShareMaterial)
    case refused(ShareMaterial, ShareRefusal)
    case cancelled
}

@MainActor @Observable
final class ShareApprovalModel {
    static let replyLimit = Duration.seconds(30)

    private(set) var state = ShareApprovalState.empty
    private(set) var presentation = UUID()
    private(set) var replaced = false
    private var current: ShareSubmission?
    private var timer: Task<Void, Never>?
    private let sink: any ShareApprovalSink
    private let wait: @MainActor (Duration) async throws -> Void

    init(
        sink: any ShareApprovalSink,
        wait: @escaping @MainActor (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.sink = sink
        self.wait = wait
    }

    func review(_ material: ShareMaterial) {
        let replacing = state != .empty
        leave()
        replaced = replacing
        state = .reviewing(material)
    }

    func useReplacement(_ shown: UUID) {
        guard case .reviewing = state, replaced, shown == presentation else { return }
        replaced = false
        presentation = UUID()
    }

    @discardableResult
    func approve(_ shown: ShareFingerprint, presentation seen: UUID) -> Bool {
        guard case .reviewing(let material) = state, !replaced, seen == presentation,
            material.fingerprint == shown, material.screenCount > 0
        else { return false }
        let submission = ShareSubmission(id: UUID(), material: material)
        current = submission
        state = .submitting(material)
        Task { finish(submission, await sink.record(submission)) }
        timer = Task {
            try? await wait(Self.replyLimit)
            guard !Task.isCancelled else { return }
            expire(submission)
        }
        return true
    }

    func cancel() {
        switch state {
        case .reviewing, .submitting, .approved, .refused:
            leave()
            replaced = false
            state = .cancelled
        case .empty, .cancelled:
            return
        }
    }

    private func finish(_ submission: ShareSubmission, _ handoff: ShareHandoff) {
        guard current == submission, case .submitting(let material) = state else {
            if handoff == .confirmed { sink.revoke(submission) }
            return
        }
        stopTimer()
        switch handoff {
        case .confirmed:
            state = .approved(material)
        case .refused(let reason):
            current = nil
            state = .refused(material, reason)
        }
    }

    private func expire(_ submission: ShareSubmission) {
        guard current == submission, case .submitting(let material) = state else { return }
        current = nil
        timer = nil
        sink.revoke(submission)
        state = .refused(material, .timedOut)
    }

    private func leave() {
        switch state {
        case .submitting, .approved:
            if let current { sink.revoke(current) }
        case .empty, .reviewing, .refused, .cancelled:
            break
        }
        current = nil
        presentation = UUID()
        stopTimer()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }
}
