import CryptoKit
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

struct ShareRecipient: Hashable, Sendable {
    static let labelLimit = 40
    static let identifierLimit = 128

    let name: String
    let registration: UUID
    var launcher: String?
    var pairing: String?
    var code: String?

    var readableName: String? { Self.readable(name) }
    var readableLauncher: String? { launcher.flatMap(Self.signed) }
    var readablePairing: String? {
        pairing.flatMap { Self.code($0, shape: "XXXX-XXXX", from: Self.pairingCharacters) }
    }
    var readableCode: String? {
        code.flatMap { Self.code($0, shape: "XXXX", from: Self.requestCharacters) }
    }

    var isReadable: Bool {
        readableName != nil && readablePairing != nil && readableCode != nil
    }

    private static let letters = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".unicodeScalars
    )
    private static let marks = Set(" -_()'&+".unicodeScalars)
    private static let pairingCharacters = Set("ABCDEFGHJKMNPQRSTVWXYZ23456789".unicodeScalars)
    private static let requestCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".unicodeScalars)
    private static let teamCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".unicodeScalars)

    private static func readable(_ label: String) -> String? {
        let scalars = Array(label.unicodeScalars)
        guard (1...labelLimit).contains(scalars.count),
            scalars.allSatisfy({ letters.contains($0) || marks.contains($0) }),
            scalars.contains(where: letters.contains),
            scalars.first != " ", scalars.last != " ", !label.contains("  ")
        else { return nil }
        return label
    }

    private static func code(
        _ value: String,
        shape: String,
        from characters: Set<Unicode.Scalar>
    ) -> String? {
        let scalars = Array(value.unicodeScalars)
        let pattern = Array(shape.unicodeScalars)
        guard scalars.count == pattern.count,
            zip(scalars, pattern).allSatisfy({ $1 == "X" ? characters.contains($0) : $0 == $1 })
        else { return nil }
        return value
    }

    private static func signed(_ label: String) -> String? {
        let scalars = Array(label.unicodeScalars)
        let tail = scalars.suffix(13)
        guard scalars.count > 13, tail.first == " ", tail.dropFirst().first == "(",
            tail.last == ")", tail.dropFirst(2).dropLast().allSatisfy(teamCharacters.contains)
        else { return nil }
        let identifier = scalars.dropLast(13)
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard identifier.count <= identifierLimit,
            parts.count >= 2 || identifier.elementsEqual("codex".unicodeScalars),
            parts.allSatisfy({ part in
                !part.isEmpty && part.first != "-" && part.last != "-"
                    && part.allSatisfy { letters.contains($0) || $0 == "-" }
            })
        else { return nil }
        return label
    }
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
    let image: CGImage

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
        self.image = image
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.frameID == rhs.frameID && lhs.displayID == rhs.displayID
            && lhs.capturedAt == rhs.capturedAt && lhs.jpeg == rhs.jpeg
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(frameID)
        hasher.combine(displayID)
        hasher.combine(capturedAt)
        hasher.combine(jpeg)
    }

    private static func canonicalSize(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var index = 2
        var size: (width: Int, height: Int)?
        var defined = Set<UInt8>()
        var used = Set<UInt8>()
        var scanned = false
        var restart: Int?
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
                guard restart == nil, body.count == 2 else { return nil }
                restart = Int(body[start]) << 8 | Int(body[start + 1])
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
                var next: UInt8 = 0xD0
                while index + 1 < bytes.count,
                    bytes[index] != 0xFF || bytes[index + 1] == 0
                        || (0xD0...0xD7).contains(bytes[index + 1])
                {
                    if bytes[index] == 0xFF, bytes[index + 1] != 0 {
                        guard (restart ?? 0) > 0, bytes[index + 1] == next else { return nil }
                        next = next == 0xD7 ? 0xD0 : next + 1
                        index += 1
                    }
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

struct ShareRegion: Hashable, Sendable {
    static let whole = 1_000
    static let smallest = 10
    static let largestArea = whole * whole / 2
    static let largestFrame = 33_177_600

    let left: Int
    let top: Int
    let width: Int
    let height: Int
    let frameWidth: Int
    let frameHeight: Int

    init?(left: Int, top: Int, width: Int, height: Int, frameWidth: Int, frameHeight: Int) {
        let sides = Self.smallest...Self.whole
        guard sides.contains(width), sides.contains(height), width * height <= Self.largestArea,
            (0...(Self.whole - width)).contains(left), (0...(Self.whole - height)).contains(top),
            frameWidth > 0, frameHeight > 0, frameWidth <= Self.largestFrame / frameHeight
        else { return nil }
        self.left = left
        self.top = top
        self.width = width
        self.height = height
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        let cut = pixels
        guard cut.width < frameWidth || cut.height < frameHeight else { return nil }
    }

    var pixels: (left: Int, top: Int, width: Int, height: Int) {
        let first = self.left * frameWidth / Self.whole
        let upper = self.top * frameHeight / Self.whole
        let right = ((self.left + width) * frameWidth + Self.whole - 1) / Self.whole
        let bottom = ((self.top + height) * frameHeight + Self.whole - 1) / Self.whole
        return (first, upper, right - first, bottom - upper)
    }

    var unit: CGRect {
        let cut = pixels
        return CGRect(
            x: Double(cut.left) / Double(frameWidth),
            y: Double(cut.top) / Double(frameHeight),
            width: Double(cut.width) / Double(frameWidth),
            height: Double(cut.height) / Double(frameHeight)
        )
    }
}

struct SharePart: Hashable, Sendable {
    static let edges = [768, 512]

    let outgoing: ShareStill
    let context: ShareStill
    let region: ShareRegion

    init?(outgoing: ShareStill, context: ShareStill, region: ShareRegion) {
        let cut = region.pixels
        guard outgoing.frameID == context.frameID, outgoing.displayID == context.displayID,
            outgoing.capturedAt == context.capturedAt,
            Self.edges.contains(where: {
                Self.encoded(cut.width, cut.height, edge: $0) == [outgoing.width, outgoing.height]
            }),
            Self.sameShape(context.width, context.height, region.frameWidth, region.frameHeight)
        else { return nil }
        self.outgoing = outgoing
        self.context = context
        self.region = region
    }

    var isNative: Bool {
        let cut = region.pixels
        return outgoing.width == cut.width && outgoing.height == cut.height
    }

    private static func encoded(_ width: Int, _ height: Int, edge: Int) -> [Int] {
        let scale = min(1, Double(edge) / Double(max(width, height)))
        return [width, height].map { max(1, Int((Double($0) * scale).rounded())) }
    }

    private static func sameShape(_ width: Int, _ height: Int, _ fullWidth: Int, _ fullHeight: Int)
        -> Bool
    {
        abs(width * fullHeight - height * fullWidth) <= fullWidth + fullHeight
    }
}

enum ShareFrame: Hashable, Sendable {
    case screen(ShareStill)
    case part(SharePart)
    case withheld(capturedAt: Date, reason: ShareWithheld)

    var capturedAt: Date {
        switch self {
        case .screen(let still): still.capturedAt
        case .part(let part): part.outgoing.capturedAt
        case .withheld(let capturedAt, _): capturedAt
        }
    }

    var outgoing: ShareStill? {
        switch self {
        case .screen(let still): still
        case .part(let part): part.outgoing
        case .withheld: nil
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
        let stills = frames.compactMap(\.outgoing)
        let parts = frames.count(where: { if case .part = $0 { true } else { false } })
        guard (1...Self.frameLimit).contains(frames.count), parts == 0 || frames.count == 1,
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

    var outgoing: [ShareStill] { frames.compactMap(\.outgoing) }

    var screenCount: Int { outgoing.count }

    var displayID: UInt32? { outgoing.first?.displayID }

    var part: SharePart? {
        guard case .part(let part) = frames.first else { return nil }
        return part
    }

    var summary: String {
        if part != nil { return "1 part of a screen" }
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
        func add(_ still: ShareStill) {
            add(UInt64(bitPattern: still.frameID))
            add(UInt64(still.displayID))
            add(still.capturedAt)
            add(still.jpeg)
        }
        add(Data("recall.share.v5".utf8))
        add(time)
        add(Data(recipient.name.utf8))
        add(recipient.registration)
        for label in [recipient.launcher, recipient.pairing, recipient.code] {
            add(UInt64(label == nil ? 0 : 1))
            add(Data((label ?? "").utf8))
        }
        add(UInt64(frames.count))
        for frame in frames {
            switch frame {
            case .screen(let still):
                add(0)
                add(still)
            case .part(let part):
                add(2)
                let region = part.region
                let cut = region.pixels
                for number in [
                    region.left, region.top, region.width, region.height, region.frameWidth,
                    region.frameHeight, cut.left, cut.top, cut.width, cut.height,
                ] {
                    add(UInt64(number))
                }
                add(part.outgoing)
                add(part.context)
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
    case confirmed(until: Date)
    case refused(ShareRefusal)
}

enum ShareEnding: Hashable, Sendable {
    case released(Date)
    case uncertain(Date)
    case unreleased
    case withdrawn
    case expired
    case replaced
    case disconnected
    case blocked

    var released: Date? {
        switch self {
        case .released(let time), .uncertain(let time): time
        case .unreleased, .withdrawn, .expired, .replaced, .disconnected, .blocked: nil
        }
    }

    var spent: Bool {
        switch self {
        case .released, .uncertain, .unreleased: true
        case .withdrawn, .expired, .replaced, .disconnected, .blocked: false
        }
    }

    var message: String {
        switch self {
        case .released(let time):
            "Released once to the paired session at \(Self.clock(time)). "
                + "Recall can’t confirm it arrived or was read. Revoking can’t take it back."
        case .uncertain(let time):
            "Recall was releasing it to the paired session at \(Self.clock(time)) "
                + "and can’t tell how much left. Treat it as sent. "
                + "This approval is used up and won’t be retried."
        case .unreleased:
            "Nothing left Recall. This approval is used up and won’t be retried."
        case .withdrawn: "Revoked before it was released. Nothing was shared."
        case .expired: "Expired before it was fetched. Nothing was shared."
        case .replaced: "The app replaced or cancelled its request. Nothing was shared."
        case .disconnected: "The connection ended before it fetched anything. Nothing was shared."
        case .blocked: "Recall’s final check stopped the release. Nothing was shared."
        }
    }

    private static func clock(_ time: Date) -> String {
        time.formatted(.dateTime.hour().minute().second())
    }
}

struct ShareSubmission: Hashable, Sendable {
    let id: UUID
    let material: ShareMaterial
}

@MainActor
protocol ShareApprovalSink: AnyObject {
    func record(_ submission: ShareSubmission) async -> ShareHandoff
    func revoke(_ submission: ShareSubmission) -> ShareEnding
    func ending(of submission: ShareSubmission) async -> ShareEnding
}

enum ShareApprovalState: Hashable, Sendable {
    case empty
    case reviewing(ShareMaterial)
    case submitting(ShareMaterial)
    case approved(ShareMaterial, until: Date)
    case refused(ShareMaterial, ShareRefusal)
    case ended(ShareMaterial, ShareEnding)
    case cancelled
}

@MainActor @Observable
final class ShareApprovalModel {
    static let replyLimit = Duration.seconds(30)
    static let lifetime = Duration.seconds(60)

    private(set) var state = ShareApprovalState.empty
    private(set) var presentation = UUID()
    private(set) var replaced = false
    private(set) var earlierRelease: ShareEnding?
    private var current: ShareSubmission?
    private var deadline = Date.distantPast
    private var timer: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private let sink: any ShareApprovalSink
    private let wait: @MainActor (Duration) async throws -> Void
    private let now: @MainActor () -> Date

    init(
        sink: any ShareApprovalSink,
        wait: @escaping @MainActor (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.sink = sink
        self.wait = wait
        self.now = now
    }

    func review(_ material: ShareMaterial) {
        let replacing = state != .empty
        let shown: ShareEnding? = if case .ended(_, let ending) = state { ending } else { nil }
        let answer = leave()
        replaced = replacing
        earlierRelease = [answer, shown].lazy.compactMap { $0 }.first { $0.released != nil }
        state = .reviewing(material)
    }

    func requestEnded(_ ending: ShareEnding, for shown: ShareFingerprint) {
        guard case .reviewing(let material) = state, material.fingerprint == shown else { return }
        switch ending {
        case .released, .uncertain, .unreleased, .withdrawn: return
        case .expired, .replaced, .disconnected, .blocked: break
        }
        leave()
        replaced = false
        state = .ended(material, ending)
    }

    func useReplacement(_ shown: UUID) {
        guard case .reviewing = state, replaced, shown == presentation else { return }
        replaced = false
        presentation = UUID()
    }

    @discardableResult
    func approve(_ shown: ShareFingerprint, presentation seen: UUID) -> Bool {
        guard case .reviewing(let material) = state, !replaced, seen == presentation,
            material.fingerprint == shown, material.screenCount > 0, material.recipient.isReadable
        else { return false }
        let submission = ShareSubmission(id: UUID(), material: material)
        current = submission
        deadline = now().addingTimeInterval(TimeInterval(Self.lifetime.components.seconds))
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
        case .reviewing, .refused, .ended:
            leave()
            replaced = false
            state = .cancelled
        case .submitting(let material):
            let answer = leave()
            replaced = false
            state = if let answer, answer.spent { .ended(material, answer) } else { .cancelled }
        case .approved(let material, _):
            let answer = leave() ?? .withdrawn
            replaced = false
            state = .ended(material, answer)
        case .empty, .cancelled:
            return
        }
    }

    private func finish(_ submission: ShareSubmission, _ handoff: ShareHandoff) {
        guard current == submission, case .submitting(let material) = state else {
            if case .confirmed = handoff { _ = sink.revoke(submission) }
            return
        }
        stopTimers()
        switch handoff {
        case .confirmed(let until):
            deadline = min(deadline, until)
            state = .approved(material, until: deadline)
            let remaining = max(0, deadline.timeIntervalSince(now()))
            timer = Task {
                try? await wait(.seconds(remaining))
                guard !Task.isCancelled else { return }
                lapse(submission)
            }
            watcher = Task { conclude(submission, await sink.ending(of: submission)) }
        case .refused(let reason):
            current = nil
            state = .refused(material, reason)
        }
    }

    private func expire(_ submission: ShareSubmission) {
        guard current == submission, case .submitting(let material) = state else { return }
        state =
            switch leave() ?? .withdrawn {
            case .withdrawn: .refused(material, .timedOut)
            case let ending: .ended(material, ending)
            }
    }

    private func lapse(_ submission: ShareSubmission) {
        guard current == submission, case .approved(let material, _) = state else { return }
        let answer = leave() ?? .withdrawn
        state = .ended(material, answer == .withdrawn ? .expired : answer)
    }

    private func conclude(_ submission: ShareSubmission, _ ending: ShareEnding) {
        guard current == submission, case .approved(let material, _) = state else { return }
        current = nil
        stopTimers()
        state = .ended(material, ending)
    }

    @discardableResult
    private func leave() -> ShareEnding? {
        let answer: ShareEnding? =
            switch state {
            case .submitting, .approved: current.map(sink.revoke)
            case .empty, .reviewing, .refused, .ended, .cancelled: nil
            }
        current = nil
        presentation = UUID()
        stopTimers()
        return answer
    }

    private func stopTimers() {
        timer?.cancel()
        timer = nil
        watcher?.cancel()
        watcher = nil
    }
}
