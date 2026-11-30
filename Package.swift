// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Snapr",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Snapr",
            path: "Sources/Snapr",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
