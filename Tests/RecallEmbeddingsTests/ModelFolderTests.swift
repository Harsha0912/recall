import CryptoKit
import Foundation
import Testing

@testable import RecallEmbeddings

func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-models-tests-\(UUID().uuidString)")
}

/// A small made-up model whose files the fake network serves from memory.
private func fakeModel(files: [String: String]) -> EmbeddingModel {
    EmbeddingModel(
        kind: .model2Vec,
        repository: "example/tiny",
        revision: String(repeating: "a", count: 40),
        files: files.keys.sorted().map { path in
            let data = Data(files[path, default: ""].utf8)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return EmbeddingModel.File(path: path, sha256: digest, bytes: data.count)
        },
        dimensions: 4,
        maxCharacters: 100,
        queryPrefix: ""
    )
}

/// A fetch that "downloads" from a dictionary of URL path suffixes to text.
private func fakeFetch(_ served: [String: String]) -> ModelFolder.Fetch {
    { url in
        let match = served.first { url.path.hasSuffix("/" + $0.key) }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("fake-download-\(UUID().uuidString)")
        try Data((match?.value ?? "not found").utf8).write(to: file)
        return file
    }
}

@Test func downloadChecksEveryFileAndPutsTheFolderInPlace() async throws {
    let files = ["config.json": "{}", "nested/model.bin": "weights"]
    let model = fakeModel(files: files)
    let folder = ModelFolder(root: temporaryFolder(), fetch: fakeFetch(files))
    #expect(!folder.isDownloaded(model))

    let url = try await folder.download(model)

    #expect(folder.isDownloaded(model))
    #expect(
        try String(contentsOf: url.appendingPathComponent("nested/model.bin"), encoding: .utf8)
            == "weights"
    )
    #expect(url.path.hasSuffix("example/tiny/" + model.revision))
}

@Test func aFileWithTheWrongChecksumLeavesNoModelBehind() async throws {
    let model = fakeModel(files: ["config.json": "{}", "model.bin": "weights"])
    let tampered = ["config.json": "{}", "model.bin": "something else"]
    let folder = ModelFolder(root: temporaryFolder(), fetch: fakeFetch(tampered))

    await #expect(throws: ModelDownloadError.checksumMismatch(file: "model.bin")) {
        try await folder.download(model)
    }
    #expect(!folder.isDownloaded(model))
}

@Test func downloadURLsPointAtThePinnedCommit() throws {
    let model = EmbeddingModel.potionBase8M
    let url = try ModelFolder.remoteURL(of: model.files[0], in: model)
    #expect(
        url.absoluteString
            == "https://huggingface.co/minishlab/potion-base-8M/resolve/\(model.revision)/config.json"
    )
}

@Test func theModelsFolderCanBeMovedForTests() {
    let folder = ModelFolder.standard(environment: ["RECALL_MODELS_DIR": "/tmp/somewhere"])
    #expect(folder.root.path == "/tmp/somewhere")
    #expect(ModelFolder.standard(environment: [:]).root.path.hasSuffix("Recall/models"))
}

@Test func twoDownloadsAtOnceBothSucceed() async throws {
    let files = ["config.json": "{}", "model.bin": "weights"]
    let model = fakeModel(files: files)
    let folder = ModelFolder(root: temporaryFolder(), fetch: fakeFetch(files))

    async let first = folder.download(model)
    async let second = folder.download(model)
    let urls = try await [first, second]

    #expect(urls[0].path == urls[1].path)
    let leftovers = try FileManager.default.contentsOfDirectory(
        atPath: urls[0].deletingLastPathComponent().path
    )
    #expect(leftovers == [model.revision], "no .partial folders left behind")
}
