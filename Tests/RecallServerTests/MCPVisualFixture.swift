import CryptoKit
import Foundation
import ImageIO
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

final class ApprovalLedger: VisualApprovals, @unchecked Sendable {
    private let lock = NSLock()
    private var approvals: [VisualApproval] = []
    private var reads = 0
    private var refusing = false

    var waiting: [VisualApproval] { lock.withLock { approvals } }
    var readCount: Int { lock.withLock { reads } }

    func add(_ approval: VisualApproval) {
        lock.withLock { approvals.append(approval) }
    }

    func revoke(_ id: UUID) {
        lock.withLock { approvals.removeAll { $0.id == id } }
    }

    func open(for recipient: VisualRecipient, from start: Date, through end: Date) throws
        -> [VisualApproval]
    {
        lock.withLock {
            reads += 1
            return approvals
        }
    }

    func refuseRedeem(_ refuse: Bool) {
        lock.withLock { refusing = refuse }
    }

    func redeem(_ spent: [VisualApproval], at time: Date) throws -> Bool {
        lock.withLock {
            guard !refusing, spent.allSatisfy(approvals.contains) else { return false }
            approvals.removeAll(where: spent.contains)
            return true
        }
    }
}

final class MediaOpens: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func add() {
        lock.withLock { count += 1 }
    }
}

struct VisualReply {
    let bytes: Int
    let raw: String
    let isError: Bool
    let text: String
    let note: [String: Any]?
    let images: [Data]
    let blocks: [[String: Any]]

    var stills: [[String: Any]] { note?["images"] as? [[String: Any]] ?? [] }
    var isUnavailable: Bool { !isError && images.isEmpty && text == VisualTool.unavailable }
}

struct VisualFixture {
    static let bundleID = "example.sketch"

    let folder: URL
    let registration: UUID
    let client: AIApp
    let database: RecallDatabase
    let mediaKey: Data
    let start: Date
    let frames: [FrameRecord]
    let ledger = ApprovalLedger()
    let opens = MediaOpens()

    static func moment(
        at time: Date,
        until seen: Date?,
        bundleID: String = bundleID,
        title: String = "Canvas",
        text: String = "layout draft"
    ) -> Moment {
        Moment(
            timestamp: time,
            appName: "Sketch",
            bundleID: bundleID,
            windowTitle: title,
            url: "https://draw.example.com/board",
            text: text,
            source: .accessibility,
            updatedAt: seen
        )
    }

    static func make(
        frames count: Int = 4,
        spacing: TimeInterval = 2,
        width: Int = 320,
        height: Int = 192,
        displays: [UInt32] = [1],
        client: AIApp = .codex,
        offset: TimeInterval = 0,
        moments: ((Date) -> [Moment])? = nil
    ) async throws -> VisualFixture {
        let folder = temporaryFolder("recall-visual")
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let mediaKey = DatabaseKey.random()
        let start = Date(
            timeIntervalSince1970: (Date().timeIntervalSince1970 - 300).rounded(.down) + offset
        )
        let seen = start.addingTimeInterval(Double(count) * spacing + 1)
        let known = moments?(start) ?? [moment(at: start.addingTimeInterval(-1), until: seen)]
        for moment in known {
            try database.moments.insert(moment)
        }
        for display in displays {
            await SyntheticVideo.record(
                database: database,
                mediaFiles: media(folder, mediaKey),
                dataDirectory: folder,
                start: start,
                displayID: display,
                count: count,
                spacing: spacing,
                width: width,
                height: height
            )
        }
        let frames = try database.video.frames(from: start.addingTimeInterval(-1), to: seen)
        let registration = UUID()
        try register(registration, as: client, in: folder)
        return VisualFixture(
            folder: folder,
            registration: registration,
            client: client,
            database: database,
            mediaKey: mediaKey,
            start: start,
            frames: frames
        )
    }

