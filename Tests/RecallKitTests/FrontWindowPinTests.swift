import Foundation
import RecallCore
import RecallScreen
import RecallStorage
import Testing

@testable import RecallKit

private let exclusions = ExclusionList(
    bundleIDs: ["com.example.vault"],
    hosts: ["bank.example"],
    privateWindowMarkers: ["Private Browsing"]
)

private func window(
    bundleID: String = "com.example.browser",
    title: String = "Docs",
    url: String? = nil,
    isBrowser: Bool = false
) -> ScreenSnapshot {
    ScreenSnapshot(
        appName: "Example",
        bundleID: bundleID,
        windowTitle: title,
        url: url,
        text: "",
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
        isBrowser: isBrowser
    )
}

@Test func pinTakesTimeAppTitleAndURLFromTheFrontWindow() {
    let browser = window(url: "https://example.com/docs", isBrowser: true)
    #expect(
        FrontWindowPin.pin(for: browser, exclusions: exclusions)
            == Pin(
                time: Date(timeIntervalSince1970: 1_800_000_000),
                app: "Example",
                bundleID: "com.example.browser",
                title: "Docs",
                url: "https://example.com/docs"
            )
    )

    let editor = FrontWindowPin.pin(for: window(title: "Plan"), exclusions: exclusions)
    #expect(editor?.title == "Plan")
    #expect(editor?.url == nil)
    #expect(editor?.note == nil)
}

@Test func pinMasksSecretsInTheTitleAndURLAsCaptureDoes() {
    let search = window(
        title: "4111 1111 1111 1111 - Search",
        url: "https://www.google.com/search?q=4111+1111+1111+1111",
        isBrowser: true
    )
    let pin = FrontWindowPin.pin(for: search, exclusions: exclusions)
    #expect(pin?.title.contains("[REDACTED:card]") == true)
    #expect(pin?.url?.contains("[REDACTED:card]") == true)
    #expect(pin?.title.contains("1111") == false)
    #expect(pin?.url?.contains("1111") == false)
}

@Test func pinSkipsWindowsThatCaptureWouldNotRecord() {
    let skipped = [
        window(bundleID: "com.example.vault"),
        window(title: "Private Browsing"),
        window(url: "https://bank.example/accounts", isBrowser: true),
        window(url: nil, isBrowser: true),
    ]
    for front in skipped {
        #expect(FrontWindowPin.pin(for: front, exclusions: exclusions) == nil)
    }
}
