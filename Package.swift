// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Helm",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Helm", targets: ["Helm"]),
        .library(name: "HelmCore", targets: ["HelmCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
        .package(url: "https://github.com/httpswift/swifter", from: "1.5.0"),
        .package(url: "https://github.com/jpsim/Yams", from: "5.1.0"),
    ],
    targets: [
        // Pure logic + models. No SwiftUI/AppKit so it stays unit-testable.
        .target(
            name: "HelmCore",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The macOS app: SwiftUI views + the embedded SwiftTerm terminal.
        .executableTarget(
            name: "Helm",
            dependencies: [
                "HelmCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Swifter", package: "swifter"),
            ],
            resources: [
                .copy("Resources")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "HelmCoreTests",
            dependencies: ["HelmCore"],
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
