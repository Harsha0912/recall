#!/bin/bash
WORK=$(mktemp -d)
cat > "$WORK/window-text.swift" <<'SOURCE'
import AppKit
import ApplicationServices

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var found: CFTypeRef?
    let answer = AXUIElementCopyAttributeValue(element, name as CFString, &found)
    return answer == .success ? found : nil
}

func text(_ element: AXUIElement, _ name: String) -> String? {
    guard let found = value(element, name) as? String, !found.isEmpty else { return nil }
    let line = found.replacingOccurrences(of: "\n", with: " | ")
    return line.count > 160 ? String(line.prefix(160)) + " …" : line
}

func walk(_ element: AXUIElement, depth: Int) {
    let role = text(element, kAXRoleAttribute) ?? "no role"
    let parts = [
        ("title", kAXTitleAttribute), ("value", kAXValueAttribute),
        ("description", kAXDescriptionAttribute),
    ].compactMap { name, attribute in text(element, attribute).map { "\(name)=\"\($0)\"" } }
    print(String(repeating: "  ", count: depth) + ([role] + parts).joined(separator: " "))
    guard depth < 12, let children = value(element, kAXChildrenAttribute) as? [AXUIElement] else {
        return
    }
    for child in children.prefix(60) { walk(child, depth: depth + 1) }
}

print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
guard AXIsProcessTrusted() else {
    print("NO PERMISSION for Accessibility")
    exit(2)
}
let id = CommandLine.arguments.dropFirst().first ?? "com.apple.Terminal"
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else {
    print("\(id) isn't running")
    exit(3)
}
let element = AXUIElementCreateApplication(app.processIdentifier)
let windows = value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
print("\(windows.count) windows")
for window in windows { walk(window, depth: 0) }
exit(windows.isEmpty ? 4 : 0)
SOURCE
swiftc "$WORK/window-text.swift" -o "$WORK/window-text" || exit 1
cat > "$WORK/sample.command" <<'SAMPLE'
#!/bin/bash
printf '\033]0;sample title\007'
clear
for n in $(seq 1 15); do echo "sample line $n"; done
sleep 60
SAMPLE
chmod +x "$WORK/sample.command"
open -a Terminal "$WORK/sample.command"
sleep 8
"$WORK/window-text" com.apple.Terminal
CODE=$?
echo "RESULT $CODE"
echo "CHECKS: 1 ran, $((CODE != 0)) failed"
exit $CODE
