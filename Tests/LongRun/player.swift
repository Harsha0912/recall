import AVFoundation
import AppKit

final class Player: NSObject, NSApplicationDelegate {
    let folder = URL(fileURLWithPath: Bundle.main.bundlePath).deletingLastPathComponent()
    var window: NSWindow?
    var player: AVAudioPlayer?
    var last = ""

    func note(_ text: String) {
        let url = folder.appendingPathComponent("player.log")
        let line = Data("\(Date().timeIntervalSince1970) \(text)\n".utf8)
        guard let file = FileHandle(forWritingAtPath: url.path) else { return try! line.write(to: url) }
        file.seekToEndOfFile()
        file.write(line)
        try? file.close()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Voice"
        window.makeKeyAndOrderFront(nil)
        self.window = window
        note("ready")
        let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(timer, forMode: .common)
    }

    func look() {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("play"), encoding: .utf8), text != last else { return }
        last = text
        let parts = text.split(separator: " ")
        player?.stop()
        guard parts.count == 2, parts[1] != "stop" else { return note("stopped \(text)") }
        player = try? AVAudioPlayer(contentsOf: folder.appendingPathComponent(String(parts[1])))
        note("started \(text) \(player?.play() ?? false)")
    }
}

let app = NSApplication.shared
let player = Player()
app.delegate = player
app.setActivationPolicy(.regular)
app.run()
