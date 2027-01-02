// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SwiftSoup",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
    ],
    products: [
        .library(name: "SwiftSoup", targets: ["SwiftSoup"]),
    ],
    targets: [
        .target(
            name: "SwiftSoup",
            path: "Sources",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
