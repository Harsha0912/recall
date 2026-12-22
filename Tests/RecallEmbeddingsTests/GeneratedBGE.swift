import Foundation

enum GeneratedBGE {
    static func write(to url: URL) throws {
        var random = SeededGenerator(seed: 26)
        let block = (0..<65_521).map { _ in Float.random(in: -0.12...0.12, using: &random) }
        var header: [String: Any] = [:]
        var payload = Data()
        var place = 0
        for (name, shape) in tables {
            let start = payload.count
            var left = shape.reduce(1, *)
            while left > 0 {
                let end = min(place + left, block.count)
                block[place..<end].withUnsafeBytes { payload.append(contentsOf: $0) }
                left -= end - place
                place = end % block.count
            }
            header[name] = [
                "dtype": "F32", "shape": shape, "data_offsets": [start, payload.count],
            ]
        }
        var head = try JSONSerialization.data(withJSONObject: header)
        head.append(Data(repeating: 0x20, count: (8 - head.count % 8) % 8))
        var file = withUnsafeBytes(of: UInt64(head.count).littleEndian) { Data($0) }
        file.append(head)
        file.append(payload)
        try file.write(to: url)
    }

    private static var tables: [(String, [Int])] {
        let start: [(String, [Int])] = [
            ("embeddings.word_embeddings.weight", [30_522, 384]),
            ("embeddings.position_embeddings.weight", [512, 384]),
            ("embeddings.token_type_embeddings.weight", [2, 384]),
            ("embeddings.LayerNorm.weight", [384]),
            ("embeddings.LayerNorm.bias", [384]),
        ]
        let layer: [(String, [Int])] = [
            ("attention.self.query", [384, 384]),
            ("attention.self.key", [384, 384]),
            ("attention.self.value", [384, 384]),
            ("attention.output.dense", [384, 384]),
            ("attention.output.LayerNorm", [384]),
            ("intermediate.dense", [1_536, 384]),
            ("output.dense", [384, 1_536]),
            ("output.LayerNorm", [384]),
        ]
        return start
            + (0..<12).flatMap { index in
                layer.flatMap { name, shape in
                    [
                        ("encoder.layer.\(index).\(name).weight", shape),
                        ("encoder.layer.\(index).\(name).bias", [shape[0]]),
                    ]
                }
            }
    }
}
