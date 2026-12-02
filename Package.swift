// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Acroback",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Acroback", targets: ["Acroback"])],
    targets: [
        .executableTarget(
            name: "Acroback",
            path: "Sources/Acroback",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
