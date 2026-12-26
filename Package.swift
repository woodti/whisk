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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "WhiskCore", path: "Sources/WhiskCore"),
        .executableTarget(
            name: "Whisk",
            dependencies: ["WhiskCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Whisk",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .executableTarget(name: "WhiskCLI", dependencies: ["WhiskCore"], path: "Sources/WhiskCLI"),
        .testTarget(name: "WhiskCoreTests", dependencies: ["WhiskCore"], path: "Tests/WhiskCoreTests"),
    ]
)
