# Move Games iOS

An iOS and iPadOS app with camera-based, full-body motion games, in the spirit of Nex Playground. Players stand in front of their iPhone or iPad, and the front camera tracks their body so they can play by moving: jumping, dodging, reaching and dancing.

## Status

Early planning. No app code yet.

## Planned approach

- **Platform:** iOS / iPadOS, Swift and SwiftUI
- **Body tracking:** Apple Vision (`VNDetectHumanBodyPoseRequest`, 2D and 3D body pose) on the front camera, with AVFoundation for capture
- **Rendering:** SpriteKit or RealityKit for game scenes
- **Big screen:** AirPlay to a TV, so the device can sit by the TV while players move in the room

## Getting started

Requirements will be added once the Xcode project is created (expected: latest Xcode, a physical device with a front camera, since the simulator has no camera feed).
