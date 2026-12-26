import AVFoundation
import ApplicationServices
import CoreGraphics
import Foundation

public enum Permission: String, CaseIterable, Codable, Sendable {
    case accessibility
    case screenRecording
    case microphone

    public var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen & System Audio Recording"
        case .microphone: "Microphone"
        }
    }

    public var settingsURL: URL? {
        let pane: String
        switch self {
        case .accessibility: pane = "Privacy_Accessibility"
        case .screenRecording: pane = "Privacy_ScreenCapture"
        case .microphone: pane = "Privacy_Microphone"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }
}

public enum PermissionState: String, Codable, Sendable {
    case granted
    case denied
    case notAsked = "not-asked"
}

public struct PermissionReport: Codable, Equatable, Sendable {
    public var accessibility: PermissionState
    public var screenRecording: PermissionState
    public var microphone: PermissionState
    public var readsOnlyChosenApps = false

    private enum CodingKeys: String, CodingKey {
        case accessibility, screenRecording, microphone
    }

    public init(
        accessibility: PermissionState,
        screenRecording: PermissionState,
        microphone: PermissionState,
        readsOnlyChosenApps: Bool = false
    ) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
        self.microphone = microphone
        self.readsOnlyChosenApps = readsOnlyChosenApps
    }

    public func isPartial(_ permission: Permission) -> Bool {
        permission == .accessibility && accessibility == .granted && readsOnlyChosenApps
    }

    public func state(of permission: Permission) -> PermissionState {
        switch permission {
        case .accessibility: accessibility
        case .screenRecording: screenRecording
        case .microphone: microphone
        }
    }

    public var missing: [Permission] {
        Permission.allCases.filter { state(of: $0) != .granted }
    }
}

public enum Permissions {
    public static func current() -> PermissionReport {
        PermissionReport(
            accessibility: AXIsProcessTrusted() ? .granted : .denied,
            screenRecording: CGPreflightScreenCaptureAccess() ? .granted : .denied,
            microphone: microphoneState()
        )
    }

    public static func currentWithChosenApps() -> PermissionReport {
        var report = current()
        report.readsOnlyChosenApps = EveryAppAccess.readsOnlyChosenApps()
        return report
    }

    @discardableResult
    public static func request(_ permission: Permission) async -> PermissionState {
        switch permission {
        case .accessibility:
            let prompt = "AXTrustedCheckOptionPrompt" as CFString
            return AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
                ? .granted : .denied
        case .screenRecording:
            return CGRequestScreenCaptureAccess() ? .granted : .denied
        case .microphone:
            return await AVCaptureDevice.requestAccess(for: .audio) ? .granted : .denied
        }
    }

    private static func microphoneState() -> PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }
}
