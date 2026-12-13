import CoreFoundation
import Darwin
import Foundation
import RecallAudio
import RecallCore
import RecallKeychain

public struct VerificationLaunch: Sendable {
    public static let noMic = "RECALL_VERIFICATION_NO_MIC"
    public static let current = resolve(environment: ProcessInfo.processInfo.environment)
    let audio: AudioRecorderOptions
    public var omitsMicrophone: Bool { !audio.streams.contains(.mic) }

    static let marker = "RecallVerificationOnly"
    public static var marked: Bool { Bundle.main.infoDictionary?[marker] != nil }

    public static func allowed(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        resolve(environment: environment) != nil
    }

    static func resolve(
        environment: [String: String],
        info: [String: Any] = Bundle.main.infoDictionary ?? [:],
        home: String? = nil,
        signed: () -> Bool = { (try? UpdateIdentity.signature(at: Bundle.main.bundleURL)) != nil }
    ) -> VerificationLaunch? {
        let requested = environment[noMic] != nil
        if requested {
            guard environment[noMic] == "1",
                let flag = info[marker] as? NSNumber,
                CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
                let revision = info["RecallVerificationRevision"] as? String,
                revision.utf8.count == 40, revision.allSatisfy({ "0123456789abcdef".contains($0) }),
                signed()
            else { return nil }
        }
        guard isolated(marked: info[marker] != nil, environment: environment, home: home)
        else { return nil }
        return VerificationLaunch(
            audio: requested ? AudioRecorderOptions(streams: [.system]) : AudioRecorderOptions()
        )
    }

    private static func isolated(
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
