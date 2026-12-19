import Foundation

public enum MCPStdio {
    public static func run(
        _ server: MCPServer,
        drain: MCPDrain? = nil,
        readLine: () -> String? = { Swift.readLine(strippingNewline: true) },
        write: (Data) -> Void = { FileHandle.standardOutput.write($0) }
    ) async {
        while let line = readLine() {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard drain?.begin() ?? true else { return }
            if let reply = await server.handle(Data(line.utf8)) {
                write(reply + Data("\n".utf8))
            }
            drain?.end()
        }
    }
}
