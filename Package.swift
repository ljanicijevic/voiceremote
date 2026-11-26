// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoiceRemote",
    platforms: [.macOS("26.0")],
    targets: [
        // Shared, dependency-free parsing of PacketLogger lines, HCI ACL/L2CAP/ATT and Siri Remote frames.
        .target(name: "RemoteProtocol", swiftSettings: [.swiftLanguageMode(.v5)]),
        // The Speex 1.2.1 codec (bundled source, BSD licence; see Sources/CSpeex/libspeex) plus a thin shim.
        // Building needs only Apple's Command Line Tools: no Homebrew.
        .target(
            name: "CSpeex",
            exclude: ["libspeex/COPYING", "libspeex/README.md"],
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .headerSearchPath("libspeex"),
                .unsafeFlags(["-w"]),      // third-party code: don't flood the build with its warnings
            ]
        ),
        // Root daemon: runs Apple's PacketLogger and forwards only the remote's frames to a user socket.
        .executableTarget(name: "voiceremote-capture", dependencies: ["RemoteProtocol"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // The menu bar app.
        .executableTarget(name: "VoiceRemote", dependencies: ["RemoteProtocol", "CSpeex"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "selftest", dependencies: ["RemoteProtocol"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
