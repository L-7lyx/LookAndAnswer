// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LookAndAnswer",
    platforms: [
        .macOS(.v15)
    ],
    targets: [
        .executableTarget(
            name: "LookAndAnswer",
            path: "Sources/LookAndAnswer",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LookAndAnswerTests",
            dependencies: ["LookAndAnswer"],
            path: "Tests/LookAndAnswerTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)