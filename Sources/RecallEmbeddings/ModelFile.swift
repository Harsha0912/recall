import Foundation
import Safetensors

struct ModelFile {
    private let bytes: NSData
    private let payload: Int
    private let tensors: ParsedSafetensors

    init(_ url: URL) throws {
        try self.init(NSData(contentsOf: url, options: .mappedIfSafe))
    }

    init(_ bytes: NSData) throws {
        let data = Data(referencing: bytes)
        payload = try Self.payloadStart(in: data)
        tensors = try Safetensors.decode(data)
        self.bytes = bytes
    }

    func values(_ name: String, _ shape: [Int]) throws -> [Float] {
        Array(try mapped(name, shape))
    }

    func mapped(_ name: String, _ shape: [Int]) throws -> UnsafeBufferPointer<Float> {
        let tensor = try tensors.tensorData(forKey: name)
        let range = tensor.dataOffsets
        let count = shape.reduce(1, *)
        guard tensor.dtype == .float32, tensor.shape == shape,
            range.start >= 0, range.end >= range.start, range.end <= bytes.length - payload,
            range.end - range.start == count * MemoryLayout<Float>.stride
        else { throw Safetensors.Error.dataTypeMismatch }
        let start = bytes.bytes + payload + range.start
        guard Int(bitPattern: start).isMultiple(of: MemoryLayout<Float>.alignment) else {
            throw Safetensors.Error.dataTypeMismatch
        }
        return UnsafeBufferPointer(
            start: start.assumingMemoryBound(to: Float.self),
            count: count
        )
    }

    static func payloadStart(in file: Data) throws -> Int {
        guard file.count >= 8 else { throw Safetensors.Error.invalidHeaderSize }
        let length = file.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard length <= UInt64(file.count - 8) else { throw Safetensors.Error.invalidHeaderSize }
        return 8 + Int(length)
    }
}
