import AVFoundation
import Foundation

enum RecorderError: LocalizedError {
    case noInput
    case empty
    case convert(String)

    var errorDescription: String? {
        switch self {
        case .noInput: return "No microphone input"
        case .empty: return "Nothing recorded"
        case .convert(let detail): return detail
        }
    }
}

/// Thin AVAudioEngine capture wrapper delivering 16 kHz mono PCM16 samples to Faber.
final class AudioRecorder {
    private let engine = AVAudioEngine()
    private var chunks: [AVAudioPCMBuffer] = []
    private let lock = NSLock()
    private(set) var isRecording = false
    var onLevel: ((Double) -> Void)?

    func start() throws {
        if isRecording { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noInput }
        lock.lock()
        chunks.removeAll()
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self, let copy = Self.copy(buffer) else { return }
            if let onLevel = self.onLevel {
                let level = Self.level(copy)
                DispatchQueue.main.async { onLevel(level) }
            }
            self.lock.lock()
            self.chunks.append(copy)
            self.lock.unlock()
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
        isRecording = true
    }

    func cancel() {
        guard isRecording else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRecording = false
        lock.lock()
        chunks.removeAll()
        lock.unlock()
    }

    /// Stops capture and returns raw 16 kHz mono PCM16 sample values for Faber VAD & WAV encoding.
    func stopSamples() throws -> [Int] {
        guard isRecording else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRecording = false
        lock.lock()
        let taken = chunks
        chunks = []
        lock.unlock()
        return try Self.samples16kMono(taken)
    }

    private static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channel = buffer.floatChannelData?[0] else { return 0 }
        var sum: Double = 0
        for index in 0..<frames {
            let v = Double(channel[index])
            sum += v * v
        }
        let rms = (sum / Double(frames)).squareRoot()
        let db = 20.0 * log10(max(rms, 1e-6))
        return max(0.0, min(1.0, (db + 50.0) / 40.0))
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        guard frames > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { return nil }
        copy.frameLength = buffer.frameLength
        let sources = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let destinations = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard sources.count == destinations.count else { return nil }
        for (source, destination) in zip(sources, destinations) {
            guard let sourceData = source.mData, let destinationData = destination.mData,
                  source.mDataByteSize >= destination.mDataByteSize
            else { return nil }
            destinationData.copyMemory(from: sourceData, byteCount: Int(destination.mDataByteSize))
        }
        return copy
    }

    private static func samples16kMono(_ buffers: [AVAudioPCMBuffer]) throws -> [Int] {
        guard let first = buffers.first else { return [] }
        guard let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ) else {
            throw RecorderError.convert("Could not build 16 kHz format")
        }
        guard let converter = AVAudioConverter(from: first.format, to: outFormat) else {
            throw RecorderError.convert("Could not convert microphone audio")
        }
        let feed = BufferFeed(buffers)
        var floats: [Float] = []
        floats.reserveCapacity(16000 * 15)
        let chunk = AVAudioFrameCount(4096)
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: chunk) else {
                throw RecorderError.convert("Could not allocate converted audio")
            }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, outStatus in
                feed.next(outStatus)
            }
            if let error { throw RecorderError.convert(error.localizedDescription) }
            if out.frameLength > 0, let channel = out.floatChannelData {
                floats.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
            }
            if status == .error { throw RecorderError.convert("Audio conversion failed") }
            if status == .endOfStream { break }
        }
        return floats.map { sample in
            let clamped = max(-1.0, min(1.0, sample))
            return Int(Int16(clamped * 32767.0))
        }
    }
}

private final class BufferFeed {
    let buffers: [AVAudioPCMBuffer]
    var index = 0
    init(_ buffers: [AVAudioPCMBuffer]) { self.buffers = buffers }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if index >= buffers.count {
            status.pointee = .endOfStream
            return nil
        }
        let buffer = buffers[index]
        index += 1
        status.pointee = .haveData
        return buffer
    }
}
