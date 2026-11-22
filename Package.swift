// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FragmentRules",
    products: [.library(name: "FragmentRules", targets: ["FragmentRules"])],
    targets: [
        .target(name: "FragmentRules", path: "Fragment/Domain"),
        .testTarget(name: "FragmentRulesTests", dependencies: ["FragmentRules"], path: "Tests")
    ]
)
