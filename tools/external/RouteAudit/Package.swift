// swift-tools-version: 6.0
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "RouteAudit", platforms: [.macOS("26.0")],
    dependencies: [.package(path: "../../../Packages/ExternalCore"), .package(path: "../../../Packages/PolicyCore")],
    targets: [
        .executableTarget(name: "RouteAudit", dependencies: ["ExternalCore", "PolicyCore"]),
        .testTarget(name: "RouteAuditTests", dependencies: ["RouteAudit", "ExternalCore", "PolicyCore"])
    ],
    swiftLanguageModes: [.v6]
)
