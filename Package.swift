// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DiskGuard",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DiskGuard", targets: ["DiskGuard"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0")
    ],
    targets: [
        .executableTarget(name: "DiskGuard", dependencies: [
            .product(name: "Sparkle", package: "Sparkle")
        ], swiftSettings: [
            .swiftLanguageMode(.v5)
        ], linkerSettings: [
            // Sparkle.framework is copied to Contents/Frameworks by scripts/package-app.sh.
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
        ])
    ]
)
