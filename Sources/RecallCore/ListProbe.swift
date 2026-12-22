import Foundation

public enum ListProbe {
    public static func watch<Listing>(
        _ name: String,
        _ list: () async throws -> Listing
    ) async throws -> Listing {
        let began = Date()
        do {
            return try await list()
        } catch {
            let problem = error as NSError
            let under = (problem.userInfo[NSUnderlyingErrorKey] as? NSError)
                .map { " under \($0.domain) \($0.code)" }
            let took = Int(Date().timeIntervalSince(began) * 1_000)
            print(
                "\nPERF LIST \(name) \(Date().ISO8601Format()) \(took) ms \(problem.domain) "
                    + "\(problem.code) \(problem.localizedDescription)\(under ?? "") "
                    + "cancelled \(Task.isCancelled)"
            )
            throw error
        }
    }
}
