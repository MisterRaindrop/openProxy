// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "openproxy-cli",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../../Packages/OpenProxyCore")
    ],
    targets: [
        .executableTarget(
            name: "openproxy-cli",
            dependencies: [.product(name: "OpenProxyCore", package: "OpenProxyCore")],
            path: "Sources"
        )
    ]
)
