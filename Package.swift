// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Whisk",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "WhiskCore", targets: ["WhiskCore"]),
        .executable(name: "Whisk", targets: ["Whisk"]),
        .executable(name: "whisk-cli", targets: ["WhiskCLI"]),
    ],
    targets: [
        .target(name: "WhiskCore", path: "Sources/WhiskCore"),
        .executableTarget(name: "Whisk", dependencies: ["WhiskCore"], path: "Sources/Whisk"),
        .executableTarget(name: "WhiskCLI", dependencies: ["WhiskCore"], path: "Sources/WhiskCLI"),
        .testTarget(name: "WhiskCoreTests", dependencies: ["WhiskCore"], path: "Tests/WhiskCoreTests"),
    ]
)
