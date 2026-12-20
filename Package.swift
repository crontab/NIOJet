// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "NIOJet",

    platforms: [
        .macOS(.v15)
    ],

    products: [
        .library(name: "NIOJet", targets: ["NIOJet"]),
        .library(name: "MySQLNIOEx", targets: ["MySQLNIOEx"]),
    ],

    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.101.3"),
        .package(url: "https://github.com/apple/swift-nio-extras.git", from: "1.29.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.4"),
        .package(url: "https://github.com/vapor/async-kit.git", from: "1.21.0"),
        .package(url: "https://github.com/vapor/mysql-nio.git", from: "1.8.0"),
    ],

    targets: [
        .target(
            name: "NIOJet",
            dependencies: [
                .product(name: "NIO", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "NIOExtras", package: "swift-nio-extras"),
                .product(name: "Logging", package: "swift-log"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),

        .target(
            name: "MySQLNIOEx",
            dependencies: [
                .product(name: "MySQLNIO", package: "mysql-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "AsyncKit", package: "async-kit"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),

        .executableTarget(
            name: "NIOJetDemo",
            dependencies: [
                "NIOJet",
                "MySQLNIOEx"
            ],
            exclude: ["demo-init.sql"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
