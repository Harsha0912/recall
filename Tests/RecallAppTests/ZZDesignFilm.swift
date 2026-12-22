import AppKit
import CoreVideo
import Foundation
import ObjectiveC
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallServer
import RecallStorage
import RecallTestSupport
import ScreenCaptureKit
import SwiftUI
import Testing

@testable import RecallApp
@testable import RecallScreen

private let filmOut = ProcessInfo.processInfo.environment["RECALL_FILM"]
private let filmParts = Set(
    (ProcessInfo.processInfo.environment["RECALL_FILM_PARTS"] ?? "").split(separator: ",").map(String.init)
)

@MainActor
enum Quiet {
    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 2)
    static var done = false

    static func yes(_ type: AnyClass, _ name: String) {
        let selector = NSSelectorFromString(name)
        let block: @convention(block) (AnyObject) -> Bool = { _ in true }
        class_replaceMethod(type, selector, imp_implementationWithBlock(block), "B@:")
    }

    static func start() {
        guard !done else { return }
        done = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        for name in ["isKeyWindow", "isMainWindow", "hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance", "_hasKeyAppearance", "_hasActiveControls"] {
            yes(NSWindow.self, name)
        }
        yes(NSApplication.self, "isActive")
        let front: @convention(block) (NSWindow, AnyObject?) -> Void = { window, _ in
            MainActor.assumeIsolated {
                window.level = Quiet.level
                window.orderFront(nil)
            }
        }
        class_replaceMethod(NSWindow.self, NSSelectorFromString("makeKeyAndOrderFront:"), imp_implementationWithBlock(front), "v@:@")
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        class_replaceMethod(NSApplication.self, NSSelectorFromString("activate"), imp_implementationWithBlock(nothing), "v@:")
        let nothingFlag: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        class_replaceMethod(NSApplication.self, NSSelectorFromString("activateIgnoringOtherApps:"), imp_implementationWithBlock(nothingFlag), "v@:B")
    }
}

@MainActor
final class Camera {
    let folder: URL
    let window: NSWindow
    var backdrop: NSWindow?
    private var filter: SCContentFilter?
    private var count = 0
    private var log: [[String: Any]] = []
    private let began = ContinuousClock.now
    private var name = ""
    private var start = ContinuousClock.now

    init(_ window: NSWindow, folder: URL, backdrop: Bool = true) throws {
        self.window = window
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard backdrop else { return }
        let frame = window.frame.insetBy(dx: -60, dy: -60)
        let back = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        back.isReleasedWhenClosed = false
        back.level = NSWindow.Level(rawValue: Quiet.level.rawValue - 1)
        back.contentView = NSHostingView(rootView: FilmWallpaper())
        back.appearance = window.appearance
        back.orderFront(nil)
        self.backdrop = back
    }

    func close() { backdrop?.orderOut(nil); backdrop?.close(); backdrop = nil }

    private func source() async throws -> SCContentFilter {
        if let filter { return filter }
        guard #available(macOS 14.4, *) else { throw CocoaError(.featureUnsupported) }
        for _ in 0..<40 {
            let content = try await SCShareableContent.currentProcess
            if let mine = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) {
                let made = SCContentFilter(desktopIndependentWindow: mine)
                filter = made
                return made
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.featureUnsupported)
    }

    func image() async throws -> CGImage {
        let filter = try await source()
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    static func write(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    func still(_ name: String) async throws {
        try await settle()
        try Self.write(try await image(), to: folder.appendingPathComponent(name + ".png"))
    }

    func settle(_ milliseconds: Int = 350) async throws {
        for _ in 0..<max(1, milliseconds / 25) {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func clip(_ name: String) {
        self.name = name
        start = .now
        log = []
        count = 0
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    private var now: Double {
        let c = (ContinuousClock.now - start).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }

    func mark(_ event: String, _ point: NSPoint? = nil) {
        var row: [String: Any] = ["t": now, "event": event]
        if let point {
            row["x"] = point.x
            row["y"] = window.frame.height - point.y
        }
        log.append(row)
    }

    func roll(_ seconds: Double) async throws {
        let end = now + seconds
        repeat {
            let shot = try await image()
            let file = String(format: "%04d.png", count)
            let at = now
            count += 1
            let url = folder.appendingPathComponent(name).appendingPathComponent(file)
            let data = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [.compressionFactor: 0.1])
            try data?.write(to: url)
            log.append(["t": at, "frame": file])
            try await Task.sleep(for: .milliseconds(10))
        } while now < end
    }

    func cut() throws {
        log.append(["t": now, "event": "end"])
        let data = try JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted])
        try data.write(to: folder.appendingPathComponent(name).appendingPathComponent("log.json"))
    }
}

struct FilmWallpaper: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.10, green: 0.14, blue: 0.24), Color(red: 0.16, green: 0.22, blue: 0.30)]
                : [Color(red: 0.62, green: 0.74, blue: 0.90), Color(red: 0.84, green: 0.88, blue: 0.94)],
            startPoint: .top, endPoint: .bottom
        )
    }
}

