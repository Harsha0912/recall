import Foundation

@MainActor
public final class PermissionWatch {
    public var onGranted: (Set<Permission>) -> Void = { _ in }
    private let read: () -> PermissionReport
    private var last: PermissionReport?

    public init(read: @escaping () -> PermissionReport = Permissions.current) {
        self.read = read
    }

    public func current() -> PermissionReport {
        let report = read()
        let before = last
        last = report
        let granted = Set(before?.missing ?? []).subtracting(report.missing)
        if !granted.isEmpty { onGranted(granted) }
        return report
    }
}
