// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PiAgentSwift",
    platforms: [
        .iOS(.v16),
        .macOS(.v13), // 便于在命令行 demo 里验证
    ],
    products: [
        .library(name: "PiAgentKit", targets: ["PiAgentKit"]),
        .executable(name: "PiAgentDemo", targets: ["PiAgentDemo"]),
    ],
    targets: [
        .target(
            name: "PiAgentKit",
            dependencies: ["LlamaFramework"]
        ),
        .executableTarget(
            name: "PiAgentDemo",
            dependencies: ["PiAgentKit"]
        ),
        .binaryTarget(
            name: "LlamaFramework",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b10087/llama-b10087-xcframework.zip",
            checksum: "ea28e09d542f025686aec47df1b3312c2510f7ed884c476743ab76c31c924005"
        ),
        .testTarget(
            name: "PiAgentKitTests",
            dependencies: ["PiAgentKit"]
        ),
    ]
)
