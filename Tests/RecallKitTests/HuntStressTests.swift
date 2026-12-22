import Foundation
import Testing

@Test(.serialized, .timeLimit(.minutes(50)), arguments: ["r3-update 2300 4,5,6,7,8,9"])
func everythingAtOnce(_ schema: String) throws {
    var info = Dl_info()
    #expect(dladdr(#dsohandle, &info) != 0)
    var folder = URL(fileURLWithPath: String(cString: try #require(info.dli_fname)))
    while folder.pathExtension != "xctest" { folder.deleteLastPathComponent() }
    let products = folder.deletingLastPathComponent()
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("StressHunt/full.c.txt")
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-hunt-data-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let shim = root.appendingPathComponent("full.dylib")
    #expect(try run("/usr/bin/clang", ["-dynamiclib", "-o", shim.path, "-x", "c", source.path]).code == 0)
    let hunt = products.appendingPathComponent("StressHunt").path
    let words = schema.split(separator: " ").map(String.init)
    let result = try run(
        hunt,
        words[0] == "storms"
            ? ["storms", root.path, words[1]]
            : [words[0], root.path, shim.path] + words.dropFirst()
    )
    for line in result.out.split(separator: "\n").prefix(36) {
        print("error: STRESS \(schema) \(line.prefix(360))")
    }
    #expect(result.code == 0)
}

private func run(_ tool: String, _ arguments: [String]) throws -> (code: Int32, out: String) {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, out)
}
