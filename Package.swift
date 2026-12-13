// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Lidvero",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Lidvero",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Security"),
                .linkedFramework("Network"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("DiskArbitration"),
            ]
        )
    ]
)
