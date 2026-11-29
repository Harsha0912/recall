import Foundation

/// Keeps CoreML's own messages out of the transcript.
///
/// While a model runs, CoreML sometimes prints warnings such as "E5RT
/// encountered an STL exception" straight onto standard output, with no line
/// break. That glued itself to the first transcript line and broke `--json`.
/// So while models run, standard output points at standard error, and the
/// transcript is printed afterwards.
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
