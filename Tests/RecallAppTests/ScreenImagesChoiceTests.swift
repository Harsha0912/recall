import Darwin
import Foundation
import RecallKit
import Testing

@testable import RecallApp

struct ScreenImagesChoiceTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-screen-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL, mode: Int = 0o600) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    @Test func offUntilSavedOnAndOffAgainLeavesNoFile() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let choice = ScreenImagesChoice(dataDirectory: directory)
        #expect(choice.isOn == false)
        try choice.save(false)
        #expect(choice.isOn == false)
        try choice.save(true)
        #expect(choice.isOn)
        let mode = try FileManager.default.attributesOfItem(atPath: choice.fileURL.path)[
            .posixPermissions
        ]
        #expect((mode as? Int) == 0o600)
        try choice.save(false)
        #expect(choice.isOn == false)
        #expect(FileManager.default.fileExists(atPath: choice.fileURL.path) == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func aRestartReadsOnlyWhatWasLastSaved() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(ScreenImagesChoice(dataDirectory: directory).isOn == false)
        try ScreenImagesChoice(dataDirectory: directory).save(true)
        #expect(ScreenImagesChoice(dataDirectory: directory).isOn)
        try ScreenImagesChoice(dataDirectory: directory).save(false)
        #expect(ScreenImagesChoice(dataDirectory: directory).isOn == false)
        let elsewhere = try folder()
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try ScreenImagesChoice(dataDirectory: directory).save(true)
        #expect(ScreenImagesChoice(dataDirectory: elsewhere).isOn == false)
    }

    @MainActor @Test func aBuildThatDoesNotOfferScreenImagesClearsAnOlderOptIn() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let choice = ScreenImagesChoice(dataDirectory: directory)
        try choice.save(true)
        #expect(AppDelegate.launchChoice(choice, offered: true))
        #expect(choice.isOn)
        #expect(AppDelegate.launchChoice(choice, offered: false) == false)
        #expect(choice.isOn == false)
        #expect(FileManager.default.fileExists(atPath: choice.fileURL.path) == false)
        #expect(AppDelegate.launchChoice(choice) == false)
    }

    @Test func anythingButASafeCurrentRecordReadsAsOff() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let choice = ScreenImagesChoice(dataDirectory: directory)
        let file = choice.fileURL
        let valid = #"{"enabled":true,"version":1}"#
        for text in [
            "{not json", #"{"enabled":true}"#, #"{"enabled":true,"version":2}"#,
            #"{"enabled":false,"version":1}"#, #"{"enabled":"yes","version":1}"#,
            valid + String(repeating: " ", count: ScreenImagesChoice.largest),
        ] {
            try write(text, to: file)
            #expect(choice.isOn == false, "\(text.prefix(40))")
        }
        try write(valid, to: file)
        #expect(choice.isOn)
        try write(valid, to: file, mode: 0o644)
        #expect(choice.isOn == false)

        try FileManager.default.removeItem(at: file)
        let elsewhere = directory.appendingPathComponent("elsewhere.json")
        try write(valid, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        #expect(choice.isOn == false)
        try choice.save(false)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))

        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(choice.isOn == false)
    }

    @Test func theConfigFileIsNeverTouchedSoAnOlderReaderLoadsItUnchanged() throws {
        for config in [
            nil, #"{"excludedHosts":["bank.example"],"server":{"enabled":true,"port":4000}}"#,
        ] {
            let directory = try folder()
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = ConfigFile.url(in: directory)
            if let config { try Data(config.utf8).write(to: url) }
            let before = try ConfigFile.load(dataDirectory: directory)
            let bytes = try? Data(contentsOf: url)
            let choice = ScreenImagesChoice(dataDirectory: directory)
            try choice.save(true)
            #expect(try ConfigFile.load(dataDirectory: directory) == before)
            #expect((try? Data(contentsOf: url)) == bytes)
            try choice.save(false)
            #expect(try ConfigFile.load(dataDirectory: directory) == before)
            #expect((try? Data(contentsOf: url)) == bytes)
        }
    }
}
