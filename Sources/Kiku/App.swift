import AVFoundation
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@main
struct KikuApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            if model.recorder != nil {
                Image(systemName: "stop.circle.fill")
            } else if let progress = model.progress {
                // Live progress lives here, not in the menu: changing menu items rebuilds the open menu.
                Label { Text("\(progress)%") } icon: { Image(nsImage: Self.menuIcon) }.labelStyle(.titleAndIcon)
            } else {
                Image(nsImage: Self.menuIcon)
            }
        }
    }

    /// The Kiku mark as a template image, so macOS tints it for light/dark menu bars.
    private static let menuIcon: NSImage = {
        let image = NSImage(named: "MenuIcon") ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)!
        image.isTemplate = true
        image.accessibilityDescription = "Kiku"
        return image
    }()
}

struct MenuContent: View {
    @Bindable var model: AppModel

    var body: some View {
        if let status = model.status {
            Text(model.progress.map { "\(status) (\($0)%)" } ?? status)
            Divider()
        }
        // Shown for discoverability; the system-wide hot key does the work, even with the menu closed.
        Button(model.recorder == nil ? "Start Recording" : "Stop Recording" + (model.elapsed.map { " (\($0))" } ?? "")) { model.toggleRecording() }
            .keyboardShortcut(model.hasHotKey ? KeyboardShortcut("6", modifiers: [.command, .shift]) : nil)
        if let error = model.lastError { Text("⚠️ \(error)") }

        Divider()
        Button("Open Transcripts Folder") { model.openOutputFolder() }

        Divider()
        Menu("Settings") {
            Picker("Model", selection: $model.whisperModel) {
                ForEach(WhisperModel.allCases) { Text($0.title).tag($0) }
            }
            Picker("Language", selection: $model.language) {
                ForEach(AppModel.languages, id: \.code) { Text($0.name).tag($0.code) }
            }
            Toggle("Label Speakers in Calls", isOn: $model.labelSpeakers)
            Toggle("Keep Audio Recordings", isOn: $model.keepAudio)
            Toggle("Launch at Login", isOn: $model.launchAtLogin)
            Divider()
            Button("Change Transcripts Folder…") { model.chooseOutputFolder() }
        }
        Button("Check for Updates…") {
            NSWorkspace.shared.open(URL(string: "https://github.com/ashish16052/kiku/releases/latest")!)
        }
        Divider()
        Button("Quit Kiku") { model.quit() }
            .keyboardShortcut("q")
    }
}

@MainActor @Observable
final class AppModel {
    static let languages = [(code: "auto", name: "Auto-detect"), (code: "en", name: "English")]

    private(set) var recorder: Recorder?
    /// Time recorded so far, shown in the menu next to "Stop Recording" (not in the menu bar).
    private(set) var elapsed: String?
    private var startedAt: Date?
    private var timer: Timer?
    /// Phase shown in the menu ("Transcribing…"); changes only between phases.
    private(set) var status: String?
    /// 0–100, shown in the menu bar next to the icon.
    private(set) var progress: Int?
    private(set) var lastError: String?
    private var activity: NSObjectProtocol?
    private var queue: [URL] = []
    private var worker: Task<Void, Never>?
    private var download: (model: WhisperModel, task: Task<Void, Error>)?
    @ObservationIgnored private var hotKey: HotKey?

    var hasHotKey: Bool { hotKey != nil }

    var isBusy: Bool { worker != nil || download != nil }