struct FakeScreen: View {
    var app = "Numbers"
    var title = ""
    var accent = Color.teal
    var kind = ""
    var step = 0

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [accent.opacity(0.75), accent.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 18) {
                Image(systemName: "circle.hexagongrid.fill")
                Text(app).bold()
                ForEach(["File", "Edit", "View", "Window"], id: \.self) { Text($0) }
                Spacer()
                Image(systemName: "wifi")
                Text("Mon Dec 21")
            }
            .font(.system(size: 15)).padding(.horizontal, 18).frame(height: 32)
            .background(.white.opacity(0.65))
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Circle().fill(.red).frame(width: 13)
                    Circle().fill(.yellow).frame(width: 13)
                    Circle().fill(.green).frame(width: 13)
                    Spacer()
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 40).background(Color(white: 0.93))
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.white)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(radius: 14)
            .padding(EdgeInsets(top: 60, leading: 70, bottom: 44, trailing: 70))
        }
        .frame(width: 1152, height: 720)
        .foregroundStyle(.black)
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder private var content: some View {
        switch kind {
        case "sheet":
            let rows = [
                ("Paper", "Weight", "Under the hose", "Result"),
                ("Rice blend", "60 g", "2 min", "Tore"),
                ("Mulberry", "70 g", step > 0 ? "4 min" : "3 min", step > 0 ? "Split at seam" : "Testing…"),
                ("Mulberry", "90 g", step > 1 ? "10 min" : "3 min", step > 1 ? "Held" : "Testing…"),
                ("Waxed kraft", "80 g", "10 min", "Held, too dark"),
            ]
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack {
                        ForEach(Array([row.0, row.1, row.2, row.3].enumerated()), id: \.offset) { column, cell in
                            Text(cell).frame(maxWidth: .infinity, alignment: .leading)
                                .foregroundStyle(index == 0 ? .gray : column == 3 ? (cell == "Held" ? .green : cell.hasPrefix("T") || cell.hasPrefix("S") ? .red : .orange) : .black)
                                .fontWeight(column == 3 ? .bold : .regular)
                        }
                    }
                    .font(.system(size: 23)).padding(.horizontal, 28).frame(height: 78)
                    Divider()
                }
            }
        case "shop":
            HStack(alignment: .top, spacing: 30) {
                RoundedRectangle(cornerRadius: 10).fill(LinearGradient(colors: [Color(red: 0.98, green: 0.95, blue: 0.86), Color(red: 0.9, green: 0.82, blue: 0.66)], startPoint: .top, endPoint: .bottom)).frame(width: 380, height: 420)
                VStack(alignment: .leading, spacing: 18) {
                    Text("Mulberry paper 90 gram").font(.system(size: 34, weight: .bold))
                    Text("25 sheets, natural white").font(.system(size: 23)).foregroundStyle(.gray)
                    Text("Ships in two days").font(.system(size: 21))
                    Text("Add to basket").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 26).padding(.vertical, 14).background(.brown, in: Capsule())
                }.padding(.top, 14)
            }.padding(34)
        case "map":
            ZStack {
                Color(red: 0.87, green: 0.93, blue: 0.84)
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 380))
                    p.addCurve(to: CGPoint(x: 1012, y: 150), control1: CGPoint(x: 340, y: 90), control2: CGPoint(x: 620, y: 560))
                }.stroke(Color(red: 0.55, green: 0.76, blue: 0.92), lineWidth: 90)
                Path { p in
                    p.move(to: CGPoint(x: 110, y: 420))
                    p.addCurve(to: CGPoint(x: 900, y: 290), control1: CGPoint(x: 380, y: 200), control2: CGPoint(x: 600, y: 640))
                }.stroke(.orange, style: StrokeStyle(lineWidth: 9, lineCap: .round, dash: [4, 16]))
            }
        case "mail":
            VStack(alignment: .leading, spacing: 20) {
                Text("Permit for the river path").font(.system(size: 34, weight: .bold))
                Text("To: Lantern walk").font(.system(size: 20)).foregroundStyle(.gray)
                Divider()
                Text("The river path is yours from six until ten on Saturday.\n\nPlease keep the footbridge clear and take the lanterns home with you afterward.").font(.system(size: 25)).lineSpacing(9)
            }.padding(38)
        case "call":
            HStack(spacing: 16) {
                VStack(spacing: 16) { tile("W", .purple); tile("O", .teal) }
                VStack(spacing: 16) { tile("L", .blue); tile("You", .orange) }
            }.padding(18).background(Color(white: 0.16))
        default:
            VStack(alignment: .leading, spacing: 22) {
                Text(title).font(.system(size: 34, weight: .bold))
                ForEach(["Small frame 24 cm", "Large frame 40 cm", "Split cane, waxed thread", "Two hundred by Friday"], id: \.self) {
                    Label($0, systemImage: "circle").font(.system(size: 26))
                }
            }.padding(38)
        }
    }

    private func tile(_ name: String, _ color: Color) -> some View {
        Text(name).font(.system(size: 60, weight: .bold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 14))
    }

    @MainActor func pixels() throws -> CVPixelBuffer {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1152, 720, kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = try #require(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let context = try #require(CGContext(
            data: CVPixelBufferGetBaseAddress(frame), width: 1152, height: 720, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(frame), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1152, height: 720))
        return frame
    }
}

