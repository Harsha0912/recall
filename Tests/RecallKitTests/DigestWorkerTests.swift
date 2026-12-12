import Foundation
import RecallDigest
import Testing

@testable import RecallKit

private final class EchoModel: DigestTextModel {
    func generate(_ prompt: DigestPrompt) throws -> DigestGeneration {
        guard prompt.user != "fail" else { throw DigestFailure.answerCutOff }
        return DigestGeneration(text: prompt.user.uppercased(), generatedTokens: prompt.maxTokens)
    }
}

@Test func theWorkerLoopLoadsTheModelOnceAndAnswersEachLine() throws {
    var loads = 0
    var replies: [String] = []
    let requests = [
        try DigestWorkerLine.encode(DigestPrompt(system: "s", user: "one", maxTokens: 5)),
        "",
        "not json",
        try DigestWorkerLine.encode(DigestPrompt(system: "s", user: "fail", maxTokens: 5)),
        try DigestWorkerLine.encode(DigestPrompt(system: "s", user: "two", maxTokens: 7)),
    ]

    DigestWorkerLoop {
        loads += 1
        return EchoModel()
    }
    .serve(requests) { replies.append($0) }

    let decoded = try replies.map { try DigestWorkerLine.decode(DigestWorkerReply.self, from: $0) }
    #expect(loads == 1)
    #expect(decoded.count == 4)
    #expect(decoded[0].generation?.text == "ONE")
    #expect(decoded[1].error != nil)
    #expect(decoded[2].error == DigestFailure.answerCutOff.description)
    #expect(decoded[3].generation?.text == "TWO")
    #expect(decoded[3].generation?.generatedTokens == 7)
}

@Test func aModelThatCannotLoadIsAnErrorReply() throws {
    var replies: [String] = []
    let request = try DigestWorkerLine.encode(DigestPrompt(system: "s", user: "u", maxTokens: 1))

    DigestWorkerLoop { throw DigestFailure.modelMissing }.serve([request]) { replies.append($0) }

    let reply = try DigestWorkerLine.decode(DigestWorkerReply.self, from: replies[0])
    #expect(reply.error == DigestFailure.modelMissing.description)
}

private func fakeWorker(_ body: String) throws -> (URL, URL) {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-digest-worker-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let script = folder.appendingPathComponent("recall-digest-worker")
    try ("#!/bin/sh\n" + body + "\n").write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    return (folder, script)
}

@Test func theClientTalksToAWorkerProcessAndStopsIt() async throws {
    let reply =
        #"{"generation":{"text":"hi","promptTokens":3,"generatedTokens":1,"#
        + #""loadSeconds":0,"promptSeconds":0,"generateSeconds":0,"stoppedAtLimit":false}}"#
    let (folder, script) = try fakeWorker(
        "[ \"$1\" = --model ] || exit 9\nwhile read line; do echo '\(reply)'; done"
    )
    defer { try? FileManager.default.removeItem(at: folder) }
    let client = WorkerDigestGenerator(
        executable: script,
        modelFile: URL(fileURLWithPath: "/nowhere/model.gguf"),
        contextTokens: 8_192,
        timeout: .seconds(60)
    )

    let first = try await client.generate(DigestPrompt(system: "s", user: "u", maxTokens: 1))
    let second = try await client.generate(DigestPrompt(system: "s", user: "u", maxTokens: 1))
    await client.stop()

    #expect(first.text == "hi")
    #expect(second.promptTokens == 3)
}

@Test func aWorkerThatQuitsIsAPlainFailure() async throws {
    let (folder, script) = try fakeWorker("read line\nexit 3")
    defer { try? FileManager.default.removeItem(at: folder) }
    let client = WorkerDigestGenerator(
        executable: script,
        modelFile: URL(fileURLWithPath: "/nowhere/model.gguf"),
        contextTokens: 8_192,
        timeout: .seconds(60)
    )

    await #expect(throws: DigestFailure.worker("it quit with status 3")) {
        try await client.generate(DigestPrompt(system: "s", user: "u", maxTokens: 1))
    }
}
