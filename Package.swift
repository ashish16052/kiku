// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Kiku",
    platforms: [.macOS(.v15)],
    targets: [
        // Prebuilt whisper.cpp (Metal-enabled) from the official release.
        .binaryTarget(
            name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
            checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
        ),
        .executableTarget(
            name: "Kiku",
            dependencies: ["whisper"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