    var whisperModel: WhisperModel {
        didSet { defaults.set(whisperModel.rawValue, forKey: "model"); prefetchModel() }
    }
    var language: String { didSet { defaults.set(language, forKey: "language") } }
    var labelSpeakers: Bool { didSet { defaults.set(labelSpeakers, forKey: "labelSpeakers") } }
    var keepAudio: Bool { didSet { defaults.set(keepAudio, forKey: "keepAudio") } }
    var outputFolder: URL { didSet { defaults.set(outputFolder.path, forKey: "outputFolder") } }
    var launchAtLogin: Bool {
        didSet {
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastError = "Launch at login: \(error.localizedDescription)"
            }
        }
    }

    private let defaults = UserDefaults.standard

    init() {
        whisperModel = WhisperModel(rawValue: defaults.string(forKey: "model") ?? "") ?? .turbo
        language = defaults.string(forKey: "language") ?? "auto"
        labelSpeakers = defaults.bool(forKey: "labelSpeakers") // off unless turned on
        keepAudio = defaults.bool(forKey: "keepAudio")
        outputFolder = defaults.string(forKey: "outputFolder").map { URL(filePath: $0) } ?? AppPaths.defaultOutput
        launchAtLogin = SMAppService.mainApp.status == .enabled
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recorder?.stop() }
        }
        // Lid close, Apple menu or timeout: a meeting doesn't survive sleep, so save what we have. (Posts on the workspace center.)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording() }
        }
        hotKey = HotKey(keyCode: kVK_ANSI_6, modifiers: cmdKey | shiftKey) { [weak self] in
            MainActor.assumeIsolated { self?.toggleRecording() }
        }
        prefetchModel()
        // Transcribe anything left over from a crash, quit-while-recording or earlier failure.
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: AppPaths.pending, includingPropertiesForKeys: nil)) ?? []
        leftovers.filter(\.hasDirectoryPath).sorted { $0.path < $1.path }.forEach(enqueue)
    }

    // MARK: Recording

    func startRecording() async {
        lastError = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            lastError = "Microphone access denied. Enable it in System Settings › Privacy & Security."
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            return
        }
        guard recorder == nil else { return }
        let name = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let recorder = Recorder(directory: AppPaths.pending.appending(path: name, directoryHint: .isDirectory))
        do {
            try recorder.start()
        } catch {
            try? FileManager.default.removeItem(at: recorder.directory)
            lastError = error.localizedDescription
            return
        }
        self.recorder = recorder
        startedAt = .now
        tick()
        // .common mode so it keeps firing while the menu is open (menu tracking pauses the default mode).
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
    }

    func toggleRecording() {
        if recorder == nil { Task { await startRecording() } } else { stopRecording() }
    }

    func stopRecording() {
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
        timer?.invalidate()
        elapsed = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        enqueue(recorder.directory)
    }

    private func tick() {
        guard let startedAt else { return }
        elapsed = Duration.seconds(Date.now.timeIntervalSince(startedAt)).formatted(.time(pattern: .hourMinuteSecond))
    }

    // MARK: Transcription

    private func enqueue(_ directory: URL) {
        guard !queue.contains(directory) else { return }
        queue.append(directory)
        guard worker == nil else { return }
        worker = Task {
            while !queue.isEmpty {
                let next = queue.removeFirst()
                await process(next)
            }
            worker = nil
            setStatus(nil)
        }
    }

    private func process(_ directory: URL) async {
        let model = whisperModel
        let language = language
        let labelSpeakers = labelSpeakers
        let keepAudio = keepAudio
        let output = outputFolder
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Transcribing a meeting")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        do {
            try await ensureModel(model)
            setStatus("Transcribing…")
            let name = directory.lastPathComponent
            let (markdown, audio) = try await Task.detached(priority: .userInitiated) { [weak self] in
                let (samples, system) = try Transcriber.loadMixed(directory, findSpeakers: labelSpeakers)
                let transcribed = try Transcriber.transcribe(samples, model: model.localURL, language: language) { p in
                    Task { @MainActor in self?.setProgress(p) }
                }
                let segments = system?.label(transcribed) ?? transcribed
                let duration = Double(samples.count) / Transcriber.sampleRate
                return (Self.markdown(name: name, duration: duration, model: model, segments: segments),
                        keepAudio ? samples : nil)
            }.value

            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let file = Self.uniqueURL(in: output, name: "\(name) Kiku", ext: "md")
            try markdown.write(to: file, atomically: true, encoding: .utf8)
            if let audio {
                try Transcriber.exportAudio(audio, to: file.deletingPathExtension().appendingPathExtension("m4a"))
            }
            try? FileManager.default.removeItem(at: directory)
        } catch {
            lastError = "\(directory.lastPathComponent): \(error.localizedDescription) It will be retried on next launch."
        }
    }

    private func ensureModel(_ model: WhisperModel) async throws {
        if model.isDownloaded { return }
        if let download, download.model == model { return try await download.task.value }
        setStatus("Downloading model…")
        let task = Task {
            try await model.download { p in
                Task { @MainActor [weak self] in self?.setProgress(p) }
            }
        }
        download = (model, task)
        defer { if download?.model == model { download = nil } }
        try await task.value
    }

    private func prefetchModel() {
        let model = whisperModel
        Task {
            do { try await ensureModel(model) } catch { lastError = error.localizedDescription }
            if worker == nil { setStatus(nil) }
        }
    }

    private func setStatus(_ text: String?) {
        status = text
        progress = nil
    }

    private func setProgress(_ fraction: Double) {
        let percent = Int(fraction * 100)
        guard status != nil, percent != progress else { return } // skip no-op updates; download reports very often
        progress = percent
    }

    nonisolated private static func markdown(name: String, duration: TimeInterval, model: WhisperModel, segments: [Segment]) -> String {
        let stamp: (TimeInterval) -> String = { Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 2))) }
        let date = name.prefix(10) // folder name is "yyyy-MM-dd HH-mm-ss"
        let time = name.dropFirst(11).prefix(5).replacingOccurrences(of: "-", with: ":")
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy-MM-dd"
        let day = parse.date(from: String(date)).map {
            parse.dateFormat = "d MMM yyyy"
            return parse.string(from: $0)
        } ?? String(date)
        let total = Int(duration.rounded())
        let length = total < 60 ? "\(total) sec"
            : total < 3600 ? "\(total / 60) min"
            : total % 3600 / 60 == 0 ? "\(total / 3600) h"
            : "\(total / 3600) h \(total % 3600 / 60) min"
        var text = """
        ---
        date: \(date)
        time: "\(time)"
        duration: "\(stamp(duration))"
        ---

        # \(day), \(time) · \(length)


        """
        text += segments.isEmpty
            ? "_No speech detected._\n"
            : segments.map { "**[\(stamp($0.start))]\($0.speaker.map { " \($0.rawValue):" } ?? "")** \($0.text)" }.joined(separator: "\n\n") + "\n"
        text += "\n---\n\n*Transcribed on-device with [Kiku](https://ashish16052.github.io/kiku) · Whisper \(model.name)*\n"
        return text
    }

    nonisolated private static func uniqueURL(in folder: URL, name: String, ext: String) -> URL {
        var url = folder.appending(path: "\(name).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        return url
    }

    // MARK: Misc

    func openOutputFolder() {
        try? FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(outputFolder)
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = outputFolder
        panel.prompt = "Choose"
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { outputFolder = url }
    }

    func quit() {
        stopRecording() // saved to Pending; transcribed on next launch if we quit before finishing
        NSApp.terminate(nil)
    }
}