@MainActor
struct Story {
    let fixture: PanelSearchFixture
    let day: Date

    init() throws {
        fixture = try PanelSearchFixture()
        let today = Calendar.current.startOfDay(for: Date())
        let base = today.addingTimeInterval(15 * 3600 + 60)
        day = base < Date().addingTimeInterval(-600) ? base : base.addingTimeInterval(-86_400)
    }

    var context: CaptureContext { fixture.context }

    func screen(_ offset: Double, _ length: Double, app: String, id: String, title: String, text: String, look: FakeScreen, picture: Bool = true) async throws {
        let at = day.addingTimeInterval(offset)
        try context.database.moments.insert(Moment(
            timestamp: at, appName: app, bundleID: id, windowTitle: title, text: Chrome.around(app, text),
            source: .accessibility, updatedAt: at.addingTimeInterval(length)))
        guard picture else { return }
        let encoder = try SegmentEncoder(width: 1152, height: 720)
        var kept: [KeptFrame] = []
        nonisolated(unsafe) let pixels = try look.pixels()
        for index in 0..<max(2, min(8, Int(length))) {
            let when = Double(index)
            guard try await encoder.append(pixels, at: when) else { continue }
            kept.append(KeptFrame(capturedAt: at.addingTimeInterval(when + 0.2), offsetMilliseconds: Int(when * 1000)))
        }
        let end = Double(max(2, min(8, Int(length))))
        let data = try await encoder.finish(at: end)
        _ = try SegmentSaver(database: context.database, mediaFiles: context.mediaFiles).save(ClosedSegment(
            displayID: 1, startedAt: at.addingTimeInterval(0.2), endedAt: at.addingTimeInterval(end + 0.2),
            width: 1152, height: 720, movie: data, frames: kept))
    }

    func say(_ offset: Double, _ length: Double, _ stream: AudioStream, _ speaker: String, _ text: String) throws {
        let at = day.addingTimeInterval(offset)
        try context.database.transcripts.insert(TranscriptRecord(
            stream: stream, startedAt: at, endedAt: at.addingTimeInterval(length), speaker: speaker, text: text))
    }

    enum Chrome {
        static func around(_ app: String, _ body: String) -> String {
            let parts: (String, String) = switch app {
            case "Mail": ("Mailboxes\nInbox\nVIP\nFlagged\nDrafts\nSent\nJunk\nTrash\nNew Message\nSearch", "Reply\nReply All\nForward\nArchive\nMove to\nFlag\n3 of 128")
            case "Safari": ("Back\nForward\nReload\nShare\nNew Tab\nShop\nPaper\nTools\nBasket\nSign In", "Add to Basket\nSave for Later\nDelivery\nReturns\nContact\nPrivacy\nTerms")
            case "Numbers": ("View\nZoom\nInsert\nTable\nChart\nText\nShape\nFormat\nOrganize", "Sheet 1\nSheet 2\nSUM\nAVERAGE\nCOUNT\n100%")
            case "Notes": ("All iCloud\nNotes\nShared\nRecently Deleted\nNew Note", "Checklist\nTable\nShare\nFormat")
            case "Maps": ("Search Maps\nGuides\nRecents\nFavorites\nDirections", "Explore\nDriving\nTransit\nSatellite")
            default: ("Mute\nCamera\nShare\nPeople\nLeave", "Grid\nCaptions\nChat\n4 people")
            }
            return parts.0 + "\n" + body + "\n" + parts.1
        }
    }

    func fill() async throws {
        try await screen(-7200, 40, app: "Mail", id: "com.apple.mail", title: "Permit for the river path", text: "Permit for the river path\nThe river path is yours from six until ten on Saturday.\nPlease keep the footbridge clear and take the lanterns home with you afterward.", look: FakeScreen(app: "Mail", title: "Permit for the river path", accent: .blue, kind: "mail"))
        try await screen(-5400, 40, app: "Notes", id: "com.apple.Notes", title: "Frame sizes", text: "Small frame 24 cm, large frame 40 cm, split cane, waxed thread", look: FakeScreen(app: "Notes", title: "Frame sizes", accent: .yellow, kind: "notes"))
        try await screen(-3600, 40, app: "Maps", id: "com.apple.Maps", title: "River path", text: "Start at the footbridge, turn at the weir, 1.4 km", look: FakeScreen(app: "Maps", title: "River path", accent: .green, kind: "map"))
        try await screen(-40, 12, app: "FaceTime", id: "com.apple.FaceTime", title: "Lantern build review", text: "Lantern build review: paper, frames, volunteers, permit", look: FakeScreen(app: "FaceTime", title: "Lantern build review", accent: .gray, kind: "call"))
        try await screen(0, 6, app: "Numbers", id: "com.apple.Numbers", title: "Soak test", text: "Soak test\nRice blend tore after two minutes under the hose.\n70 gram mulberry is still being tested.\n90 gram mulberry is still being tested.", look: FakeScreen(title: "Soak test", kind: "sheet", step: 0))
        try say(1, 4, .mic, "Speaker 1", "Did either of them get through the soak test?")
        try say(6, 5, .system, "Speaker 2", "The ninety gram mulberry did. Ten minutes under the hose and it held.")
        try await screen(7, 8, app: "Numbers", id: "com.apple.Numbers", title: "Soak test", text: "Soak test\nRice blend tore after two minutes under the hose.\n70 gram mulberry split at the seam after four minutes.\n90 gram mulberry held for the full ten minutes.", look: FakeScreen(title: "Soak test", kind: "sheet", step: 2))
        try say(12, 3, .system, "Speaker 2", "The seventy split along the seam.")
        try say(16, 4, .mic, "Speaker 1", "Agreed, then we order the ninety for all two hundred lanterns.")
        try say(22, 3, .system, "Speaker 2", "I'll ask about the price before five.")
        try say(28, 3, .system, "Speaker 3", "Who is bringing the hose on Saturday?")
        try await screen(34, 10, app: "FaceTime", id: "com.apple.FaceTime", title: "Lantern build review", text: "Lantern build review: Saturday, hose, footbridge", look: FakeScreen(app: "FaceTime", title: "Lantern build review", accent: .gray, kind: "call"))
        try await screen(2400, 40, app: "Safari", id: "com.apple.Safari", title: "Paper merchant", text: "Mulberry paper 90 gram\nHandmade sheets with long fibers that stay strong when wet.\n25 sheets, natural white\nShips in two days from our workshop by the canal.", look: FakeScreen(app: "Safari", title: "Paper merchant", accent: .brown, kind: "shop"))
        try await EmbeddingIndexerShim.index(context)
    }
}

