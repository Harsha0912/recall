extension EmbeddingModel {
    /// minishlab/potion-base-8M, MIT licence, 31 MB. The light tier's model.
    ///
    /// A Model2Vec static model distilled from bge-base. It looks up and
    /// averages token vectors instead of running a network, so it embeds
    /// thousands of chunks a second in about 50 MB of memory.
    public static let potionBase8M = EmbeddingModel(
        kind: .model2Vec,
        repository: "minishlab/potion-base-8M",
        revision: "bf8b056651a2c21b8d2565580b8569da283cab23",
        files: [
            File(
                path: "config.json",
                sha256: "2a6ac0e9aaa356a68a5688070db78fc3a464fefe85d2f06a1905ce3718687553",
                bytes: 202
            ),
            File(
                path: "tokenizer.json",
                sha256: "e67e803f624fb4d67dea1c730d06e1067e1b14d830e2c2202569e3ef0f70bb50",
                bytes: 683_666
            ),
            File(
                path: "tokenizer_config.json",
                sha256: "6725995e3ab3039857ff5bd99178a7cdf42863abb04449e7bb31feb1f55fe567",
                bytes: 1_431
            ),
            File(
                path: "model.safetensors",
                sha256: "f65d0f325faadc1e121c319e2faa41170d3fa07d8c89abd48ca5358d9a223de2",
                bytes: 30_236_760
            ),
        ],
        dimensions: 256,
        maxCharacters: 1_200,
        queryPrefix: ""
    )

    /// BAAI/bge-small-en-v1.5, MIT licence, 134 MB. The heavy tier's model.
    ///
    /// A 33-million-parameter BERT trained for search. It reads up to 512
    /// tokens; 1,200 characters of screen text is about 300.
    public static let bgeSmallEnglish = EmbeddingModel(
        kind: .bert,
        repository: "BAAI/bge-small-en-v1.5",
        revision: "5c38ec7c405ec4b44b94cc5a9bb96e735b38267a",
        files: [
            File(
                path: "config.json",
                sha256: "094f8e891b932f2000c92cfc663bac4c62069f5d8af5b5278c4306aef3084750",
                bytes: 743
            ),
            File(
                path: "tokenizer.json",
                sha256: "d241a60d5e8f04cc1b2b3e9ef7a4921b27bf526d9f6050ab90f9267a1f9e5c66",
                bytes: 711_396
            ),
            File(
                path: "tokenizer_config.json",
                sha256: "9261e7d79b44c8195c1cada2b453e55b00aeb81e907a6664974b4d7776172ab3",
                bytes: 366
            ),
            File(
                path: "special_tokens_map.json",
                sha256: "b6d346be366a7d1d48332dbc9fdf3bf8960b5d879522b7799ddba59e76237ee3",
                bytes: 125
            ),
            File(
                path: "model.safetensors",
                sha256: "3c9f31665447c8911517620762200d2245a2518d6e7208acc78cd9db317e21ad",
                bytes: 133_466_304
            ),
        ],
        dimensions: 384,
        maxCharacters: 1_200,
        queryPrefix: "Represent this sentence for searching relevant passages: "
    )
}
