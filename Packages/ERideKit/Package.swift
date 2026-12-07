// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ERideKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "CKCP", targets: ["CKCP"]),
        .library(name: "ERideDomain", targets: ["ERideDomain"]),
        .library(name: "ERideRadio", targets: ["ERideRadio"]),
        .library(name: "ERideCore", targets: ["ERideCore"]),
        .library(name: "ERideRendering", targets: ["ERideRendering"]),
        .library(name: "ERideNavigation", targets: ["ERideNavigation"]),
        .library(name: "ERidePreviewServer", targets: ["ERidePreviewServer"]),
        .library(name: "PluginBatteryANTBMS", targets: ["PluginBatteryANTBMS"]),
        .library(name: "PluginBatteryDalyBMS", targets: ["PluginBatteryDalyBMS"]),
        .library(name: "PluginBatteryJKBMS", targets: ["PluginBatteryJKBMS"]),
        .library(name: "PluginControllerFarDriver", targets: ["PluginControllerFarDriver"]),
        .library(name: "PluginControllerLingbo", targets: ["PluginControllerLingbo"]),
        .library(name: "PluginVehicleNinebot", targets: ["PluginVehicleNinebot"]),
        .library(name: "PluginVehicleM365", targets: ["PluginVehicleM365"]),
        .library(name: "PluginVehicleOpenCAN", targets: ["PluginVehicleOpenCAN"]),
        .library(name: "PluginDisplayNinebot", targets: ["PluginDisplayNinebot"]),
        .library(name: "PluginDisplayZeeho", targets: ["PluginDisplayZeeho"]),
        .library(name: "PluginDisplayOpenCast", targets: ["PluginDisplayOpenCast"])
    ],
    targets: [
        .target(
            name: "CKCP",
            path: "Sources/CKCP",
            resources: [
                .copy("KCP-LICENSE.txt")
            ],
            publicHeadersPath: "include"
        ),
        .target(
            name: "ERideDomain"
        ),
        .target(
            name: "ERideRadio",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERideCore",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERideRendering",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERideNavigation",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "ERidePreviewServer",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryANTBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryDalyBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginBatteryJKBMS",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerFarDriver",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginControllerLingbo",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginVehicleNinebot",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginVehicleM365",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginVehicleOpenCAN",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginDisplayNinebot",
            dependencies: ["ERideDomain", "CKCP"]
        ),
        .target(
            name: "PluginDisplayZeeho",
            dependencies: ["ERideDomain"]
        ),
        .target(
            name: "PluginDisplayOpenCast",
            dependencies: ["ERideDomain"]
        ),
        .testTarget(
            name: "ERideDomainTests",
            dependencies: ["ERideDomain"]
        ),
        .testTarget(
            name: "ERideRadioTests",
            dependencies: ["ERideRadio", "ERideDomain"]
        ),
        .testTarget(
            name: "ERideCoreTests",
            dependencies: ["ERideCore", "ERideDomain"]
        ),
        .testTarget(
            name: "ERideRenderingTests",
            dependencies: ["ERideRendering", "ERideDomain"]
        ),
        .testTarget(
            name: "ERideNavigationTests",
            dependencies: ["ERideNavigation", "ERideDomain"]
        ),
        .testTarget(
            name: "ERidePreviewServerTests",
            dependencies: ["ERidePreviewServer", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryANTBMSTests",
            dependencies: ["PluginBatteryANTBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryDalyBMSTests",
            dependencies: ["PluginBatteryDalyBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginBatteryJKBMSTests",
            dependencies: ["PluginBatteryJKBMS", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerFarDriverTests",
            dependencies: ["PluginControllerFarDriver", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginControllerLingboTests",
            dependencies: ["PluginControllerLingbo", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginVehicleNinebotTests",
            dependencies: ["PluginVehicleNinebot", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginVehicleM365Tests",
            dependencies: ["PluginVehicleM365", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginVehicleOpenCANTests",
            dependencies: ["PluginVehicleOpenCAN", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginDisplayNinebotTests",
            dependencies: ["PluginDisplayNinebot", "ERideDomain", "CKCP"]
        ),
        .testTarget(
            name: "PluginDisplayZeehoTests",
            dependencies: ["PluginDisplayZeeho", "ERideDomain"]
        ),
        .testTarget(
            name: "PluginDisplayOpenCastTests",
            dependencies: ["PluginDisplayOpenCast", "ERideDomain"]
        )
    ]
)
