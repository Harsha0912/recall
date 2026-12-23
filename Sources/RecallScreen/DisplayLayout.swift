import CoreGraphics

struct DisplayLayout: Equatable, Sendable {
    struct Display: Equatable, Sendable {
        var frame: CGRect
        var pixelWidth: Int
        var pixelHeight: Int
    }

    var displays: [UInt32: Display]

    static func current() -> DisplayLayout? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count) + 4)
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else {
            return nil
        }
        var displays: [UInt32: Display] = [:]
        for id in ids.prefix(Int(count)) {
            guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
            displays[id] = Display(
                frame: CGDisplayBounds(id),
                pixelWidth: mode.pixelWidth,
                pixelHeight: mode.pixelHeight
            )
        }
        return DisplayLayout(displays: displays)
    }
}

struct DisplayWatch: Sendable {
    let before: DisplayLayout?
    let read: @Sendable () -> DisplayLayout?

    init(read: @escaping @Sendable () -> DisplayLayout? = DisplayLayout.current) {
        self.read = read
        before = read()
    }

    var changedDuringStart: Bool {
        guard let before, let now = read() else { return false }
        return now != before
    }

    func needsRestart(recording places: [UInt32: CGRect]) -> Bool {
        guard let before, let now = read() else { return true }
        return now != before || now.displays.contains { places[$0.key] != $0.value.frame }
    }
}
