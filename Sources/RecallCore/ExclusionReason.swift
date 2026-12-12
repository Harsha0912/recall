public enum ExclusionReason: Equatable, Sendable {
    case blockedApp(bundleID: String)
    case privateWindow
    case blockedHost(String)
    case browserURLUnavailable
    case frontWindowChanged
    case unidentifiedApp
}
