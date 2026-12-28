// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "OptionTalk", defaultLocalization: "en", platforms: [.macOS("27.0")], products: [
    .executable(name: "OptionTalk", targets: ["OptionTalk"])
], dependencies: [
    .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: []),
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
], targets: [
    .target(name: "BlaaaCompanionLink"),
    .testTarget(name: "BlaaaCompanionLinkTests", dependencies: ["BlaaaCompanionLink"]),
    .target(name: "OptionTalkCore"),
    .target(name: "BlaaaLocalization", path: "Resources",
            exclude: ["Info.plist", "Blaaa.icns", "Blaaa.png", "Blaaa.svg",
                      "InstallerBackground.png", "InstallerBackground@2x.png", "Release.entitlements", "ThirdPartyNotices.txt"],
            resources: [.process("en.lproj"), .process("ko.lproj")]),
    .executableTarget(name: "OptionTalk", dependencies: [
        "OptionTalkCore", "BlaaaCompanionLink", "BlaaaLocalization",
        .product(name: "FluidAudio", package: "FluidAudio"),
        .product(name: "Sparkle", package: "Sparkle")
    ], linkerSettings: [
        .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
    ]),
    .testTarget(name: "OptionTalkTests", dependencies: ["OptionTalk", "BlaaaCompanionLink"]),
    .testTarget(name: "OptionTalkCoreTests", dependencies: ["OptionTalkCore"])
], swiftLanguageModes: [.v5])
