// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "UglyNotch",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "UglyNotch", path: "Sources")]
)
