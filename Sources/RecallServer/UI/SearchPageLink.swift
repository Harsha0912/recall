import Foundation

/// Asks a running server, such as the one inside Recall.app, for a
/// one-time link to the search page. `recall ui` uses it.
public enum SearchPageLink {
    /// Why no link came back, in words for the terminal.
    public struct Failure: Error, CustomStringConvertible {
        public var description: String
    }

    /// Sends `POST /v1/ui/ticket` with the token and returns
    /// `http://127.0.0.1:<port>/ui/#ticket=<ticket>`.
    public static func request(port: Int, token: String) async throws -> URL {
        let base = "http://\(RecallServer.bindAddress):\(port)"
        guard let ticketURL = URL(string: "\(base)/v1/ui/ticket") else {
            throw Failure(description: "Port \(port) is not valid.")
        }
        var request = URLRequest(url: ticketURL, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        } catch {
            throw Failure(
                description: "Nothing answers on \(base). Is Recall.app running with the "
                    + "server on? `recall status` shows the server line."
            )
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let ticket = try? JSONDecoder().decode(Ticket.self, from: data),
            let link = URL(string: base + ticket.path)
        else {
            throw Failure(
                description: "The server on \(base) said \(status). If it is another "
                    + "program, or the token changed, restart Recall.app."
            )
        }
        return link
    }

    private struct Ticket: Decodable {
        var path: String
    }
}
