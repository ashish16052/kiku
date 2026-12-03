import AVFoundation
import whisper

struct Segment {
    let start: TimeInterval
    let end: TimeInterval
    let text: String
    /// The parts of `start` to `end` with speech in them; the rest is pauses.
    let speech: [ClosedRange<TimeInterval>]
    var speaker: Speaker?
}

enum Transcriber {
    static let sampleRate = 16_000.0

    /// Runs whisper.cpp on 16 kHz mono samples. Blocking; call off the main thread.
    static func transcribe(_ samples: [Float], model: URL, language: String,
                           progress: @escaping (Double) -> Void) throws -> [Segment] {
        whisper_log_set({ _, _, _ in }, nil)
        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        contextParams.flash_attn = true
        guard let ctx = whisper_init_from_file_with_params(model.path, contextParams) else {
            throw RecorderError("Could not load the Whisper model. Delete it from Settings and download it again.")
        }
        defer { whisper_free(ctx) }

        final class Box { let report: (Double) -> Void; init(_ r: @escaping (Double) -> Void) { report = r } }
        let box = Box(progress)

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.no_context = true // avoids repetition loops on long recordings
        params.suppress_nst = true
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.progress_callback = { _, _, percent, user in
            Unmanaged<Box>.fromOpaque(user!).takeUnretainedValue().report(Double(percent) / 100)
        }
        params.progress_callback_user_data = Unmanaged.passUnretained(box).toOpaque()

        // Voice activity detection: only speech reaches Whisper, which otherwise invents
        // text in silence ("Thank you.") or repeats the last sentence over and over.
        let vadModel = Bundle.main.path(forResource: "ggml-silero-v5.1.2", ofType: "bin") ?? ""
        params.vad = !vadModel.isEmpty

        let status = withExtendedLifetime(box) {
            language.withCString { lang in
                vadModel.withCString { vad in
                    params.language = lang
                    params.vad_model_path = vad
                    return samples.withUnsafeBufferPointer { whisper_full(ctx, params, $0.baseAddress, Int32($0.count)) }
                }
            }
        }
        guard status == 0 else { throw RecorderError("Transcription failed (error \(status)).") }

        let speech = (0 ..< whisper_full_n_vad_segments(ctx)).map { i in
            let start = Double(whisper_full_get_vad_segment_t0(ctx, i)) / 100
            return start ... max(start, Double(whisper_full_get_vad_segment_t1(ctx, i)) / 100)
        }
        return (0 ..< whisper_full_n_segments(ctx)).compactMap { i in
            let text = String(cString: whisper_full_get_segment_text(ctx, i)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("["), !text.hasPrefix("(") else { return nil } // [BLANK_AUDIO], (music)…
            let start = Double(whisper_full_get_segment_t0(ctx, i)) / 100
            let end = max(start, Double(whisper_full_get_segment_t1(ctx, i)) / 100)
            let parts = speech.filter { $0.lowerBound < end && $0.upperBound > start }.map { $0.clamped(to: start ... end) }
            return Segment(start: start, end: end, text: text, speech: parts.isEmpty ? [start ... end] : parts)
        }
    }

    /// Loads every track in a recording folder as 16 kHz mono and sums them. With `findSpeakers`,
    /// also returns when the system track was active, for telling speakers apart.
    static func loadMixed(_ directory: URL, findSpeakers: Bool) throws -> (samples: [Float], system: SystemActivity?) {
        var mix = [Float]()
        var system: SystemActivity?
        for name in ["mic.caf", "system.caf"] {
            let url = directory.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let track = try load(url)
            if findSpeakers, name == "system.caf" { system = SystemActivity(track) }
            if track.count > mix.count { mix += [Float](repeating: 0, count: track.count - mix.count) }
            for i in track.indices { mix[i] += track[i] }
        }
        for i in mix.indices { mix[i] = min(1, max(-1, mix[i])) }
        return (mix, system)
    }

    private static func load(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw RecorderError("Unsupported audio format in \(url.lastPathComponent).")
        }
        converter.downmix = true
        let chunk: AVAudioFrameCount = 65_536
        let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk)!
        let ratio = sampleRate / file.processingFormat.sampleRate
        let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(chunk) * ratio) + 1024)!

        var samples = [Float]()
        samples.reserveCapacity(Int(Double(file.length) * ratio))
        var finished = false
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if !finished {
                    do { try file.read(into: input, frameCount: chunk) } catch { input.frameLength = 0 }
                    finished = input.frameLength == 0
                }
                inputStatus.pointee = finished ? .endOfStream : .haveData
                return finished ? nil : input
            }
            if let error { throw error }
            samples.append(contentsOf: UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
            if status == .endOfStream || status == .error || (finished && output.frameLength == 0) { break }
        }
        return samples
    }

    /// Saves 16 kHz mono samples as a compact AAC .m4a file.
    static func exportAudio(_ samples: [Float], to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let chunk = 1 << 16
        for start in stride(from: 0, to: samples.count, by: chunk) {
            let count = min(chunk, samples.count - start)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count))!
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { src in
                buffer.floatChannelData![0].update(from: src.baseAddress! + start, count: count)
            }
            try file.write(from: buffer)
        }
        file.close()
    }
}
