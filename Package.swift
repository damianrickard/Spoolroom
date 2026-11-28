// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Spoolroom",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Spoolroom", targets: ["Spoolroom"])],
    targets: [.executableTarget(name: "Spoolroom", path: "Native")]
)
