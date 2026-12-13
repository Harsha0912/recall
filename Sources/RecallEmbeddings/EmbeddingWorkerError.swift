import Foundation

public enum EmbeddingWorkerError: Error, Equatable, CustomStringConvertible {
    case cannotStart(String)
    case crashed(signal: Int32)
    case exited(status: Int32)
    case timedOut(seconds: Int)
    case badReply(String)
    case failed(String)

    public var description: String {
        switch self {
        case .cannotStart(let reason): "The embedding worker could not start: \(reason)"
        case .crashed(let signal): "The embedding worker crashed (\(Self.signalName(signal)))."
        case .exited(let status): "The embedding worker quit with status \(status)."
        case .timedOut(let seconds): "The embedding worker gave no answer in \(seconds) s."
        case .badReply(let line):
            "The embedding worker sent something unreadable: \(line.prefix(80))"
        case .failed(let message): "The embedding worker failed: \(message)"
        }
    }

    public static func signalName(_ signal: Int32) -> String {
        guard let name = strsignal(signal) else { return "signal \(signal)" }
        return "signal \(signal), \(String(cString: name))"
    }
}
