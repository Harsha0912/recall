import Foundation
import Testing

@testable import RecallServer

@Test(arguments: ["Mcp-Session-Id", "Content-Type", "MCP-Protocol-Version"])
func aRepeatedRemoteHeaderIsRefusedInsteadOfTheLastOneWinning(name: String) {
    func parse(_ lines: [String]) -> HTTPRequestParser.Result {
        let head = ["POST /mcp HTTP/1.1", "Host: a"] + lines
        return HTTPRequestParser.parse(Data((head.joined(separator: "\r\n") + "\r\n\r\n").utf8))
    }
    let key = name.lowercased()

    guard case .complete(let request) = parse(["\(name): first"]) else {
        Issue.record("A single \(name) header was refused")
        return
    }
    #expect(request.headers[key] == "first")
    #expect(
        parse(["\(name): first", "\(key): second"])
            == .invalid(status: 400, reason: "The \(key) header appears twice.")
    )
}
