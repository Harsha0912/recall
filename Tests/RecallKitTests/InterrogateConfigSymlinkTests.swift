// Target: RecallKitTests
import Foundation
import RecallKit
import Testing

struct InterrogateConfigSymlinkTests {
    /// config.json exists (as a link) but cannot be read: the doc says this
    /// throws, "never a silent fallback" to the defaults.
    @Test func danglingConfigSymlinkIsAnError() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrogate-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: ConfigFile.url(in: folder).path,
            withDestinationPath: folder.appendingPathComponent("missing/config.json").path
        )
        #expect(throws: ConfigFileError.self) {
            _ = try ConfigFile.load(dataDirectory: folder)
        }
    }
}
