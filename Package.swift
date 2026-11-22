// swift-tools-version: 6.0
import PackageDescription

let speexPrefix = "/opt/homebrew/opt/speex"

let package = Package(
    name: "VoiceRemote",
    platforms: [.macOS("26.0")],
    targets: [
        // Shared, dependency-free parsing of PacketLogger lines, HCI ACL/L2CAP/ATT and Siri Remote frames.
        .target(name: "RemoteProtocol", swiftSettings: [.swiftLanguageMode(.v5)]),
        // Thin C shim over libspeex (statically linked, so the app does not need Homebrew at runtime).
        .target(
            name: "CSpeex",
            cSettings: [.unsafeFlags(["-I\(speexPrefix)/include"])],
            linkerSettings: [.unsafeFlags(["\(speexPrefix)/lib/libspeex.a"])]
        ),
        // Root daemon: runs Apple's PacketLogger and forwards only the remote's frames to a user socket.
        .executableTarget(name: "voiceremote-capture", dependencies: ["RemoteProtocol"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // The menu bar app.
        .executableTarget(name: "VoiceRemote", dependencies: ["RemoteProtocol", "CSpeex"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "selftest", dependencies: ["RemoteProtocol"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
