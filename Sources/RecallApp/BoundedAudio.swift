import AVFoundation
import AudioToolbox
import RecallAudio

enum BoundedAudio {
    private static let rate = AudioChunk.transcriptionSampleRate

    @concurrent
    static func clip(data: Data, range: ClosedRange<TimeInterval>) async throws -> Data {
        guard range.lowerBound.isFinite, range.upperBound.isFinite,
            let start = Int(exactly: (max(0, range.lowerBound) * Double(rate)).rounded(.up)),
            let end = Int(exactly: (range.upperBound * Double(rate)).rounded(.down)),
            end > start
        else { throw CocoaError(.fileReadCorruptFile) }

        return try withExtendedLifetime(data as NSData) { source in
            var file: AudioFileID?
            let status = AudioFileOpenWithCallbacks(
                Unmanaged.passUnretained(source).toOpaque(),
                { context, position, requested, buffer, actual in
                    let bytes = Unmanaged<NSData>.fromOpaque(context).takeUnretainedValue()
                    actual.pointee = 0
                    guard position >= 0, position < bytes.length else { return noErr }
                    let count = min(Int(requested), bytes.length - Int(position))
                    buffer.copyMemory(from: bytes.bytes + Int(position), byteCount: count)
                    actual.pointee = UInt32(count)
                    return noErr
                },
                nil,
                { Int64(Unmanaged<NSData>.fromOpaque($0).takeUnretainedValue().length) },
                nil,
                0,
                &file
            )
            guard status == noErr, let file else { throw CocoaError(.fileReadCorruptFile) }
            defer { AudioFileClose(file) }

            var reader: ExtAudioFileRef?
            guard ExtAudioFileWrapAudioFileID(file, false, &reader) == noErr, let reader else {
                throw CocoaError(.fileReadCorruptFile)
            }
            defer { ExtAudioFileDispose(reader) }
            return try decode(reader, frames: start..<end)
        }
    }

    private static func decode(_ reader: ExtAudioFileRef, frames: Range<Int>) throws -> Data {
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(rate),
                channels: 1,
                interleaved: true
            ),
            ExtAudioFileSetProperty(
                reader,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                format.streamDescription
            ) == noErr,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
            let samples = buffer.int16ChannelData?[0]
        else { throw CocoaError(.fileReadCorruptFile) }

        var pcm = Data()
        var offset = 0
        while offset < frames.upperBound {
            try Task.checkCancellation()
            var count = min(buffer.frameCapacity, UInt32(clamping: frames.upperBound - offset))
            buffer.frameLength = count
            guard ExtAudioFileRead(reader, &count, buffer.mutableAudioBufferList) == noErr else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if count == 0 { break }
            let skip = max(0, frames.lowerBound - offset)
            if skip < count {
                pcm.append(UnsafeBufferPointer(start: samples + skip, count: Int(count) - skip))
            }
            offset += Int(count)
        }
        guard !pcm.isEmpty, let size = UInt32(exactly: pcm.count), size <= UInt32.max - 36 else {
            throw CocoaError(.fileReadCorruptFile)
        }

        var wav = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        append(36 + size)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(size)
        wav.append(pcm)
        return wav
    }
}
