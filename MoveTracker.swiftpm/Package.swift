// swift-tools-version: 5.9

// This is a Swift Playgrounds app package. Open it in Xcode on a Mac
// (double-click the MoveTracker.swiftpm folder) or in the Swift Playgrounds
// app on an iPad, then run it on a real iPad: the simulator has no camera.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "MoveTracker",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .iOSApplication(
            name: "MoveTracker",
            targets: ["AppModule"],
            bundleIdentifier: "com.movegames.movetracker",
            teamIdentifier: "",
            displayVersion: "0.1",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .gamepad),
            accentColor: .presetColor(.orange),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .landscapeRight,
                .landscapeLeft,
                .portrait
            ],
            capabilities: [
                .camera(purposeString: "MoveTracker uses the camera to follow your body while you play. The image is processed on this device and is never recorded or sent anywhere.")
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "."
        )
    ]
)
