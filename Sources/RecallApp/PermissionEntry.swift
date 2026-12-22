import AppKit
import RecallKit

struct PermissionEntry: Sendable {
    enum Outcome: Equatable, Sendable {
        case cleared
        case alreadyAllowed
        case failed
    }

    static let checkFlag = "--check-permission"
    static let services: [Permission: String] = [
        .accessibility: "Accessibility", .screenRecording: "ScreenCapture",
    ]

    var identifier: String?
    var freshCheck: @Sendable (Permission) -> Bool?
    var reset: @Sendable (String, String) -> Bool

    static let live = PermissionEntry(
        identifier: Bundle.main.bundleIdentifier,
        freshCheck: { permission in
            guard let executable = Bundle.main.executableURL else { return nil }
            let answer = run(executable, [checkFlag, permission.rawValue])
            return answer.flatMap { PermissionState(rawValue: $0.output) }.map { $0 == .granted }
        },
        reset: { service, identifier in
            run(URL(filePath: "/usr/bin/tccutil"), ["reset", service, identifier])?.status == 0
        }
    )

    func clear(_ permission: Permission) -> Outcome {
        guard let service = Self.services[permission], let identifier, !identifier.isEmpty,
            let allowed = freshCheck(permission)
        else { return .failed }
        if allowed { return .alreadyAllowed }
        return reset(service, identifier) ? .cleared : .failed
    }

    static func runCheckIfNeeded(
        arguments: [String] = CommandLine.arguments,
        check: () -> PermissionReport = Permissions.current
    ) -> String? {
        guard arguments.count > 1, arguments[1] == checkFlag else { return nil }
        guard arguments.count == 3, let permission = Permission(rawValue: arguments[2]) else {
            return ""
        }
        return check().state(of: permission).rawValue
    }

    static func run(
        _ tool: URL,
        _ arguments: [String],
        patience: TimeInterval = 5
    ) -> (status: Int32, output: String)? {
        let process = Process()
        let output = Pipe()
        let ended = DispatchSemaphore(value: 0)
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return nil }
        guard ended.wait(timeout: .now() + patience) == .success else {
            process.terminate()
            return nil
        }
        guard process.terminationReason == .exit,
            let data = try? output.fileHandleForReading.readToEnd() ?? Data()
        else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return (process.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
