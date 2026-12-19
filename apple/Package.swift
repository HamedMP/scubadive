// swift-tools-version: 6.2
import PackageDescription

// The Mac host is built with swiftc. Package Clerk and its dependencies as
// a static library so signing stays with the existing distribution scripts.
let package = Package(
    name: "ScubadiveAccount",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ScubadiveAccount", type: .static, targets: ["ScubadiveAccount"])],
    dependencies: [.package(url: "https://github.com/clerk/clerk-ios.git", exact: "1.8.2")],
    targets: [
        .target(name: "ScubadiveAccount", dependencies: [
            .product(name: "ClerkKit", package: "clerk-ios"),
            .product(name: "ClerkKitUI", package: "clerk-ios")
        ], path: "Account")
    ]
)