enum EmbeddingIndexerShim {
    static let engine = HashingEmbeddingEngine()
    static func index(_ context: CaptureContext) async throws {
        let now = Date().addingTimeInterval(86_400)
        try await EmbeddingIndexer(database: context.database, engine: engine, battery: .never)
            .indexAll(now: { now })
    }
}

extension Story {
    var search: PanelSearch {
        PanelSearch(context: context, search: ServiceSearch(database: context.database, engine: EmbeddingIndexerShim.engine))
    }
}

@MainActor
final class Set1 {
    let story: Story
    let panel = SearchPanelController()
    var state = MenuState()
    var settings: SettingsModel?
    let origin: NSPoint
    let size: NSSize

    init(_ story: Story, size: NSSize = NSSize(width: 720, height: 490)) {
        self.story = story
        self.size = size
        origin = NSPoint(x: 200, y: 160)
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.control = RecordingState(paused: false, callMode: false, visualRecordEnabled: true)
        state.recordsPrivateWindows = false
        state.searchHotKey = HotKeySettings().searchCombo
        state.pauseHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+R")
        state.sourceLines = ["Screen text: recording, 1,204 moments", "Audio: mic recording, system off", "Transcription: up to date", "Visual record: recording"]
        state.appUpdate = AppUpdateMenuState(availability: .unavailable(.notConfigured), consent: .undecided, canCheck: false)
        panel.frontmost = { nil }
        panel.hasModalWindow = { false }
        panel.restore = { _ in }
        panel.displays = { [origin, size] in [PanelDisplay(id: 1, visible: NSRect(x: origin.x - 60, y: origin.y - 60, width: size.width + 120, height: size.height + 120))] }
        panel.pointer = { [origin] in origin }
        panel.openSettings = { [weak self] in self?.openSettings(.general) }
    }

    func open(_ appearance: NSAppearance.Name) throws -> SearchWindow {
        panel.show(search: story.search, state: state) { _ in true }
        return try prepare(appearance)
    }

    func prepare(_ appearance: NSAppearance.Name) throws -> SearchWindow {
        let window = try #require(panel.window)
        window.appearance = NSAppearance(named: appearance)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary]
        window.level = Quiet.level
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        window.orderFront(nil)
        return window
    }

    func openSettings(_ section: SettingsSection) {
        let page = settings ?? SettingsModel(
            login: LoginItem(service: FakeLoginItemService()),
            check: { PermissionReport(accessibility: .granted, screenRecording: .granted, microphone: .notAsked) },
            dataDirectory: story.context.dataDirectory,
            storage: { StorageSnapshot(database: 412_000_000, video: 9_800_000_000, audio: 1_300_000_000, available: 212_000_000_000) },
            usage: { "Claude asked 4 times today, about 1.2k tokens" },
            handle: { [weak self] action in self?.act(action) })
        settings = page
        page.hotKeys = ["Pause control+option+command+R", "Call mode off", "Search option+F", "Context control+option+command+K", "Pin off", "Replay option+command+R"]
        page.present(section, state: state)
        page.refresh()
        panel.show(search: story.search, state: state, settings: page) { _ in true }
        panel.window?.level = Quiet.level
    }

    func act(_ action: MenuAction) {
        if case .setAppHide(let app, let duration) = action {
            let current = settings?.hiddenApps.first { $0.bundleID == app.bundleID }
            try? ConfigFile.setAppHide(app.bundleID, duration: duration, dataDirectory: story.context.dataDirectory, replacing: current)
            settings?.refresh()
        }
    }

    func close() { panel.dismiss(); story.fixture.clean() }
}

