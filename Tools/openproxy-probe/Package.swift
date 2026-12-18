// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "openproxy-probe",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "openproxy-probe", path: "Sources")
    ]
)
