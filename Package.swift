// swift-tools-version: 6.0
import Foundation
import PackageDescription

// 命令行测试可复用已校验的本地归档，Xcode 默认使用官方二进制包。
let sparkle: Target
if let archive = ProcessInfo.processInfo.environment["MODABAR_SPARKLE_ARCHIVE"] {
    sparkle = .binaryTarget(name: "Sparkle", path: archive)
} else {
    sparkle = .binaryTarget(
        name: "Sparkle",
        url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
        checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
    )
}

let package = Package(
    name: "modaBar",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    targets: [
        sparkle,
        .executableTarget(name: "modaBar", dependencies: ["Sparkle"], resources: [
            .process("../../Resources/en.lproj/Localizable.strings"),
        ]),
        .testTarget(name: "modaBarTests", dependencies: ["modaBar"]),
    ],
    swiftLanguageModes: [.v5]
)
