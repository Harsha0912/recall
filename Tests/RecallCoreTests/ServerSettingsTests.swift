import Foundation
import Testing

@testable import RecallCore

@Test func theServerIsOffOnPort3939ByDefault() {
    let config = RecallConfig()

    #expect(config.server.isEnabled == false)
    #expect(config.server.resolvedPort == 3939)
}

@Test func configJSONTurnsTheServerOn() throws {
    let json =
        #"{"server": {"enabled": true, "port": 4100, "allowedOrigins": ["http://localhost:5173"]}}"#

    let config = try UserSettings.decode(from: Data(json.utf8)).applied(to: RecallConfig())

    #expect(config.server.isEnabled)
    #expect(config.server.resolvedPort == 4100)
    #expect(config.server.allowedOrigins == ["http://localhost:5173"])
}

@Test(arguments: [
    (#"{"server": {"enable": true}}"#, "Unknown keys: server.enable"),
    (#"{"server": {"port": 80}}"#, "server.port is 80"),
    (#"{"server": {"port": 70000}}"#, "server.port is 70000"),
    (#"{"server": {"enabled": "yes"}}"#, "server.enabled must be true or false"),
])
func badServerSettingsAreClearErrors(json: String, expectedText: String) {
    do {
        _ = try UserSettings.decode(from: Data(json.utf8)).applied(to: RecallConfig())
        Issue.record("expected an error for \(json)")
    } catch let error as UserSettingsError {
        #expect(error.description.contains(expectedText), "\(error.description)")
    } catch {
        Issue.record("unexpected \(error)")
    }
}
