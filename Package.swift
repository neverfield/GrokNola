// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "GrokNotes",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .watchOS(.v10),
    ],
    products: [
        .library(name: "GrokNotesCore", targets: ["GrokNotesCore"]),
        .executable(name: "GrokNotes", targets: ["GrokNotes"]),
    ],
    targets: [
        .target(name: "GrokNotesCore", path: "Sources/GrokNotesCore"),
        .executableTarget(
            name: "GrokNotes",
            dependencies: ["GrokNotesCore"],
            path: "Sources/GrokNotes"
        ),
        .testTarget(
            name: "GrokNotesCoreTests",
            dependencies: ["GrokNotesCore"],
            path: "Tests/GrokNotesCoreTests"
        ),
        .testTarget(
            name: "GrokNotesTests",
            dependencies: ["GrokNotesCore", "GrokNotes"],
            path: "Tests/GrokNotesTests"
        ),
    ]
)
