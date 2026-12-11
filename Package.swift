// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "OptionTalk", platforms: [.macOS("27.0")], products: [
    .executable(name: "OptionTalk", targets: ["OptionTalk"])
], targets: [
    .target(name: "BlaaaCompanionLink"),
    .testTarget(name: "BlaaaCompanionLinkTests", dependencies: ["BlaaaCompanionLink"]),
    .target(name: "OptionTalkCore"),
    .executableTarget(name: "OptionTalk", dependencies: ["OptionTalkCore", "BlaaaCompanionLink"]),
    .testTarget(name: "OptionTalkTests", dependencies: ["OptionTalk", "BlaaaCompanionLink"]),
    .testTarget(name: "OptionTalkCoreTests", dependencies: ["OptionTalkCore"])
], swiftLanguageModes: [.v5])
