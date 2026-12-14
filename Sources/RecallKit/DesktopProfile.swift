import Foundation

enum DesktopProfile {
    typealias Object = [String: Any]

    static func read(_ data: Data?, server: AIRegistration) throws -> AIProfile {
        var root: Object = [:]
        if let data {
            guard let object = try JSONSerialization.jsonObject(with: data) as? Object,
                validKeys(data, object)
            else { throw AISetupError.unsafe }
            root = object
        }
        guard var servers = (root["mcpServers"] ?? Object()) as? Object,
            servers.values.allSatisfy({ $0 is Object })
        else { throw AISetupError.unsafe }
        let state: AIAppState
        var moved = false
        if let existing = servers["recall"] as? Object {
            guard existing.count == 2, let command = existing["command"] as? String,
                let args = existing["args"] as? [String]
            else { return AIProfile(state: .conflict) }
            let current = command == server.command
            if current && args == server.baseArgs { return AIProfile(state: .unmanaged) }
            guard args == server.args else { return AIProfile(state: .conflict) }
            if current {
                state = .registered
                servers.removeValue(forKey: "recall")
            } else {
                state = .available
                moved = true
                servers["recall"] = ["command": server.command, "args": server.args]
            }
        } else {
            state = .available
            servers["recall"] = ["command": server.command, "args": server.args]
        }
        root["mcpServers"] = servers
        return AIProfile(state: state, moved: moved) {
            try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys]
            )
        }
    }

    private static func validKeys(_ data: Data, _ object: Object) -> Bool {
        func fields(_ value: Any) -> Int {
            if let object = value as? Object {
                return object.values.reduce(object.count) { $0 + fields($1) }
            }
            if let array = value as? [Any] {
                return array.reduce(0) { $0 + fields($1) }
            }
            return 0
        }
        var inString = false
        var escaped = false
        var afterComma = false
        var keys = 0
        for byte in data {
            if escaped { escaped = false; continue }
            if inString && byte == 92 { escaped = true; continue }
            if byte == 34 { inString.toggle() }
            if inString || byte <= 32 { continue }
            if afterComma && (byte == 125 || byte == 93) { return false }
            afterComma = byte == 44
            if byte == 58 { keys += 1 }
        }
        return keys == fields(object)
    }
}
