import AppKit
let id = CGMainDisplayID(), now = CGDisplayCopyDisplayMode(id)
print("SCREEN before \(now?.width ?? 0)x\(now?.height ?? 0)")
let all = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
if (now?.width ?? 0) < 1280 || (now?.height ?? 0) < 800, let mode = all.filter({ $0.width >= 1280 && $0.height >= 800 }).min(by: { $0.width * $0.height < $1.width * $1.height }) {
    var change: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&change)
    CGConfigureDisplayWithDisplayMode(change, id, mode, nil)
    print("SCREEN change answered \(CGCompleteDisplayConfiguration(change, .permanently).rawValue)")
}
RunLoop.main.run(until: Date().addingTimeInterval(3))
let after = CGDisplayCopyDisplayMode(id)
print("SCREEN after \(after?.width ?? 0)x\(after?.height ?? 0) of \(Set(all.map { "\($0.width)x\($0.height)" }).sorted())")
print("ACCESS trusted \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess()) post \(CGPreflightPostEventAccess())")
