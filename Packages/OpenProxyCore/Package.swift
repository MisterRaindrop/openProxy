// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenProxyCore",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "OpenProxyCore",
            targets: ["OpenProxyCore"]
        )
    ],
    targets: [
        .target(
            name: "OpenProxyCore",
            path: "Sources/OpenProxyCore"
        ),
        .testTarget(
            name: "OpenProxyCoreTests",
            dependencies: ["OpenProxyCore"],
            path: "Tests/OpenProxyCoreTests"
        )
    ]
)
