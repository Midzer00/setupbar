// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "KVMHub",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        .target(
            name: "CHardware",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
            ]
        ),
        .target(name: "KVMHubShared"),
        .executableTarget(
            name: "KVMHubHelper",
            dependencies: ["CHardware", "KVMHubShared"],
            linkerSettings: [.linkedFramework("Security")]
        ),
        .executableTarget(
            name: "KVMHub",
            dependencies: ["CHardware", "KVMHubShared", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
