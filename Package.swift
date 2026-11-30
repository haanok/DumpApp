// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DumpApp",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "DumpApp",
            path: "Sources/DumpApp",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
