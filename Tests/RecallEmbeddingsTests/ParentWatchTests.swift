import Foundation
import Testing

@testable import RecallEmbeddings

private func startCat() throws -> (Process, Pipe) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/cat")
    let input = Pipe()
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    return (process, input)
}

@Test(.timeLimit(.minutes(10)))
func theWatchFiresWhenTheParentExits() async throws {
    let (parent, input) = try startCat()
    let gone = AsyncStream<Void>.makeStream()
    let watch = ParentWatch(parent: parent.processIdentifier) { gone.continuation.yield() }
    try input.fileHandleForWriting.close()
    var events = gone.stream.makeAsyncIterator()
    _ = await events.next()
    withExtendedLifetime(watch) {}
}

@Test(.timeLimit(.minutes(10)))
func theWatchFiresAtOnceForAParentThatIsAlreadyGone() async throws {
    let (parent, input) = try startCat()
    let exited = AsyncStream<Void>.makeStream()
    parent.terminationHandler = { _ in exited.continuation.yield() }
    try input.fileHandleForWriting.close()
    var exits = exited.stream.makeAsyncIterator()
    _ = await exits.next()

    let gone = AsyncStream<Void>.makeStream()
    let watch = ParentWatch(parent: parent.processIdentifier) { gone.continuation.yield() }
    var events = gone.stream.makeAsyncIterator()
    _ = await events.next()
    withExtendedLifetime(watch) {}
}
