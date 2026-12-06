import AppKit
import ApplicationServices
import Foundation

enum AccessibilityBench {
    static func run() {
        print("== Accessibility IPC (Finder, attribute reads only, nothing printed)")
        guard AXIsProcessTrusted() else {
            print("  skipped: this process is not trusted for Accessibility")
            return
        }
        guard
            let finder = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.finder"
            ).first
        else {
            print("  skipped: Finder is not running")
            return
        }
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        report(
            measure("AXUIElementCopyAttributeValue(role), app element", calls: 500) {
                var value: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &value)
            },
            every: nil
        )
        var windowsValue: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsValue)
        guard let windows = windowsValue as? [AXUIElement], let window = windows.first else {
            print("  no Finder window to walk")
            return
        }
        var elements: [AXUIElement] = [window]
        var next = 0
        while next < elements.count && elements.count < 400 {
            var children: CFTypeRef?
            AXUIElementCopyAttributeValue(
                elements[next],
                kAXChildrenAttribute as CFString,
                &children
            )
            elements.append(contentsOf: (children as? [AXUIElement]) ?? [])
            next += 1
        }
        let names = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute,
            kAXDescriptionAttribute, kAXChildrenAttribute,
        ].map { $0 as CFString }
        let single = measure("one attribute per call, \(elements.count) elements x 6", calls: 3) {
            for element in elements {
                for name in names {
                    var value: CFTypeRef?
                    _ = AXUIElementCopyAttributeValue(element, name, &value)
                }
            }
        }
        report(single, every: nil)
        print(
            String(
                format: "  = %.1f us cpu, %.1f us wall per attribute read",
                single.cpuMilliseconds * 1_000 / Double(elements.count * names.count),
                single.wallMilliseconds * 1_000 / Double(elements.count * names.count)
            )
        )
        let batched = measure("six attributes in one call, \(elements.count) elements", calls: 3) {
            for element in elements {
                var values: CFArray?
                _ = AXUIElementCopyMultipleAttributeValues(
                    element,
                    names as CFArray,
                    AXCopyMultipleAttributeOptions(),
                    &values
                )
            }
        }
        report(batched, every: nil)
        print(
            String(
                format: "  = %.1f us cpu, %.1f us wall per element",
                batched.cpuMilliseconds * 1_000 / Double(elements.count),
                batched.wallMilliseconds * 1_000 / Double(elements.count)
            )
        )
    }
}
