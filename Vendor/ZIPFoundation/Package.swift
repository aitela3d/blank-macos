// swift-tools-version:6.0
// Vendored ZIPFoundation 0.9.20 (MIT), sources unchanged. See LICENSE.
import PackageDescription

let package = Package(
    name: "ZIPFoundation",
    platforms: [.macOS("26.0")],
    products: [.library(name: "ZIPFoundation", targets: ["ZIPFoundation"])],
    targets: [.target(name: "ZIPFoundation")],
    swiftLanguageModes: [.v5]
)
