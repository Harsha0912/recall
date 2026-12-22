import AppKit
import Foundation
import RecallKit
import RecallStorage

@MainActor
struct PerfWindow {
    let folder: URL

    init(_ folder: URL) { self.folder = folder }

    func wait(_ limit: Double = 60, until ready: () -> Bool) async -> Double {
        let start = ContinuousClock.now
        while !ready() {
            let gone = (ContinuousClock.now - start) / .seconds(1)
            if gone > limit { return -1 }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    func run() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        do {
            for round in 1...4 {
                let database = try Perf.open(folder)
                let panel = Perf.panel(database, folder)
                var state = MenuState()
                state.isDatabaseOpen = true
                let controller = SearchPanelController()
                let start = ContinuousClock.now
                controller.show(search: panel, state: state) { _ in true }
                controller.window?.displayIfNeeded()
                let drawn = (ContinuousClock.now - start) / .milliseconds(1)
                guard let model = controller.model else { return print("UI\tno model") }
                let rows = drawn + (await wait { !model.items.isEmpty })
                var line = String(
                    format: "UI\tround %d\twindow\t%.0f\tlatest rows\t%.0f",
                    round,
                    drawn,
                    rows
                )
                for (name, query) in [("2 letters", String(Ops.common.prefix(2))), ("rare", Ops.rare)] {
                    model.request.query = query
                    let took = await wait { model.completed == model.request }
                    line += String(format: "\t%@\t%.0f", name as NSString, took)
                }
                print(line)
                controller.window?.close()
                try await Task.sleep(for: .milliseconds(300))
            }
        } catch { print("UI\tfailed \(error)") }
    }
}
