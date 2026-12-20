# Move Games iOS

An iOS and iPadOS app with camera-based, full-body motion games, in the spirit of Nex Playground. Players stand in front of their iPhone or iPad, and the front camera tracks their body so they can play by moving: jumping, dodging, reaching and dancing.

## Status

Week 1 of the initial experiment: a body tracking test app, `MoveTracker.swiftpm`. See [docs/week1-tracking-check.md](docs/week1-tracking-check.md) for how to run it and what to test.

## Planned approach

- **Platform:** iOS / iPadOS, Swift and SwiftUI
- **Body tracking:** Apple Vision (`VNDetectHumanBodyPoseRequest`, 2D and 3D body pose) on the front camera, with AVFoundation for capture
- **Rendering:** SpriteKit or RealityKit for game scenes
- **Big screen:** AirPlay to a TV, so the device can sit by the TV while players move in the room

## Getting started

- Xcode 16 or later on a Mac, and an iPad or iPhone on iOS 17 or later (the simulator has no camera feed).
- Open `MoveTracker.swiftpm` in Xcode (or in Swift Playgrounds on an iPad), choose your signing team, and run on the device.
