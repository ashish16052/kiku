import CryptoKit
import Foundation

/// Multilingual whisper.cpp models from huggingface.co/ggerganov/whisper.cpp, pinned by SHA-256.
enum WhisperModel: String, CaseIterable, Identifiable {
    case base = "ggml-base-q5_1"
    case small = "ggml-small-q5_1"
    case turbo = "ggml-large-v3-turbo-q5_0"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .base: "Base"
        case .small: "Small"
        case .turbo: "Large v3 Turbo"
        }
    }

    var title: String {
        switch self {
        case .base: "Base · fastest (60 MB)"
        case .small: "Small · balanced (190 MB)"
        case .turbo: "Large v3 Turbo · best (574 MB)"
        }
    }

    var sha256: String {
        switch self {
        case .base: "422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898"
        case .small: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
        case .turbo: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
        }
    }

    var remoteURL: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(rawValue).bin")! }
    var localURL: URL { AppPaths.models.appending(path: "\(rawValue).bin") }
    var isDownloaded: Bool { FileManager.default.fileExists(atPath: localURL.path) }

    /// Downloads and verifies the model. The file only appears at `localURL` once verified.
    func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        let temp = try await Self.fetch(remoteURL, progress: progress)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard try Self.sha256(of: temp) == sha256 else {
            throw RecorderError("The downloaded model was corrupted. Please try again.")
        }
        try FileManager.default.createDirectory(at: AppPaths.models, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: localURL)
        try FileManager.default.moveItem(at: temp, to: localURL)
    }

    private static func fetch(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: url) { temp, response, error in
                if let error { return continuation.resume(throwing: error) }
                guard let temp, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    return continuation.resume(throwing: RecorderError("Model download failed. Check your connection."))
                }
                // The system deletes `temp` when this handler returns, so move it first.
                let kept = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                do {
                    try FileManager.default.moveItem(at: temp, to: kept)
                    continuation.resume(returning: kept)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            observation = task.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
            task.resume()
        }
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 8 << 20), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum AppPaths {
    static let support = URL.applicationSupportDirectory.appending(path: "Kiku")
    static let models = support.appending(path: "Models")
    /// Raw recordings waiting for (or that failed) transcription.
    static let pending = support.appending(path: "Pending")
    static let defaultOutput = URL.documentsDirectory.appending(path: "Kiku")
}
