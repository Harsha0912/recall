import Foundation

enum ModelOutputGuard {
    static func run<Result>(_ body: () async throws -> Result) async throws -> Result {
        fflush(nil)
        let savedOutput = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        defer {
            fflush(nil)
            dup2(savedOutput, STDOUT_FILENO)
            close(savedOutput)
        }
        return try await body()
    }
}