@MainActor
func filmKey(_ window: NSWindow, _ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    if !flags.isEmpty, window.performKeyEquivalent(with: event) { return }
    window.sendEvent(event)
}

@MainActor
func filmClick(_ window: NSWindow, _ point: NSPoint) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }
}

@MainActor
@Suite(.serialized)
struct DesignFilm {
    private func wants(_ part: String) -> Bool { filmParts.isEmpty || filmParts.contains(part) }

    private func out(_ name: String) throws -> URL {
        URL(fileURLWithPath: try #require(filmOut)).appendingPathComponent(name)
    }

    @Test(.enabled(if: filmOut != nil), .timeLimit(.minutes(20)))
    func settingsStills() async throws {
        guard wants("settings") else { return }
        Quiet.start()
        for look in [NSAppearance.Name.darkAqua, .aqua] {
            let tag = look == .aqua ? "light" : "dark"
            let set = Set1(try Story())
            defer { set.close() }
            set.openSettings(.general)
            let window = try set.prepare(look)
            let camera = try Camera(window, folder: try out("stills"))
            defer { camera.close() }
            try await camera.settle(600)
            for section in SettingsSection.allCases {
                set.settings?.section = section
                set.settings?.refresh()
                try await camera.still("settings-\(section.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))-\(tag)")
            }
            set.act(.setAppHide(FrontApp(name: "Mail", bundleID: "com.apple.mail"), .always))
            set.act(.setAppHide(FrontApp(name: "Notes", bundleID: "com.apple.Notes"), .oneHour))
            set.settings?.section = .hiddenApps
            set.settings?.refresh()
            try await camera.still("settings-hidden-apps-filled-\(tag)")
        }
    }

    @Test(.enabled(if: filmOut != nil), .timeLimit(.minutes(20)))
    func searchStills() async throws {
        guard wants("search") else { return }
        Quiet.start()
        for look in [NSAppearance.Name.darkAqua, .aqua] {
            let tag = look == .aqua ? "light" : "dark"
            let story = try Story()
            try await story.fill()
            let set = Set1(story)
            defer { set.close() }
            let window = try set.open(look)
            let camera = try Camera(window, folder: try out("stills"))
            defer { camera.close() }
            try await camera.settle(2500)
            try await camera.still("search-latest-\(tag)")
            let model = try #require(set.panel.model)
            model.request.query = "mulberry"
            try await camera.settle(2500)
            try await camera.still("search-results-\(tag)")
            model.request.query = "zebra"
            try await camera.settle(900)
            try await camera.still("search-none-\(tag)")
            model.request.query = "mulberry"
            try await camera.settle(900)
            try filmKey(window, "\r", 36)
            try await camera.settle(1500)
            try await camera.still("moment-\(tag)")
            try filmKey(window, "r", 15, .command)
            try await camera.settle(1500)
            try await camera.still("timeline-\(tag)")
        }
    }

    private func node(_ id: String, in window: NSWindow) -> (any NSAccessibilityProtocol)? {
        func walk(_ element: Any, _ depth: Int) -> (any NSAccessibilityProtocol)? {
            guard depth < 40, let node = element as? any NSAccessibilityProtocol else { return nil }
            if node.accessibilityIdentifier() == id || node.accessibilityLabel() == id { return node }
            for child in node.accessibilityChildren() ?? [] {
                if let found = walk(child, depth + 1) { return found }
            }
            return nil
        }
        return window.contentView.flatMap { walk($0, 0) }
    }

    private func point(_ node: any NSAccessibilityProtocol, in window: NSWindow) -> NSPoint {
        let frame = node.accessibilityFrame()
        return NSPoint(x: frame.midX - window.frame.minX, y: frame.midY - window.frame.minY)
    }

    private func press(_ id: String, _ camera: Camera) async throws {
        let node = try #require(node(id, in: camera.window), "\(id)")
        camera.mark("point", point(node, in: camera.window))
        try await camera.roll(0.7)
        camera.mark("click", point(node, in: camera.window))
        _ = node.accessibilityPerformPress()
    }

    private func ax() {
        _ = NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
    }

    @Test(.enabled(if: filmOut != nil), .timeLimit(.minutes(20)))
    func searchFilm() async throws {
        guard wants("film") else { return }
        Quiet.start()
        ax()
        let after = ProcessInfo.processInfo.environment["RECALL_FILM_AFTER"] == "1"
        let story = try Story()
        try await story.fill()
        let set = Set1(story)
        defer { set.close() }
        let window = try set.open(.aqua)
        let camera = try Camera(window, folder: try out("clips"))
        defer { camera.close() }
        try await camera.settle(3000)
        let model = try #require(set.panel.model)

        camera.clip("find")
        try await camera.roll(0.6)
        for letter in "mulberry" {
            camera.mark("type:\(letter)")
            model.request.query.append(letter)
            try await camera.roll(0.13)
        }
        try await camera.roll(2.4)
        try camera.cut()

        camera.clip("timeline")
        try await camera.roll(0.5)
        if after {
            camera.mark("key:⌘R")
            try filmKey(window, "r", 15, .command)
        } else {
            camera.mark("key:⌘↩")
            try filmKey(window, "\r", 36, .command)
            try await camera.roll(0.8)
            try await press("recall.search.selection.timeline", camera)
        }
        try await camera.roll(2.6)
        camera.mark("key:esc")
        try filmKey(window, "\u{1b}", 53)
        try await camera.roll(0.4)
        if !after { try filmKey(window, "\u{1b}", 53) }
        try camera.cut()

        try await camera.settle(500)
        camera.clip("copy")
        try await camera.roll(0.5)
        if after {
            camera.mark("key:⌘C")
            try filmKey(window, "c", 8, .command)
            try await camera.roll(1.8)
        } else {
            camera.mark("key:↩")
            try filmKey(window, "\r", 36)
            try await camera.roll(1.6)
        }
        try camera.cut()

        try await camera.settle(500)
        camera.clip("open")
        if model.detail == nil {
            try await camera.roll(0.4)
            camera.mark("key:↩")
            try filmKey(window, "\r", 36)
        }
        try await camera.roll(1.6)
        for _ in 0..<2 {
            camera.mark("key:↓")
            try filmKey(window, "", 125)
            try await camera.roll(1.1)
        }
        try camera.cut()
    }

    @Test(.enabled(if: filmOut != nil), .timeLimit(.minutes(10)))
    func otherStills() async throws {
        guard wants("other") else { return }
        Quiet.start()
        for look in [NSAppearance.Name.darkAqua, .aqua] {
            let tag = look == .aqua ? "light" : "dark"
            NSApplication.shared.appearance = NSAppearance(named: look)
            let story = try Story()
            try story.say(1, 4, .mic, "Speaker 1", "Did either of them get through the soak test?")
            try story.say(6, 5, .system, "Speaker 2", "The ninety gram mulberry did. Ten minutes under the hose and it held.")
            try story.say(12, 3, .system, "Speaker 2", "The seventy split along the seam.")
            try story.say(16, 4, .mic, "Speaker 1", "Agreed, then we order the ninety for all two hundred lanterns.")
            try story.say(22, 3, .system, "Speaker 2", "I'll ask about the price before five.")
            try story.say(28, 3, .system, "Speaker 3", "Who is bringing the hose on Saturday?")
            defer { story.fixture.clean() }
            for (name, start) in [("notes", 0.0), ("notes-empty", -500.0)] {
                let notes = MeetingNotesWindow()
                notes.show(context: story.context, start: story.day.addingTimeInterval(start), end: story.day.addingTimeInterval(start + 120), app: .webex, canAccess: { true })
                let window = try #require(NSApp.windows.first { $0.title == "Recall meeting notes" && $0.isVisible })
                let camera = try Camera(window, folder: try out("stills"))
                try await camera.settle(1200)
                try await camera.still("\(name)-\(tag)")
                camera.close()
                notes.close()
            }
            let model = OnboardingModel(
                loginItem: LoginItem(service: FakeLoginItemService()),
                check: { PermissionReport(accessibility: .granted, screenRecording: .denied, microphone: .notAsked) },
                ask: { _ in }, openSettings: { _ in })
            let view = OnboardingView(model: model, claudeCommand: "claude mcp add recall", runConnect: { false }, onSkip: {}, onFinish: {})
            for (name, root) in [
                ("first-run", AnyView(view)),
                ("first-run-done", AnyView(OnboardingDoneView(shortcut: "⌥F", latestSeen: { "Notes" }, onAction: { _ in }, onDone: {}))),
            ] {
                let window = NSWindow(contentViewController: NSHostingController(rootView: root))
                window.title = "Welcome to Recall"
                window.styleMask = [.titled, .closable]
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: look)
                window.setFrameOrigin(NSPoint(x: 200, y: 160))
                window.makeKeyAndOrderFront(nil)
                let camera = try Camera(window, folder: try out("stills"))
                try await camera.settle(900)
                try await camera.still("\(name)-\(tag)")
                camera.close()
                window.close()
            }
        }
        NSApplication.shared.appearance = nil
    }

