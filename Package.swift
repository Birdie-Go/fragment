// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FragmentRules",
    platforms: [.macOS(.v13)],
    products: [.library(name: "FragmentRules", targets: ["FragmentRules"])],
    targets: [
        .target(name: "FragmentRules", path: "Fragment/Domain"),
        .testTarget(name: "FragmentRulesTests", dependencies: ["FragmentRules"], path: "Tests")
    ]
)
