// swift-tools-version: 5.9
// Ghost Milk: wraps the PrismML llama.cpp XCFramework as an importable module.
import PackageDescription

let package = Package(
    name: "LlamaKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "llama", targets: ["llama"])
    ],
    targets: [
        .binaryTarget(
            name: "llama",
            path: "llama.xcframework"
        )
    ]
)
