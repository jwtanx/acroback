// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Acroback",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Acroback", targets: ["Acroback"])],
    targets: [
        .target(name: "AcrobackTextCore"),
        .target(name: "AcrobackPDFFeatures", dependencies: ["AcrobackTextCore"]),
        .binaryTarget(
            name: "PDFiumFramework",
            url: "https://github.com/espresso3389/pdfium-xcframework/releases/download/v158.0.8125.0-20261029-150241-20261029-151327/PDFium-chromium-8125-20261029-151327.xcframework.zip",
            checksum: "b7d5dd0f025f523fb8f770414e0345a16f977fc5916dc554e5c6334647a3ff9d"
        ),
        .target(
            name: "AcrobackPDFiumBridge",
            dependencies: ["PDFiumFramework"],
            path: "Sources/AcrobackPDFiumBridge",
            publicHeadersPath: "include",
            linkerSettings: [.linkedFramework("PDFium")]
        ),
        .executableTarget(
            name: "Acroback",
            dependencies: ["AcrobackPDFiumBridge", "AcrobackTextCore", "AcrobackPDFFeatures"],
            path: "Sources/Acroback",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "AcrobackTextCoreTests",
            dependencies: ["Acroback", "AcrobackTextCore", "AcrobackPDFiumBridge", "AcrobackPDFFeatures"]
        )
    ]
)
