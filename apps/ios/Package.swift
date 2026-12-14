// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CicadaIOS",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "CicadaClientCore", targets: ["CicadaClientCore"]),
        .library(name: "CicadaIOSUI", targets: ["CicadaIOSUI"]),
    ],
    targets: [
        .target(
            name: "CicadaClientCore"
        ),
        .target(
            name: "CicadaIOSUI",
            dependencies: ["CicadaClientCore"],
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "CicadaClientCoreTests",
            dependencies: ["CicadaClientCore"]
        ),
    ]
)
