// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "OptionTalk", platforms: [.macOS("27.0")], products: [
    .executable(name: "OptionTalk", targets: ["OptionTalk"])
], dependencies: [
    .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: [])
], targets: [
    .target(name: "BlaaaCompanionLink"),
    .testTarget(name: "BlaaaCompanionLinkTests", dependencies: ["BlaaaCompanionLink"]),
    .target(name: "OptionTalkCore"),
    .executableTarget(name: "OptionTalk", dependencies: [
        "OptionTalkCore", "BlaaaCompanionLink", .product(name: "FluidAudio", package: "FluidAudio")
    ]),
    .testTarget(name: "OptionTalkTests", dependencies: ["OptionTalk", "BlaaaCompanionLink"]),
    .testTarget(name: "OptionTalkCoreTests", dependencies: ["OptionTalkCore"])
], swiftLanguageModes: [.v5])
