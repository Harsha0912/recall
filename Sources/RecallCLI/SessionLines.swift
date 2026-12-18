import Foundation
import RecallKit

enum SessionLines {
    static func refused(_ stop: SessionStop) -> String {
        switch stop.reason {
        case .quit:
            "Recall is quitting, so this connection did not start. Reconnect in a moment."
        case .update:
            "Recall is updating, so this connection did not start. "
                + "Reconnect after the update finishes."
        }
    }

    static func closing(_ stop: SessionStop) -> String {
        switch stop.reason {
        case .quit: "Recall is quitting, so this connection is closing."
        case .update: "Recall is updating, so this connection is closing."
        }
    }

    static func unregistered(_ error: Error) -> String {
        "Quit Recall cannot close this connection (\(error))."
    }

    static func say(_ command: String, _ line: String) {
        FileHandle.standardError.write(Data("recall \(command): \(line)\n".utf8))
    }

    static func drained(_ drain: SessionDrain, before: Int) -> String? {
        switch drain {
        case .drained:
            before == 0 ? nil : "Assistant connections closed: \(before)."
        case .remaining(let open):
            "Assistant connections still open: \(open.count). Each closes after its current "
                + "request, within \(Int(SessionStop.grace)) seconds."
        }
    }
}
