// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TouchToCode",
    platforms: [.macOS(.v12)],
    targets: [
        // Everything that doesn't need AppKit: parsing, state, page model, sweep math, HTTP.
        .target(name: "TouchToCodeCore"),
        // The app: Touch Bar presenter (private DFRFoundation API) and menu bar item.
        .executableTarget(name: "TouchToCode", dependencies: ["TouchToCodeCore"]),
        .testTarget(
            name: "TouchToCodeCoreTests",
            dependencies: ["TouchToCodeCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
