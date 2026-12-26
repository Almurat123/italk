// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RemoteAgent",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [.library(name: "RemoteAgent", targets: ["RemoteAgent"])],
    dependencies: [.package(path: "../AgentRuntime"), .package(url: "https://github.com/n0-computer/iroh-ffi.git", exact: "1.2.0")],
    targets: [
        .target(name: "RemoteAgent", dependencies: [.product(name: "AgentRuntime", package: "AgentRuntime"), .product(name: "IrohLib", package: "iroh-ffi")]),

    ]
)
