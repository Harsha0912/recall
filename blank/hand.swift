import AppKit
let a = CommandLine.arguments
let at = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(200_000)
if a[1] == "scroll" { for _ in 0..<5 { CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -20, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); usleep(40_000) } }
