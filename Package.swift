// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Terminator",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TerminatorKit", targets: ["TerminatorKit"]),
        .executable(name: "Terminator", targets: ["Terminator"]),
        .executable(name: "term", targets: ["term"]),
        .executable(name: "terminator-awake", targets: ["terminator-awake"]),
    ],
    targets: [
        .target(
            name: "TerminatorKit",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(name: "Terminator", dependencies: ["TerminatorKit"]),
        .executableTarget(name: "term", dependencies: ["TerminatorKit"]),
        .executableTarget(name: "terminator-awake", dependencies: ["TerminatorKit"]),
        .testTarget(
            name: "TerminatorKitTests", dependencies: ["TerminatorKit"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "CLITests", dependencies: ["TerminatorKit"]),
    ],
    swiftLanguageModes: [.v6]
)
