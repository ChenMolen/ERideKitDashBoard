// swift-tools-version: 5.9
import PackageDescription

let erideKitProducts: [Target.Dependency] = [
    .product(name: "CKCP", package: "ERideKit"),
    .product(name: "ERideDomain", package: "ERideKit"),
    .product(name: "ERideRadio", package: "ERideKit"),
    .product(name: "ERideCore", package: "ERideKit"),
    .product(name: "ERideRendering", package: "ERideKit"),
    .product(name: "ERideNavigation", package: "ERideKit"),
    .product(name: "ERidePreviewServer", package: "ERideKit"),
    .product(name: "PluginBatteryANTBMS", package: "ERideKit"),
    .product(name: "PluginBatteryDalyBMS", package: "ERideKit"),
    .product(name: "PluginBatteryJKBMS", package: "ERideKit"),
    .product(name: "PluginControllerFarDriver", package: "ERideKit"),
    .product(name: "PluginControllerLingbo", package: "ERideKit"),
    .product(name: "PluginVehicleNinebot", package: "ERideKit"),
    .product(name: "PluginVehicleM365", package: "ERideKit"),
    .product(name: "PluginVehicleOpenCAN", package: "ERideKit"),
    .product(name: "PluginDisplayNinebot", package: "ERideKit"),
    .product(name: "PluginDisplayZeeho", package: "ERideKit"),
    .product(name: "PluginDisplayOpenCast", package: "ERideKit"),
]

let package = Package(
    name: "ERideKitE2ETests",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(
            name: "E2ETestSupport",
            targets: ["E2ETestSupport"]
        )
    ],
    dependencies: [
        .package(path: "../../Packages/ERideKit")
    ],
    targets: [
        .target(
            name: "E2ETestSupport",
            dependencies: erideKitProducts,
            path: "Sources/E2ETestSupport",
            resources: [
                .copy("Fixtures")
            ]
        ),
        .testTarget(
            name: "Tier1FeatureCoverageTests",
            dependencies: ["E2ETestSupport"] + erideKitProducts,
            path: "Tests/Tier1FeatureCoverageTests"
        ),
        .testTarget(
            name: "Tier2BoundaryAndErrorTests",
            dependencies: ["E2ETestSupport"] + erideKitProducts,
            path: "Tests/Tier2BoundaryAndErrorTests"
        ),
        .testTarget(
            name: "Tier3PairwiseIntegrationTests",
            dependencies: ["E2ETestSupport"] + erideKitProducts,
            path: "Tests/Tier3PairwiseIntegrationTests"
        ),
        .testTarget(
            name: "Tier4RealWorldScenariosTests",
            dependencies: ["E2ETestSupport"] + erideKitProducts,
            path: "Tests/Tier4RealWorldScenariosTests"
        ),
    ]
)
