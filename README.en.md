# 3D-AI: an AI that lives in your room

[中文](README.md)

A spatial assistant for Apple Vision Pro. The AI becomes a small floating ball of light in your real room. It follows your hand, flies to where you point, decorates a Christmas tree with you, plays Chinese chess and a block-pulling game, and browses the web beside you.

It does not teach the AI 3D. It **draws the room as an ordinary Mac app**. An AI that can use a computer clicks buttons in that window, and things move in the headset.

Demo: [a 1:57 video on X](https://x.com/ez4yzs/status/2135007565201477898)

![The console main 3D view, showing a made-up example room](docs/images/console.png)

## What it does

- **Move**: come to you, go where you point, go to a named table, or keep following your hand.
- **Decorate**: Christmas trees (balls, lights, a star), picture frames, wreaths, clocks, Chinese knots, bunting.
- **Play**: Chinese chess, a block tower, balls, balloons and dice. You can pick things up with your hands.
- **Browse together**: a web panel in the headset that the AI can also see and use from the Mac.
- **Know the room**: scans walls, tables, seats, doors and windows, and can capture a 3D mesh of the room.

## Hardware

| Device | Needed? | Notes |
| --- | --- | --- |
| **Apple Vision Pro** | For the full experience | Developed on the first generation; needs visionOS 2 or later. Room scanning, hand tracking and grabbing work only on a real device. Without one, the visionOS simulator in Xcode shows the visuals. |
| **Mac** | Yes | Runs the console, the state server and the AI, and builds and installs the headset app. Developed on an Apple silicon Mac. The console needs macOS 14 or later; Skydive needs macOS 26 or later. |
| **Wi-Fi network** | Yes | The Mac and the Vision Pro must be on the same network and able to reach each other. Many guest and office networks block this. |
| **Microphone and speakers** | For talking to it | The Mac's own are fine. The voice comes from the Mac, not from the ball in the headset. |

No extra cameras, controllers, base stations or graphics card. There is no Meta Quest, PICO or Android XR version.

## Software and accounts

| Item | Needed? | What for |
| --- | --- | --- |
| [Xcode](https://developer.apple.com/xcode/) | Yes | Builds both apps. Developed with Xcode 27, with the visionOS platform installed. |
| [XcodeGen](https://github.com/yonaskolb/XcodeGen) | Yes | Generates the Xcode projects: `brew install xcodegen` |
| [Bun](https://bun.sh) | Yes | Runs the state server |
| Apple account | For a real device | Signs the headset app. Not needed for the simulator or the console. |
| Skydive in ChatGPT | For the AI to act by itself | The AI used during development. It is a paid feature; see [OpenAI's page](https://openai.com/index/meet-skydive/) for plans and limits. |
| [UxPlay](https://github.com/FDH2/UxPlay) | Optional | Mirrors what you see in the headset into the console, so the AI can see it too. See [agent/README.md](agent/README.md). |

**It works without Skydive.** The console is an ordinary window: click it yourself, or use another computer-use AI. To control the room from a program, send the WebSocket messages in [docs/protocol.md](docs/protocol.md).

## Quick start

### 1. Run it on the Mac (no headset)

```sh
git clone https://github.com/ericz-lab/spatial-assistant.git
cd spatial-assistant
bun install

cd macos
xcodegen generate
xcodebuild -project RoomConsole.xcodeproj -scheme RoomConsole \
  -destination 'platform=macOS' -derivedDataPath build build
open build/Build/Products/Debug/RoomConsole.app
```

The console starts the state server itself (port 4517). Click `Left` or `Up` under `Nudge` and the cursor moves in the room.

### 2. Install on Vision Pro

```sh
cd visionos
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
# edit Signing.local.xcconfig: your team id and bundle id prefix
xcodegen generate
open RoomHeadset.xcodeproj
```

Choose your Vision Pro in Xcode and click Run. In the app, enter the Mac's LAN IP, click `Connect`, then `Enter room` and `Scan room`. Details are in [visionos/README.md](visionos/README.md) (Chinese).

### 3. Connect the AI

Open Skydive, paste the English instructions from [agent/README.md](agent/README.md) into its Custom instructions, keep the console window visible, and start talking.

## How it works

| Part | Where | What it does |
| --- | --- | --- |
| State server | `server/`, `shared/` | Bun + TypeScript. The single source of truth: positions, rules and physics (Rapier). |
| Mac console | `macos/` | SwiftUI + SceneKit. The only interface the AI has to understand. |
| Headset app | `visionos/` | SwiftUI + RealityKit + ARKit. Draws things and reports your head and hands. |
| Shared logic | `visionos/RoomCore/` | A Swift package used by both apps. |
| AI instructions | `agent/` | The prompt and setup for Skydive; no code. |

A mouse click gives two numbers; a place in a room needs three. Here the AI mostly **picks targets** ("go to the table", "where I'm pointing", "a bit left") and the program works out the exact position. For anything else it falls back to a 2D grid of depth slices.

## Security and privacy

- **The state server has no login or encryption** and is open to the whole local network by default. Anyone on it can control the room and read the room mesh, pictures and browser frames. Run it only on a network you trust and never expose it to the internet.
- The room layout, scanned mesh and uploaded pictures stay in `data/` on your Mac, which git ignores. Do not attach those files to issues or pull requests: they hold your home's real dimensions.
- Skydive sees the whole Mac desktop. Close anything you do not want it to see.

## Limitations

- This is an experiment, not a product. Rules and conversions have automated tests; feel, frame rate and scan accuracy on a real device have not been measured systematically.
- The room is a single box. Scan again after moving furniture.
- visionOS does not give ordinary apps camera images, so the AI needs UxPlay mirroring to see real objects.
- The console is in English; `docs/` and the per-folder READMEs are in Chinese.

## Tests

```sh
bun test && bun run typecheck
cd visionos/RoomCore && swift test
```

## Credits

- Drawing the room as software for an AI to operate, and the look of the console, come from [Hank's demo](https://skydive.h4nk.com/). This is an independent implementation and uses none of Hank's code.
- Physics by [Rapier](https://rapier.rs/). Mirroring by [UxPlay](https://github.com/FDH2/UxPlay), which you install yourself; it is not included here.

Not affiliated with Apple or OpenAI. Names are trademarks of their owners.

## License

[MIT](LICENSE)
