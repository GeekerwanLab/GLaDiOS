// swift-tools-version: 6.0
import PackageDescription

// DeckCore holds pure-Swift policy and data modules compiled directly into the
// iOS host target (Tools/Build/project.py) and tested on macOS via
// `@testable import DeckCore`. No external SwiftPM library product is exported.
let package = Package(
    name: "GLaDiOS",
    platforms: [.iOS(.v18), .macOS(.v14)],
    targets: [
        .systemLibrary(name: "DeckCompression", path: "Runtime/Files/DeckCompression"),
        .target(name: "DeckCore", dependencies: ["DeckCompression"], path: "Core"),
        .testTarget(name: "DeckTests", dependencies: ["DeckCore"], path: "Tests/Core")
    ]
)
