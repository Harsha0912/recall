import Foundation

public enum SearchPageLink {
    public struct Failure: Error, CustomStringConvertible {
        public var description: String
    }

    public static func request(port: Int, token: String) async throws -> URL {
        let base = "http://\(RecallServer.bindAddress):\(port)"
        guard let ticketURL = URL(string: "\(base)/v1/ui/ticket") else {
            throw Failure(description: "Port \(port) is not valid.")
        }
        var request = URLRequest(url: ticketURL)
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

    public static func at(_ date: Date, port: Int) -> String {
        "http://\(RecallServer.bindAddress):\(port)/ui/#at=\(seconds(date))"
    }

    public static func seconds(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970.rounded(.down))
    }

    public static func adding(at seconds: Int, to link: URL) -> URL {
        let separator = link.fragment == nil ? "#" : "&"
        return URL(string: link.absoluteString + separator + "at=\(seconds)") ?? link
    }

    private struct Ticket: Decodable {
        var path: String
    }
}
