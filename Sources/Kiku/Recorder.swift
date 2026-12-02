import AVFoundation
import CoreAudio

/// Records the microphone and all system audio into two CAF files inside `directory`.
/// Each track is padded with leading silence so both start at the same instant,
/// which lets them be mixed sample-for-sample later. CAF stays readable even if the
/// app is killed mid-recording, so unfinished sessions can be recovered.
final class Recorder {
    let directory: URL
    private let engine = AVAudioEngine()
    private let tap = SystemAudioTap()
    private var micWriter: TrackWriter?
    private var systemWriter: TrackWriter?

    init(directory: URL) { self.directory = directory }

    func start() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let startHost = mach_absolute_time()

        let input = engine.inputNode
        let micFormat = input.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0 else { throw RecorderError("No microphone available.") }
        let mic = try TrackWriter(url: directory.appending(path: "mic.caf"), format: micFormat, startHost: startHost)
        micWriter = mic
        input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, time in
            mic.write(buffer, hostTime: time.hostTime)
        }
        try engine.start()

        do {
            try tap.start { [weak self] format in
                guard let self else { return nil }
                let writer = try? TrackWriter(url: self.directory.appending(path: "system.caf"), format: format, startHost: startHost)
                self.systemWriter = writer
                return writer
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        tap.stop()
        micWriter?.close()
        systemWriter?.close()
        micWriter = nil
        systemWriter = nil
    }
}

struct RecorderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

final class TrackWriter {
    private var file: AVAudioFile?
    private let startHost: UInt64
    private var started = false

    init(url: URL, format: AVAudioFormat, startHost: UInt64) throws {
        file = try AVAudioFile(forWriting: url, settings: format.settings,
                               commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        self.startHost = startHost
    }

    func write(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) {
        guard let file else { return }
        if !started {
            started = true
            let delay = hostTime > startHost ? AVAudioTime.seconds(forHostTime: hostTime - startHost) : 0
            let frames = AVAudioFrameCount(delay * buffer.format.sampleRate)
            if frames > 0, let silence = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: frames) {
                silence.frameLength = frames // freshly allocated buffers are zero-filled
                try? file.write(from: silence)
            }
        }
        try? file.write(from: buffer)
    }

    func close() {
        file?.close()
        file = nil
    }
}

/// Captures everything the Mac plays (Zoom, Meet, Teams, …) with a Core Audio process tap.
/// Needs only the "System Audio Recording" permission, not Screen Recording.
final class SystemAudioTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "system-audio-tap", qos: .userInitiated)

    /// `makeWriter` is called once with the tap's format.
    func start(makeWriter: (AVAudioFormat) -> TrackWriter?) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tapID), "create audio tap")

        var asbd = AudioStreamBasicDescription()
        try getProperty(tapID, kAudioTapPropertyFormat, &asbd)
        guard var format = AVAudioFormat(streamDescription: &asbd) else { throw RecorderError("Unsupported system audio format.") }

        var outputID = AudioObjectID(kAudioObjectUnknown)
        try getProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, &outputID)
        var uidRef: Unmanaged<CFString>?
        try getProperty(outputID, kAudioDevicePropertyDeviceUID, &uidRef)
        guard let outputUID = uidRef?.takeRetainedValue() else { throw RecorderError("No audio output device.") }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Kiku System Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create aggregate device")

        // Buffers arrive at the aggregate device's rate, which follows the output device (e.g. 44.1 kHz
        // MacBook speakers) and can differ from the tap's reported rate. Labelling them with the wrong
        // rate stretches the track and makes it drift away from the microphone.
        var deviceRate = Float64(0)
        try getProperty(aggregateID, kAudioDevicePropertyNominalSampleRate, &deviceRate)
        if deviceRate > 0, deviceRate != asbd.mSampleRate {
            asbd.mSampleRate = deviceRate
            guard let corrected = AVAudioFormat(streamDescription: &asbd) else { throw RecorderError("Unsupported system audio format.") }
            format = corrected
        }

        guard let writer = makeWriter(format) else { throw RecorderError("Could not create system audio file.") }
        // The tap's buffers come after any input streams of the output device, so take the trailing ones.
        let needed = format.isInterleaved ? 1 : Int(format.channelCount)
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, inputTime, _, _ in
            let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard all.count >= needed else { return }
            let list = AudioBufferList.allocate(maximumBuffers: needed)
            defer { free(list.unsafeMutablePointer) }
            for i in 0 ..< needed { list[i] = all[all.count - needed + i] }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
            writer.write(buffer, hostTime: inputTime.pointee.mHostTime)
        }, "create IO proc")
        try check(AudioDeviceStart(aggregateID, procID), "start system audio")
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        // Drain any in-flight callback before the caller closes the file.
        queue.sync {}
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private func getProperty<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        try check(status, "read audio property")
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw RecorderError("Could not \(what) (error \(status)).") }
    }
}
