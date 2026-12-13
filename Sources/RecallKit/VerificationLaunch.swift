import Darwin
import Foundation
import RecallKeychain

public enum VerificationLaunch {
    static let marker = "RecallVerificationOnly"
    public static var marked: Bool { Bundle.main.infoDictionary?[marker] != nil }

    public static func allowed(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        allowed(marked: marked, environment: environment)
    }

    static func allowed(
        marked: Bool,
        environment: [String: String],
        home: String? = nil
    ) -> Bool {
        guard marked else { return true }
        guard environment[TestHooks.environmentKey] == "1",
            let service = environment[KeychainKeyStore.environmentKey],
            !service.isEmpty, service == service.trimmingCharacters(in: .whitespacesAndNewlines),
            service.caseInsensitiveCompare(KeychainKeyStore.standardService) != .orderedSame,
            let data = environment[DataDirectory.environmentKey],
            let models = environment["RECALL_MODELS_DIR"]
        else { return false }

        func overlaps(_ first: String, _ second: String) -> Bool {
            let a = first.lowercased() + "/"
            let b = second.lowercased() + "/"
            return a.hasPrefix(b) || b.hasPrefix(a)
        }

        let home = home ?? FileManager.default.homeDirectoryForCurrentUser.path
        for path in [data, models] {
            guard path.hasPrefix("/"), path != "/",
                path == path.trimmingCharacters(in: .whitespacesAndNewlines),
                !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                !path.contains("//"), !path.hasSuffix("/"),
                !overlaps(path, home + "/Recall"),
                !overlaps(path, home + "/Library/Application Support/Recall")
            else { return false }
        }
        guard !overlaps(data, models) else { return false }
        for path in [data, models] {
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            if fd < 0 {
                guard path == models, errno == ENOENT else { return false }
            } else {
                close(fd)
            }
        }
        return true
    }
}
