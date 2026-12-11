// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "OptionTalk", platforms: [.macOS("27.0")], products: [
    .executable(name: "OptionTalk", targets: ["OptionTalk"])
], targets: [
    .target(name: "OptionTalkCore"),
    .executableTarget(name: "OptionTalk", dependencies: ["OptionTalkCore"]),
    .testTarget(name: "OptionTalkCoreTests", dependencies: ["OptionTalkCore"]),
    .testTarget(name: "OptionTalkTests", dependencies: ["OptionTalk", "OptionTalkCore"])
], swiftLanguageModes: [.v5])
