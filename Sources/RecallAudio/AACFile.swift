import AVFoundation
import AudioToolbox

enum AACFile {
    private static let rate = Double(AudioChunk.transcriptionSampleRate)
    static let maximumBytes = 16 * 1_024 * 1_024
    private static let maximumSamples = 1_048_576

    static func encode(_ samples: [Float]) throws -> Data {
        guard (1...maximumSamples).contains(samples.count) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let count = AVAudioFrameCount(samples.count)
        var format = AudioStreamBasicDescription()
        format.mSampleRate = rate
        format.mFormatID = kAudioFormatMPEG4AAC
        format.mChannelsPerFrame = 1
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try check(AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &format))

        return try withExtendedLifetime(NSMutableData()) { bytes in
            var file: AudioFileID?
            try check(
                AudioFileInitializeWithCallbacks(
                    Unmanaged.passUnretained(bytes).toOpaque(),
                    read,
                    write,
                    length,
                    resize,
                    kAudioFileM4AType,
                    &format,
                    .eraseFile,
                    &file
                )
            )
            try withFile(file, writing: true) { file, writer, pcm in
                var duration = Double(count) / rate
                try check(
                    AudioFileSetProperty(
                        file,
                        kAudioFilePropertyReserveDuration,
                        UInt32(MemoryLayout<Double>.size),
                        &duration
                    )
                )
                try setBitRate(writer)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: count),
                    let channel = buffer.floatChannelData?[0]
                else { throw CocoaError(.fileWriteUnknown) }
                channel.update(from: samples, count: samples.count)
                buffer.frameLength = count
                try check(ExtAudioFileWrite(writer, count, buffer.audioBufferList))
            }
            return bytes as Data
        }
    }

    static func decode(_ data: Data) throws -> [Float] {
        try withExtendedLifetime(data as NSData) { source in
            var file: AudioFileID?
            try check(
                AudioFileOpenWithCallbacks(
                    Unmanaged.passUnretained(source).toOpaque(),
                    read,
                    nil,
                    length,
                    nil,
                    0,
                    &file
                )
            )
            var samples: [Float] = []
            try withFile(file, writing: false) { _, reader, pcm in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 4096),
                    let channel = buffer.floatChannelData?[0]
                else { throw CocoaError(.fileReadCorruptFile) }
                while true {
                    var count = buffer.frameCapacity
                    buffer.frameLength = count
                    try check(ExtAudioFileRead(reader, &count, buffer.mutableAudioBufferList))
                    if count == 0 { break }
                    guard Int(count) <= maximumSamples - samples.count else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    samples.append(
                        contentsOf: UnsafeBufferPointer(start: channel, count: Int(count))
                    )
                }
            }
            guard !samples.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            return samples
        }
    }

    private static func withFile(
        _ file: AudioFileID?,
        writing: Bool,
        _ body: (AudioFileID, ExtAudioFileRef, AVAudioFormat) throws -> Void
    ) throws {
        guard let file else { throw CocoaError(.fileReadCorruptFile) }
        var audio: ExtAudioFileRef?
        let work = Result {
            try check(ExtAudioFileWrapAudioFileID(file, writing, &audio))
            guard let audio,
                let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
            else { throw CocoaError(.fileReadCorruptFile) }
            try check(
                ExtAudioFileSetProperty(
                    audio,
                    kExtAudioFileProperty_ClientDataFormat,
                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                    format.streamDescription
                )
            )
            try body(file, audio, format)
        }
        let disposed = audio.map(ExtAudioFileDispose) ?? noErr
        let closed = AudioFileClose(file)
        try work.get()
        try check(disposed)
        try check(closed)
    }

    private static func setBitRate(_ writer: ExtAudioFileRef) throws {
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout.size(ofValue: converter))
        try check(
            ExtAudioFileGetProperty(writer, kExtAudioFileProperty_AudioConverter, &size, &converter)
        )
        guard let converter else { throw CocoaError(.fileWriteUnknown) }
        var rate: UInt32 = 24_000
        try check(
            AudioConverterSetProperty(
                converter,
                kAudioConverterEncodeBitRate,
                UInt32(MemoryLayout.size(ofValue: rate)),
                &rate
            )
        )
        var config: Unmanaged<CFArray>?
        try check(
            ExtAudioFileSetProperty(
                writer,
                kExtAudioFileProperty_ConverterConfig,
                UInt32(MemoryLayout.size(ofValue: config)),
                &config
            )
        )
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static let read: AudioFile_ReadProc = { context, position, requested, buffer, actual in
        let bytes = Unmanaged<NSData>.fromOpaque(context).takeUnretainedValue()
        actual.pointee = 0
        guard position >= 0, position < bytes.length else { return noErr }
        let count = min(Int(requested), bytes.length - Int(position))
        buffer.copyMemory(from: bytes.bytes + Int(position), byteCount: count)
        actual.pointee = UInt32(count)
        return noErr
    }

    private static let length: AudioFile_GetSizeProc = {
        Int64(Unmanaged<NSData>.fromOpaque($0).takeUnretainedValue().length)
    }

    private static let write: AudioFile_WriteProc = { context, position, count, buffer, actual in
        actual.pointee = 0
        guard position >= 0, position <= Int64(maximumBytes) - Int64(count) else {
            return kAudio_ParamError
        }
        let bytes = Unmanaged<NSMutableData>.fromOpaque(context).takeUnretainedValue()
        let end = Int(position) + Int(count)
        if end > bytes.length { bytes.length = end }
        bytes.mutableBytes.advanced(by: Int(position)).copyMemory(
            from: buffer,
            byteCount: Int(count)
        )
        actual.pointee = count
        return noErr
    }

    private static let resize: AudioFile_SetSizeProc = { context, size in
        guard size >= 0, size <= maximumBytes else { return kAudio_ParamError }
        Unmanaged<NSMutableData>.fromOpaque(context).takeUnretainedValue().length = Int(size)
        return noErr
    }
}
