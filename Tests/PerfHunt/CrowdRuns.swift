import AppKit
import Foundation
import ObjectiveC
import RecallCore
import ScreenCaptureKit

@testable import RecallScreen

enum CrowdRuns {
    static func shape() async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("shape NOT ALLOWED") }
        let content = try await SCShareableContent.everything()
        let shown = content.windows.filter(\.isOnScreen).count
        let displays = content.displays.map { display in
            let mode = CGDisplayCopyDisplayMode(display.displayID)
            return "\(display.width)x\(display.height)@\(mode?.pixelWidth ?? 0)x\(mode?.pixelHeight ?? 0)"
        }
        say(
            "shape windows \(content.windows.count) shown \(shown) apps \(content.applications.count) "
                + "processes \(try ProcessTimes.read().count) displays \(displays.joined(separator: " "))"
        )
    }

    @MainActor
    static func idle() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.run()
    }

    static func crowd(_ count: Int) throws {
        var children: [Process] = []
        for _ in 0..<count {
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            child.arguments = ["idleapp"]
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            try child.run()
            children.append(child)
            usleep(30_000)
        }
        say("crowd started \(children.count)")
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        nonisolated(unsafe) let running = children
        source.setEventHandler {
            for child in running { child.terminate() }
            exit(0)
        }
        source.resume()
        while true { sleep(60) }
    }

    @MainActor
    static func display(width: UInt32, height: UInt32, doubled: Bool) {
        _ = NSApplication.shared
        func made(_ name: String) -> NSObject? { (NSClassFromString(name) as? NSObject.Type)?.init() }
        guard let descriptor = made("CGVirtualDisplayDescriptor"),
            let settings = made("CGVirtualDisplaySettings"),
            let modeClass = NSClassFromString("CGVirtualDisplayMode"),
            let displayClass = NSClassFromString("CGVirtualDisplay")
        else { return say("display NOT AVAILABLE") }
        let scale: UInt32 = doubled ? 2 : 1
        descriptor.setValue(DispatchQueue.main, forKey: "queue")
        descriptor.setValue("Generated", forKey: "name")
        descriptor.setValue(width * scale, forKey: "maxPixelsWide")
        descriptor.setValue(height * scale, forKey: "maxPixelsHigh")
        descriptor.setValue(NSValue(size: NSSize(width: 300, height: 194)), forKey: "sizeInMillimeters")
        descriptor.setValue(UInt32(0x1234), forKey: "productID")
        descriptor.setValue(UInt32(0x3456), forKey: "vendorID")
        descriptor.setValue(UInt32(1), forKey: "serialNum")
        let allocate = NSSelectorFromString("alloc")
        let initMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
        let initDisplay = NSSelectorFromString("initWithDescriptor:")
        let apply = NSSelectorFromString("applySettings:")
        typealias MakeMode = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>?
        typealias MakeDisplay = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<AnyObject>?
        typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        guard let modeMethod = class_getInstanceMethod(modeClass, initMode),
            let displayMethod = class_getInstanceMethod(displayClass, initDisplay),
            let applyMethod = class_getInstanceMethod(displayClass, apply),
            let blankMode = (modeClass as AnyObject).perform(allocate)?.takeUnretainedValue(),
            let blankDisplay = (displayClass as AnyObject).perform(allocate)?.takeUnretainedValue()
        else { return say("display NOT AVAILABLE") }
        let makeMode = unsafeBitCast(method_getImplementation(modeMethod), to: MakeMode.self)
        let makeDisplay = unsafeBitCast(method_getImplementation(displayMethod), to: MakeDisplay.self)
        let applySettings = unsafeBitCast(method_getImplementation(applyMethod), to: Apply.self)
        guard let mode = makeMode(blankMode, initMode, width, height, 60)?.takeUnretainedValue(),
            let display = makeDisplay(blankDisplay, initDisplay, descriptor)?.takeUnretainedValue()
        else { return say("display NOT MADE") }
        settings.setValue(doubled ? UInt32(1) : UInt32(0), forKey: "hiDPI")
        settings.setValue([mode], forKey: "modes")
        let applied = applySettings(display, apply, settings)
        say("display asked \(width)x\(height) doubled \(doubled) applied \(applied)")
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.run()
        withExtendedLifetime((display, mode)) {}
    }
}
