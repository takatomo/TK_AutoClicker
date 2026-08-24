// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "TKAutoClicker",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "TKAutoClicker", targets: ["TKAutoClicker"]),
    ],
    targets: [
        .target(
            name: "TKAutoClickerCore",
            path: "Sources/TKAutoClickerCore"
        ),
        .executableTarget(
            name: "TKAutoClicker",
            dependencies: ["TKAutoClickerCore"],
            path: "Sources/TKAutoClickerApp"
        ),
        .testTarget(
            name: "TKAutoClickerCoreTests",
            dependencies: ["TKAutoClickerCore"],
            path: "Tests/TKAutoClickerCoreTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
