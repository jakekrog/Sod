// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sod",
    // JavaScriptCore is public on every Apple platform except watchOS, which
    // bounds where Sod can run. Not Linux either: no public JSC binding for
    // Swift there.
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
        .tvOS(.v15),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "Sod", targets: ["Sod"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.65.0"),
    ],
    targets: [
        .target(
            name: "Sod",
            path: "Sources/Sod"
        ),
        .testTarget(
            name: "SodTests",
            dependencies: ["Sod"],
            path: "Tests/SodTests",
            // zod.bundle.js, zod.bundle.version and schemas.bundle.js are
            // compiled from fixtures/*.ts by `sod-build` at build time, against
            // the Zod that `npm install` put in node_modules. The suite
            // exercises real bundler output, and no built Zod is committed.
            plugins: [.plugin(name: "SodTestFixtures")]
        ),
        // Not a product: consumers never see or run it.
        .plugin(
            name: "SodTestFixtures",
            capability: .buildTool(),
            path: "Plugins/SodTestFixtures"
        ),
    ]
)
