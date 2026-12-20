# Week 1: body tracking and remote-play camera check

This is the first task of the initial experiment plan. It answers two questions before any game is built:

1. Can an iPad track a player's full body smoothly enough for motion games?
2. Can tracking keep running during a FaceTime call (for remote play later)?

The `MoveTracker` test app does both. It draws a skeleton over each player, shows live frame rates, and logs every time the camera pauses or stalls.

## What you need

- A Mac with Xcode 16 or later, signed in with your Apple ID (Xcode > Settings > Accounts). A free Apple ID is enough to run on your own iPad; the paid developer account is only needed later for TestFlight.
- An iPad on iPadOS 17 or later, with a USB cable. The simulator has no camera, so it can't run this test.
- For the FaceTime check: a second iPad (or iPhone) on a different Apple ID, and someone to hold the call.

## Run the app on your iPad

1. Open `MoveTracker.swiftpm` in Xcode (double-click the folder in Finder).
2. Select the `MoveTracker` scheme and choose your iPad as the run destination.
3. In the project's Signing & Capabilities, pick your team. If Xcode says the bundle ID is taken, change `com.movegames.movetracker` in `Package.swift` to something of your own.
4. Press Run. The first time, the iPad may ask you to trust the developer in Settings > General > VPN & Device Management, and to turn on Developer Mode.
5. Allow camera access when asked.

You can also open the same folder in the Swift Playgrounds app on an iPad and run it there, with no Mac.

## Part 1: tracking test (about 1 hour)

Stand the iPad in landscape at roughly waist height, then step 6 to 8 feet back.

| Check | How | Pass mark |
|---|---|---|
| Skeleton lines up with your body | Wave, squat, jump | Lines stay on your limbs, not offset or mirrored wrong |
| Smooth frame rate | Watch **Tracking** in the top-left panel | 24 fps or more; ideally close to the camera rate |
| Full body visible | **Full body** says yes | Yes at 6 to 8 feet |
| Two players | Have a second person stand beside you | **Bodies** shows 2 and both skeletons draw |
| Lighting | Repeat in a dim room and with a window behind you | Note where it fails |
| Heat | Leave it running 10 minutes | Note any "System pressure" lines in the log |

Try the **60 fps camera** switch off and on, and note the tracking rate in each.

When done, tap **Copy report** and paste the text into the project thread.

## Part 2: FaceTime camera check (1 to 2 days, from the plan)

1. Start a FaceTime video call from your iPad to the second device.
2. Swipe up to go home so FaceTime shrinks to Picture in Picture, then open MoveTracker.
3. Write down what the other person sees: video keeps going, freezes, or shows "camera paused."
4. Watch MoveTracker: does the skeleton keep moving, and what does **Tracking** show? Open **Show log** and look for "Camera interrupted" or "No camera frames" lines.
5. Try Split View or Stage Manager with FaceTime and MoveTracker side by side, and note the same things.
6. If the **Multitasking camera** switch is available, turn it on and repeat steps 2 to 5. It will probably snap back to off: Apple only allows it for apps with a special entitlement (or video-calling apps), which we would have to request from Apple. Either result is useful to know.
7. Tap **Copy report** and paste it into the project thread, along with what the other person saw.

**Passes if** both FaceTime's video and the tracking stay smooth. If FaceTime pauses, the next step from the plan is a fallback where the app sends its own small video of the player between the two iPads; that is a separate build step and is not in this app yet.

## What the app logs

All of this stays on the iPad; nothing is sent anywhere.

- Camera and tracking frame rates, and Vision time per frame
- Camera interruptions and their reason (another app using the camera, several apps on screen, background, heat)
- Gaps of more than half a second with no camera frames
- App going to the background and back
- Heat and power pressure changes
