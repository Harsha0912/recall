import Foundation

extension AIApp {
    package static func registered(as registration: UUID, in folder: URL) -> AIApp? {
        let holders = allCases.filter { app in
            let owner = ProfileFile(url: folder.appendingPathComponent("mcp-\(app.rawValue).json"))
            guard let bytes = try? owner.read() else { return false }
            return (try? JSONDecoder().decode(UUID.self, from: bytes)) == registration
        }
        return holders.count == 1 ? holders[0] : nil
    }
}
