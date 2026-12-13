import Foundation
import Testing

@testable import RecallDrive

struct SignInReceiverTests {
    @Test func theReceiverHandsBackGooglesAnswer() async throws {
        let receiver = try await SignInReceiver()
        defer { receiver.stop() }
        let answer = try #require(URL(string: "?code=abc&state=xyz", relativeTo: receiver.redirect))
        let (data, response) = try await URLSession.shared.data(from: answer.absoluteURL)
        let callback = try await receiver.callback()
        #expect(callback.query == "code=abc&state=xyz")
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("close this tab"))
    }

    @Test func otherRequestsAreTurnedAway() async throws {
        let receiver = try await SignInReceiver()
        defer { receiver.stop() }
        let icon = try #require(URL(string: "favicon.ico", relativeTo: receiver.redirect))
        let (_, response) = try await URLSession.shared.data(from: icon.absoluteURL)
        #expect((response as? HTTPURLResponse)?.statusCode == 404)
        let answer = try #require(URL(string: "?code=abc&state=xyz", relativeTo: receiver.redirect))
        _ = try await URLSession.shared.data(from: answer.absoluteURL)
        #expect(try await receiver.callback().query == "code=abc&state=xyz")
    }

    @Test func theRedirectIsOnTheLoopbackAddress() async throws {
        let receiver = try await SignInReceiver()
        defer { receiver.stop() }
        #expect(receiver.redirect.host == "127.0.0.1")
        #expect((receiver.redirect.port ?? 0) > 0)
    }

    @Test func stoppingEndsTheWait() async throws {
        let receiver = try await SignInReceiver()
        let waiting = Task { try await receiver.callback() }
        receiver.stop()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    @Test func onlyAGetWithAQueryCounts() {
        let get = Data("GET /?code=a&state=b HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
        let post = Data("POST /?code=a HTTP/1.1\r\n\r\n".utf8)
        let partial = Data("GET /?code=a HTTP/1.1\r\nHost: x".utf8)
        #expect(SignInReceiver.callback(in: get)?.query == "code=a&state=b")
        #expect(SignInReceiver.callback(in: post) == nil)
        #expect(SignInReceiver.callback(in: partial) == nil)
    }
}
