import AVFoundation
import ApplicationServices
import CoreGraphics
import Foundation

/// The three macOS permissions Recall can use.
public enum Permission: String, CaseIterable, Codable, Sendable {
    /// Read the text of other apps' windows. Screen text needs it.
    case accessibility
    /// See the screen's pixels. The visual record needs it.
    case screenRecording
    /// Hear the microphone. Audio recording needs it.
    case microphone

    /// The name System Settings uses.
    public var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen & System Audio Recording"
        case .microphone: "Microphone"
        }
    }

    /// Opens System Settings at this permission's list.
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

/// Where one permission stands for the process that asks.
public enum PermissionState: String, Codable, Sendable {
    case granted
    case denied
    /// macOS has not asked yet. Only the microphone can tell this apart from
    /// `denied`; for the other two, "not asked" reads as `denied`.
    case notAsked = "not-asked"
}

/// All three permissions at once.
public struct PermissionReport: Codable, Equatable, Sendable {
    public var accessibility: PermissionState
    public var screenRecording: PermissionState
    public var microphone: PermissionState

    public init(
        accessibility: PermissionState,
        screenRecording: PermissionState,
        microphone: PermissionState
    ) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
        self.microphone = microphone
    }

    public func state(of permission: Permission) -> PermissionState {
        switch permission {
        case .accessibility: accessibility
        case .screenRecording: screenRecording
        case .microphone: microphone
        }
    }

    /// The permissions that are not granted, in `Permission.allCases` order.
    public var missing: [Permission] {
        Permission.allCases.filter { state(of: $0) != .granted }
    }
}

/// Checks and requests the permissions, for the process that calls it.
///
/// macOS answers for the program asking. In Recall.app that is the app; in a
/// terminal it is the terminal app. So the CLI only checks its own and reads
/// the app's from `app-status.json`, and only the app ever requests.
/// Checking never shows a dialog. Requesting can.
public enum Permissions {
    public static func current() -> PermissionReport {
        PermissionReport(
            accessibility: AXIsProcessTrusted() ? .granted : .denied,
            screenRecording: CGPreflightScreenCaptureAccess() ? .granted : .denied,
            microphone: microphoneState()
        )
    }

    /// Asks macOS for one permission. macOS shows its own dialog the first
    /// time; after that it does nothing, and the user must flip the switch
    /// in System Settings (see `Permission.settingsURL`). Returns the state
    /// right after asking.
    ///
    /// Screen recording only takes effect after Recall quits and reopens.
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
