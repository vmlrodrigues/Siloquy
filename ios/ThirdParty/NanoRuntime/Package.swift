// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "NanoRuntime", platforms: [.iOS(.v26)],
    products: [.library(name: "NanoRuntime", targets: ["NanoRuntime"])],
    targets: [.target(name: "NanoRuntime")])
