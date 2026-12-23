// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "modaBar",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/ModaInnovation/ModaKit.git", revision: "0949b8ff445244ee7cddfbbdc356f95e483f29b9"),
    ],
    targets: [
        .executableTarget(
            name: "modaBar",
            dependencies: [
                .product(name: "ModaDesign", package: "ModaKit"),
                .product(name: "ModaAppCore", package: "ModaKit"),
                .product(name: "ModaDiagnostics", package: "ModaKit"),
                .product(name: "ModaUpdate", package: "ModaKit"),
                .product(name: "ModaHotKey", package: "ModaKit"),
                .product(name: "ModaPermissions", package: "ModaKit"),
            ],
            resources: [
                .process("../../Resources/en.lproj/Localizable.strings"),
            ]
        ),
        .testTarget(
            name: "modaBarTests",
            dependencies: [
                "modaBar",
                .product(name: "ModaDesign", package: "ModaKit"),
                .product(name: "ModaAppCore", package: "ModaKit"),
                .product(name: "ModaDiagnostics", package: "ModaKit"),
                .product(name: "ModaUpdate", package: "ModaKit"),
                .product(name: "ModaHotKey", package: "ModaKit"),
                .product(name: "ModaPermissions", package: "ModaKit"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