    @Test(.enabled(if: filmOut != nil))
    func menuItems() throws {
        guard wants("menu") else { return }
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.lastScreenText = Date().addingTimeInterval(-4)
        state.searchHotKey = HotKeySettings().searchCombo
        state.pauseHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+R")
        state.replayHotKey = HotKeyCombo(parsing: "opt+cmd+R")
        state.frontApp = FrontApp(name: "Mail", bundleID: "com.apple.mail")
        FilmMenu.noConnections(&state)
        let renderer = StatusMenuRenderer { _ in }
        let menu = NSMenu()
        renderer.populate(menu, state: state)
        func dump(_ menu: NSMenu) -> [[String: Any]] {
            menu.items.map { item in
                var row: [String: Any] = ["title": item.title, "separator": item.isSeparatorItem, "enabled": item.isEnabled, "header": item.isSectionHeader]
                if let name = item.image?.accessibilityDescription ?? item.image?.name() { row["image"] = name }
                if !item.keyEquivalent.isEmpty {
                    var keys = ""
                    let flags = item.keyEquivalentModifierMask
                    if flags.contains(.control) { keys += "⌃" }
                    if flags.contains(.option) { keys += "⌥" }
                    if flags.contains(.shift) { keys += "⇧" }
                    if flags.contains(.command) { keys += "⌘" }
                    row["key"] = keys + item.keyEquivalent.uppercased()
                }
                if let submenu = item.submenu { row["items"] = dump(submenu) }
                return row
            }
        }
        let folder = try out("stills")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: dump(menu), options: .prettyPrinted).write(to: folder.appendingPathComponent("menu.json"))
    }
}

