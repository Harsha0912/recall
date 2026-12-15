import RecallCore
import RecallScreen
import RecallStorage

public enum FrontWindowPin {
    public static func pin(for window: ScreenSnapshot, exclusions: ExclusionList) -> Pin? {
        let blocked = ScreenPrivacy.reason(
            bundleID: window.bundleID,
            windowTitle: window.windowTitle,
            url: window.url,
            exclusions: exclusions,
            isBrowser: window.isBrowser
        )
        guard blocked == nil else { return nil }
        let redactor = Redactor()
        return Pin(
            time: window.capturedAt,
            app: window.appName,
            bundleID: window.bundleID,
            title: redactor.redactURL(window.windowTitle),
            url: window.url.map(redactor.redactURL)
        )
    }
}
