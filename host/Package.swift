// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DictateFaber",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "Packages/FaberRuntime")
    ],
    targets: [
        .executableTarget(
            name: "DictateFaber",
            dependencies: [
                .product(name: "FaberRuntime", package: "FaberRuntime")
            ],
            path: "Sources/DictateApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
