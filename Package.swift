// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "EvenHosts",
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(name: "EvenHosts", path: "Sources/EvenHosts")
    ]
)
