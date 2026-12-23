// swift-tools-version:5.10
import PackageDescription

// Target names are neutral on purpose: the product name lives only in branding.env.
let package = Package(
    name: "SoundDisplay",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "MacApp", targets: ["MacApp"]),
        .executable(name: "gsd", targets: ["gsd"]),
    ],
    targets: [
        // Real-time audio processing in C (no allocation or locks on the audio thread).
        .target(name: "CAudioRender", path: "Sources/CAudioRender",
                linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("CoreAudio")]),
        // Declarations of macOS display functions that have no public header (as used by Crisp, MIT).
        .target(name: "CPrivate", path: "Sources/CPrivate",
                linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("IOKit"),
                                 .unsafeFlags(["-F/System/Library/PrivateFrameworks"]),
                                 .linkedFramework("DisplayServices"), .linkedFramework("CoreDisplay"),
                                 .linkedFramework("SkyLight")]),
        // Sound: devices, volumes, groups, taps, the processing engine, effects, presets logic. No UI.
        .target(name: "SoundCore", dependencies: ["CAudioRender"],
                linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox"),
                                 .linkedFramework("AVFoundation")]),
        // Displays: brightness (hardware, DDC/CI, software), modes, virtual displays. Low-level parts adapted from Crisp (MIT).
        .target(name: "DisplayCore", dependencies: ["CPrivate"]),
        // App state shared by the UI, the command line and automation: settings, presets, device guard, commands.
        // What the app and its command line say to each other (no frameworks beyond Foundation).
        .target(name: "ControlProtocol"),
        .target(name: "AppModel", dependencies: ["SoundCore", "DisplayCore", "ControlProtocol"]),
        .executableTarget(name: "MacApp", dependencies: ["AppModel"],
                          linkerSettings: [.linkedFramework("CoreMIDI"), .linkedFramework("ServiceManagement")]),
        // The command-line tool and MCP server: talks to the running app over a local socket.
        .executableTarget(name: "gsd", dependencies: ["ControlProtocol"]),
        .testTarget(name: "SoundCoreTests", dependencies: ["SoundCore"]),
        .testTarget(name: "AppModelTests", dependencies: ["AppModel"]),
        .testTarget(name: "DisplayCoreTests", dependencies: ["DisplayCore"]),
    ]
)