    static func media(
        _ folder: URL,
        _ key: Data,
        opened: (@Sendable () -> Void)? = nil
    ) -> LazyMediaFiles {
        LazyMediaFiles {
            opened?()
            return try EncryptedFileStore(
                dataDirectory: folder,
                key: key,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    }

    func queries(opened: (@Sendable () -> Void)? = nil) -> RecallQueries {
        RecallQueries(
            database: database,
            searcher: ServiceSearch(database: database, engine: nil),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder,
            mediaFiles: Self.media(folder, mediaKey, opened: opened)
        )
    }

    static func register(_ registration: UUID?, as client: AIApp, in folder: URL) throws {
        let owner = folder.appendingPathComponent("mcp-\(client.rawValue).json")
        try? FileManager.default.removeItem(at: owner)
        if let registration {
            try JSONEncoder().encode(registration).write(to: owner)
        }
    }

    var recipient: VisualRecipient {
        VisualRecipient(client: client.rawValue, registration: registration)
    }

    var otherClient: AIApp { client == .codex ? .claudeDesktop : .codex }

    func server(
        registration: UUID? = nil,
        now: (@Sendable () -> Date)? = nil,
        whileDecoding work: (@Sendable () -> Void)? = nil
    ) -> MCPServer {
        let opens = opens
        var sharing = VisualSharing(
            registration: registration ?? self.registration,
            approvals: ledger
        )
        if let now { sharing.now = now }
        return MCPServer(
            queries: queries {
                opens.add()
                work?()
            },
            visual: sharing
        )
    }

    func at(_ seconds: TimeInterval) -> String {
        VisualTool.stamp(start.addingTimeInterval(seconds))
    }

    @discardableResult
    func approve(
        _ frame: FrameRecord,
        change: (inout VisualApproval) -> Void = { _ in }
    ) async throws -> VisualApproval {
        let still = try await queries().visualPreview(frameID: try #require(frame.id)).get()
        var approval = VisualApproval(
            still: still,
            recipient: recipient,
            dataDirectory: folder,
            approvedAt: Date()
        )
        change(&approval)
        ledger.add(approval)
        return approval
    }

    @discardableResult
    func forgeApproval(_ frame: FrameRecord) throws -> VisualApproval {
        let still = VisualStill(
            frameID: try #require(frame.id),
            capturedAt: frame.capturedAt,
            displayID: frame.displayID,
            appName: "Sketch",
            image: Data(),
            mimeType: "image/jpeg",
            width: 0,
            height: 0,
            sha256: String(repeating: "0", count: 64)
        )
        let approval = VisualApproval(
            still: still,
            recipient: recipient,
            dataDirectory: folder,
            approvedAt: Date()
        )
        ledger.add(approval)
        return approval
    }

    func configure(_ json: String) throws {
        try Self.configure(json, in: folder)
    }

    static func configure(_ json: String, in folder: URL) throws {
        try Data(json.utf8).write(
            to: folder.appendingPathComponent(UserSettings.fileName),
            options: .atomic
        )
    }

    var hasPlaintextMedia: Bool {
        let files = FileManager.default
        return files.fileExists(atPath: folder.appendingPathComponent("playback").path)
            || files.fileExists(atPath: EncryptedFileStore.playbackFolder(for: folder).path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

func visualRPC(_ server: MCPServer, method: String, params: [String: Any] = [:]) async throws
    -> (reply: [String: Any], raw: Data)
{
    let message = try JSONSerialization.data(
        withJSONObject: ["jsonrpc": "2.0", "id": 7, "method": method, "params": params]
    )
    let data = try #require(await server.handle(message))
    let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(reply["jsonrpc"] as? String == "2.0")
    #expect(reply["id"] as? Int == 7)
    return (reply, data)
}

func visualToolNames(_ server: MCPServer) async throws -> [String] {
    let listed = try await visualRPC(server, method: "tools/list").reply
    let tools = try #require((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    return tools.compactMap { $0["name"] as? String }
}

func screenImage(_ server: MCPServer, _ arguments: [String: Any]) async throws -> VisualReply {
    let (reply, data) = try await visualRPC(
        server,
        method: "tools/call",
        params: ["name": VisualTool.name, "arguments": arguments]
    )
    let result = try #require(reply["result"] as? [String: Any])
    let blocks = try #require(result["content"] as? [[String: Any]])
    let text = try #require(blocks.first?["text"] as? String)
    #expect(blocks.first?["type"] as? String == "text")
    var images: [Data] = []
    for block in blocks.dropFirst() {
        #expect(Set(block.keys) == ["type", "data", "mimeType"])
        #expect(block["type"] as? String == "image")
        #expect(block["mimeType"] as? String == "image/jpeg")
        let encoded = try #require(block["data"] as? String)
        images.append(try #require(Data(base64Encoded: encoded)))
    }
    return VisualReply(
        bytes: data.count,
        raw: String(decoding: data, as: UTF8.self),
        isError: result["isError"] as? Bool == true,
        text: text,
        note: try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
        images: images,
        blocks: blocks
    )
}

func visualDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func visualPixelSize(_ jpeg: Data) -> (width: Int, height: Int)? {
    guard jpeg.starts(with: [0xFF, 0xD8]),
        let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
        CGImageSourceGetCount(source) == 1,
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return (image.width, image.height)
}

struct StrictJPEG: Equatable {
    let markers: [UInt8]
    let width: Int
    let height: Int

    init?(_ jpeg: Data) {
        let bytes = [UInt8](jpeg)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8,
            bytes.suffix(2) == [0xFF, 0xD9]
        else { return nil }
        var markers: [UInt8] = []
        var frame: (width: Int, height: Int)?
        var index = 2
        var inScan = false
        while index + 4 <= bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            let end = index + 2 + length
            guard length >= 2, end <= bytes.count - 2 else { return nil }
            switch marker {
            case 0xE0:
                guard markers.isEmpty, bytes[(index + 4)..<end].starts(with: Array("JFIF".utf8))
                else { return nil }
            case 0xC0, 0xC1, 0xC2:
                guard frame == nil, !inScan, length >= 7 else { return nil }
                frame = (
                    Int(bytes[index + 7]) << 8 | Int(bytes[index + 8]),
                    Int(bytes[index + 5]) << 8 | Int(bytes[index + 6])
                )
            case 0xDB, 0xC4, 0xDD:
                break
            case 0xDA:
                guard frame != nil else { return nil }
                inScan = true
            default:
                return nil
            }
            markers.append(marker)
            index = end
            guard marker == 0xDA else { continue }
            while index < bytes.count - 2 {
                if bytes[index] != 0xFF {
                    index += 1
                } else if bytes[index + 1] == 0x00 || (0xD0...0xD7).contains(bytes[index + 1]) {
                    index += 2
                } else {
                    break
                }
            }
        }
        guard index == bytes.count - 2, inScan, let frame,
            let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.jpeg",
            CGImageSourceGetCount(source) == 1,
            CGImageSourceGetStatus(source) == .statusComplete,
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            image.width == frame.width, image.height == frame.height
        else { return nil }
        self.markers = markers
        width = frame.width
        height = frame.height
    }
}

