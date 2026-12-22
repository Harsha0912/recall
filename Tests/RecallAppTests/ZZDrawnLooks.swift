import AppKit
import CoreImage
import RecallCore
import RecallKit
import RecallStorage
import Testing
import Vision

@testable import RecallApp
@testable import RecallScreen

private func words(_ image: CGImage) -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        .flatMap { $0.split(separator: " ").map(String.init) }
}

private func image(_ buffer: CVPixelBuffer) -> CGImage? {
    let made = CIImage(cvPixelBuffer: buffer)
    return CIContext().createCGImage(made, from: made.extent)
}

private func difference(_ a: CGImage, _ b: CGImage) -> Double {
    func small(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 200 * 150 * 4)
        let context = CGContext(
            data: &bytes, width: 200, height: 150, bitsPerComponent: 8, bytesPerRow: 800,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .high
        context?.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 150))
        return bytes
    }
    let (x, y) = (small(a), small(b))
    return zip(x, y).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.count) / 255
}

@MainActor
private func others(_ name: String, _ window: NSWindow) {
    let id = window.windowNumber
    let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
    print("OWN \(name) key=\(window.isKeyWindow) active=\(NSApp.isActive) responder=\(responder)")
    for other in NSApp.windows where other.isVisible && other !== window {
        let kind = String(describing: type(of: other))
        print(
            "OWN \(name) window \(kind) level=\(other.level.rawValue) frame=\(other.frame) child=\(other.parent === window) alpha=\(other.alphaValue)"
        )
    }
    let rows =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        ?? []
    for row in rows
    where row[kCGWindowOwnerPID as String] as? Int32 == ProcessInfo.processInfo.processIdentifier {
        let number = row[kCGWindowNumber as String] as? Int ?? 0
        print(
            "OWN \(name) listed shown=\(number == id) layer=\(row[kCGWindowLayer as String] ?? "") bounds=\(row[kCGWindowBounds as String] ?? "")"
        )
    }
}

@MainActor
private func compare(_ name: String, _ window: NSWindow) async throws {
    try await Task.sleep(for: .milliseconds(900))
    others(name, window)
    let id = UInt32(window.windowNumber)
    var took: [Double] = []
    for _ in 0..<12 {
        let start = ContinuousClock.now
        _ = OwnWindowDrawing.image(of: window, showsCursor: false)
        took.append((ContinuousClock.now - start) / .milliseconds(1))
        try await Task.sleep(for: .milliseconds(60))
    }
    let begun = ContinuousClock.now
    let drawn = await OwnWindowDrawing.drawn(showsCursor: false)(id, { true })
        .flatMap { image($0.pixelBuffer) }
    let whole = (ContinuousClock.now - begun) / .milliseconds(1)
    let real = await OwnWindowDrawing.captured(showsCursor: false)(id, { true })
        .flatMap { image($0.pixelBuffer) }
    took.sort()
    guard let drawn else {
        print("LOOK \(name) NOT DRAWN")
        return
    }
    let seen = words(drawn)
    let wanted = real.map(words) ?? []
    let missing = Set(wanted).subtracting(seen)
    let share = wanted.isEmpty ? -1 : 1 - Double(missing.count) / Double(Set(wanted).count)
    print(
        "LOOK \(name) size=\(drawn.width)x\(drawn.height) main ms first=\(Int(took.first ?? 0)) median=\(Int(took[6])) max=\(Int(took.last ?? 0)) whole=\(Int(whole)) realCaptured=\(real != nil) words drawn=\(seen.count) real=\(wanted.count) found=\(String(format: "%.2f", share)) difference=\(real.map { String(format: "%.3f", difference(drawn, $0)) } ?? "-") missing=\(missing.sorted().prefix(12).joined(separator: "|"))"
    )
    guard let folder = ProcessInfo.processInfo.environment["PICTURE_OUT"] else { return }
    for (kind, picture) in [("drawn", drawn), ("real", real)] {
        guard let picture else { continue }
        let file = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(kind).jpg")
        let scale = min(1, 720 / Double(picture.width))
        let small = CIImage(cgImage: picture)
            .applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": scale])
        guard let shrunk = CIContext().createCGImage(small, from: small.extent),
            let data = NSBitmapImageRep(cgImage: shrunk).representation(
                using: .jpeg, properties: [.compressionFactor: 0.4])
        else { continue }
        try data.write(to: file)
    }
}

@MainActor
private func checks(_ name: String, _ model: SearchPanelModel, _ context: CaptureContext) throws {
    guard let view = OwnWindowScene.view(of: model, windowID: 9) else {
        print("LOOK check \(name) NO VIEW")
        return
    }
    var took: [Double] = []
    for _ in 0..<12 {
        let start = ContinuousClock.now
        _ = try OwnWindowReview(context: context).allows(view, now: Date())
        took.append((ContinuousClock.now - start) / .milliseconds(1))
    }
    took.sort()
    print(
        "LOOK check \(name) items=\(view.moments.count) frames=\(view.frames.count) median=\(took[6]) max=\(took[11]) ms"
    )
}

@MainActor
@Test func drawnLooks() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.activate(ignoringOtherApps: true)
    print("ACCESS \(CGPreflightScreenCaptureAccess())")
    for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let look = dark ? "dark" : "light"
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        for index in 0..<24 {
            _ = try fixture.moment(
                Double(index) * 60 + 18, updated: Double(index) * 60 + 30,
                app: ["Notes", "Mail", "Safari"][index % 3],
                text: "Planning note \(index): budget review with the ledger and the agenda")
        }
        _ = try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
        _ = try await fixture.movie(80.5, first: 0xFF00_FF00, second: 0xFF00_00FF)
        let panel = SearchPanelController()
        var state = MenuState()
        state.isDatabaseOpen = true
        panel.show(search: fixture.panel.search, state: state) { _ in true }
        let window = try #require(panel.window)
        let model = try #require(panel.model)
        for _ in 0..<100 where model.items.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("LOOK items \(model.items.count)")
        try await compare("latest-\(look)", window)
        model.request.query = "planning"
        for _ in 0..<100 where model.loading {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await compare("results-\(look)", window)
        try checks("results", model, fixture.context)
        if let index = model.items.firstIndex(where: {
            $0.time < fixture.start.addingTimeInterval(40)
        }) {
            model.selection = index
        }
        model.open()
        try await Task.sleep(for: .seconds(2))
        try await compare("opened-\(look)", window)
        try checks("opened", model, fixture.context)
        model.back()
        model.openTimeline()
        try await Task.sleep(for: .seconds(2))
        try await compare("timeline-\(look)", window)
        panel.dismiss()

        let settings = SettingsModel(
            dataDirectory: fixture.context.dataDirectory, usage: { nil }, handle: { _ in })
        let other = SearchPanelController()
        settings.present(.recording, state: MenuState())
        other.show(search: nil, state: MenuState(), settings: settings) { _ in true }
        try await compare("settings-\(look)", try #require(other.window))
        other.dismiss()
    }
}