@MainActor
private final class FilmRoute: RemoteRouting {
    var host: String?
    func start(port: UInt16, changed: @escaping @MainActor (String) -> Void) {
        host = "desk.example.ts.net"
        changed("https://desk.example.ts.net:8443/mcp")
    }
    func stop() async -> Bool { host = nil; return true }
}

@MainActor
private final class FilmKeys {
    var values: [UUID: Data] = [:]
    var store: RemoteAuthorizationStore {
        RemoteAuthorizationStore(
            read: { self.values[$0] },
            add: { id, data in self.values[id] = data; return true },
            remove: { self.values[$0] = nil })
    }
}

extension DesignFilm {
    private func remote(_ story: Story, board: NSPasteboard) async throws -> RemoteAccess {
        let context = story.context
        let route = FilmRoute()
        let keys = FilmKeys()
        let access = RemoteAccess(
            directory: context.dataDirectory, makeRoute: { _ in route },
            proposedHost: { "desk.example.ts.net" }, keys: keys.store,
            clipboard: RemoteClipboard(pasteboard: { board }))
        access.update(suspended: false, images: false)
        access.configure(
            queries: { RecallQueries(database: context.database, searcher: ServiceSearch(database: context.database, engine: nil), control: RecordingControl(dataDirectory: context.dataDirectory), dataDirectory: context.dataDirectory) },
            available: { true })
        await access.checkRoute()?.value
        return access
    }

    @Test(.enabled(if: filmOut != nil), .timeLimit(.minutes(10)))
    func remoteFilm() async throws {
        guard filmParts.contains("remote") else { return }
        Quiet.start()
        for look in [NSAppearance.Name.darkAqua, .aqua] {
            let tag = look == .aqua ? "light" : "dark"
            for live in [false, true] {
                let story = try Story()
                let set = Set1(story)
                defer { set.close() }
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                let access = try await remote(story, board: board)
                if live {
                    access.pair(images: false, full: false)
                    for _ in 0..<200 where !access.ready { try await Task.sleep(for: .milliseconds(20)) }
                    try #require(access.ready)
                }
                set.openSettings(.aiApps)
                var window: NSWindow = try set.prepare(look)
                var camera = try Camera(window, folder: try out("remote"))
                let name = live ? "live" : "setup"
                try await camera.settle(700)
                try await camera.still("1-\(name)-ai-apps-\(tag)")
                #if FILM_AFTER
                set.settings?.remote = access
                set.settings?.openRemote()
                window.level = Quiet.level
                await access.checkRoute()?.value
                try await camera.settle(700)
                try await camera.still("2-\(name)-page-\(tag)")
                set.settings?.closePage()
                window.level = Quiet.level
                try await camera.settle(500)
                try await camera.still("3-\(name)-back-\(tag)")
                camera.close()
                #else
                camera.close()
                let page = access.makePanel()
                page.appearance = NSAppearance(named: look)
                page.setFrameOrigin(NSPoint(x: 240, y: 160))
                page.makeKeyAndOrderFront(nil)
                set.panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
                #expect(set.panel.window == nil)
                window = page
                await access.checkRoute()?.value
                camera = try Camera(window, folder: try out("remote"))
                try await camera.settle(700)
                try await camera.still("2-\(name)-page-\(tag)")
                camera.close()
                page.close()
                #expect(!NSApp.windows.contains { $0.isVisible && $0.level == Quiet.level })
                #endif
                if live { access.stop(); for _ in 0..<200 where access.stopping { try await Task.sleep(for: .milliseconds(20)) } }
            }
        }
    }
}

struct FilmCard: Codable {
    var file: String
    var label: String
    var title: String
    var lines: [String]
    var full: Bool?
}

struct FilmCardView: View {
    let card: FilmCard

    var body: some View {
        ZStack(alignment: .topLeading) {
            FilmWallpaper().environment(\.colorScheme, .dark)
            VStack(alignment: .leading, spacing: 30) {
                if !card.label.isEmpty {
                    Text(card.label).font(.system(size: 44, weight: .bold))
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .background(card.label == "AFTER" ? Color.green.opacity(0.85) : Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(card.label == "AFTER" ? .black : .white)
                }
                Text(card.title).font(.system(size: card.full == true ? 88 : 50, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(card.lines, id: \.self) {
                    Text($0).font(.system(size: card.full == true ? 46 : 37)).foregroundStyle(.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.white)
            .frame(width: card.full == true ? 1500 : 390, alignment: .leading)
            .padding(.leading, card.full == true ? 180 : 32)
            .padding(.top, card.full == true ? 320 : 70)
        }
        .frame(width: 1920, height: 1080)
        .clipped()
    }
}

extension DesignFilm {
    @Test(.enabled(if: filmOut != nil))
    func cards() throws {
        guard filmParts.contains("cards") else { return }
        let source = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECALL_FILM_CARDS"]))
        let folder = try out("cards")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for card in try JSONDecoder().decode([FilmCard].self, from: Data(contentsOf: source)) {
            let renderer = ImageRenderer(content: FilmCardView(card: card))
            renderer.scale = 1
            try Camera.write(try #require(renderer.cgImage), to: folder.appendingPathComponent(card.file + ".png"))
        }
        let pointer = ImageRenderer(content: Image(systemName: "cursorarrow").font(.system(size: 44)).foregroundStyle(.white).shadow(color: .black, radius: 3).padding(6))
        try Camera.write(try #require(pointer.cgImage), to: folder.appendingPathComponent("pointer.png"))
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    private func scroll(_ camera: Camera, by distance: CGFloat, over seconds: Double) async throws {
        let views = views(NSScrollView.self, in: camera.window.contentView)
        let target = try #require(views.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        let start = target.contentView.bounds.origin
        let limit = max(0, (target.documentView?.frame.height ?? 0) - target.contentView.bounds.height)
        let began = ContinuousClock.now
        var share = 0.0
        while share < 1 {
            let c = (ContinuousClock.now - began).components
            share = min(1, (Double(c.seconds) + Double(c.attoseconds) / 1e18) / seconds)
            let eased = share * share * (3 - 2 * share)
            target.contentView.scroll(to: NSPoint(x: start.x, y: min(limit, start.y + distance * eased)))
            target.reflectScrolledClipView(target.contentView)
            try await camera.roll(0.02)
        }
    }

    private func drag(_ window: NSWindow, _ type: NSEvent.EventType, _ point: NSPoint) throws {
        window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }

    @Test(.enabled(if: filmOut != nil), .timeLimit(.minutes(20)))
    func hero() async throws {
        guard filmParts.contains("hero") else { return }
        Quiet.start()
        let story = try Story()
        try await story.fill()
        let set = Set1(story)
        defer { set.close() }
        let window = try set.open(.darkAqua)
        let camera = try Camera(window, folder: try out("clips"))
        defer { camera.close() }
        try await camera.settle(3000)
        let model = try #require(set.panel.model)

        camera.clip("results")
        try await camera.roll(0.4)
        for letter in "mulberry" {
            model.request.query.append(letter)
            try await camera.roll(0.1)
        }
        try await camera.roll(2.6)
        try camera.cut()

        let index = model.items.firstIndex { if case .screen(let moment) = $0.source { moment.appName == "Safari" } else { false } } ?? 0
        camera.clip("captured")
        model.selection = index
        model.open()
        try await camera.settle(1800)
        try await camera.roll(0.8)
        camera.mark("key:↩")
        try filmKey(window, "\r", 36)
        try await camera.roll(3.2)
        try camera.cut()
        try filmKey(window, "\u{1b}", 53)
        try await camera.settle(400)

        let items = try await RecentReplayWindow.items(
            in: RecentReplayWindow(start: story.day.addingTimeInterval(-45), end: story.day.addingTimeInterval(50)),
            context: story.context)
        model.showTimeline(items.sorted { $0.time < $1.time })
        try await camera.settle(2200)
        camera.clip("scrub")
        try await camera.roll(0.8)
        func find(_ view: NSView?) -> NSView? {
            guard let view else { return nil }
            if view is TimelineZoomSurface.Surface { return view }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        let surface = try #require(find(window.contentView))
        let box = surface.convert(surface.bounds, to: nil)
        func at(_ share: Double) -> NSPoint { NSPoint(x: box.minX + box.width * share, y: box.midY) }
        let after = ProcessInfo.processInfo.environment["RECALL_FILM_AFTER"] == "1"
        camera.mark("point", at(0.05))
        if after {
            for share in stride(from: 0.05, through: 0.45, by: 0.05) {
                camera.mark("point", at(share))
                surface.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: at(share), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
                try await camera.roll(0.12)
            }
            try await camera.roll(0.5)
        }
        try drag(window, .leftMouseDown, at(0.05))
        for share in stride(from: 0.05, through: 0.95, by: 0.03) {
            camera.mark("point", at(share))
            try drag(window, .leftMouseDragged, at(share))
            try await camera.roll(0.1)
        }
        try drag(window, .leftMouseUp, at(0.95))
        try await camera.roll(1.0)
        try camera.cut()
        try filmKey(window, "\u{1b}", 53)
        try await camera.settle(400)

        set.openSettings(.general)
        window.level = Quiet.level
        try await camera.settle(700)
        camera.clip("settings")
        try await camera.roll(2.0)
        set.settings?.section = .recording
        set.settings?.refresh()
        try await camera.roll(1.8)
        set.act(.setAppHide(FrontApp(name: "Mail", bundleID: "com.apple.mail"), .always))
        set.settings?.section = .hiddenApps
        set.settings?.refresh()
        try await camera.roll(1.8)
        try camera.cut()
    }
}

enum FilmMenu {
    static func noConnections(_ state: inout MenuState) {
        #if true
        state.openConnections = 0
        #endif
    }
}
