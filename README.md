# 3D-AI：让 AI 走进你的房间

[English](README.en.md)

一个跑在 Apple Vision Pro 上的空间助手。AI 变成一个会飞的小光球，待在你的真实房间里：跟着你的手走，飞到你指的地方，陪你装饰圣诞树、下象棋、抽积木、看网页。

它没有教 AI 懂三维，而是**把房间画成一个普通的 Mac 软件**。会操作电脑的 AI 在这个窗口里点按钮，头显里的东西就跟着动。

![AI 操作控制台，状态服务同步到头显](docs/images/loop-zh.png)

演示视频：[X 上的 1 分 57 秒实拍](https://x.com/ez4yzs/status/2135012393185132987)

![控制台的 3D 主视图，图中是虚构的示例房间](docs/images/console.png)

## 能做什么

- **移动**：去你身边、去你指的地方、去某张桌子，或者一直跟着你的手。
- **布置**：圣诞树（挂球、挂灯、星星）、画框、花环、挂钟、中国结、福字、彩旗。
- **一起玩**：中国象棋、抽积木、球、气球、骰子。你可以直接伸手拿。
- **一起看网页**：头显里的浏览器面板，AI 在 Mac 上也能看到并操作。
- **认识房间**：自动扫描墙、桌子、座椅、门窗，也能取得房间的三维网格。

## 需要什么硬件

| 设备 | 是否必需 | 说明 |
| --- | --- | --- |
| **Apple Vision Pro** | 完整体验必需 | 在 1 代上开发，系统要 visionOS 2 或更高。扫描房间、手部追踪、抓东西只能在真机上用。没有真机时可以用 Xcode 自带的 visionOS 模拟器看画面。 |
| **Mac** | 必需 | 运行控制台、状态服务和 AI，也用来编译并安装头显 app。开发时用的是 Apple 芯片的 Mac。控制台要 macOS 14 或更高；用 Skydive 要 macOS 26 或更高。 |
| **Wi-Fi 局域网** | 必需 | Mac 和 Vision Pro 要连同一个网络，并且设备之间能互相访问。很多访客网络和公司网络不行。 |
| **麦克风和喇叭** | 语音对话必需 | 用 Mac 自带的就行。声音从 Mac 发出，不从头显里的光球发出。 |

不需要额外的摄像头、手柄、基站或独立显卡。目前没有 Meta Quest、PICO 或 Android XR 版本。

## 需要什么软件和账号

| 软件或账号 | 是否必需 | 用途 |
| --- | --- | --- |
| [Xcode](https://developer.apple.com/xcode/) | 必需 | 编译两个 app。开发时用的是 Xcode 27，要装 visionOS 平台组件。 |
| [XcodeGen](https://github.com/yonaskolb/XcodeGen) | 必需 | 生成 Xcode 工程：`brew install xcodegen` |
| [Bun](https://bun.sh) | 必需 | 运行状态服务 |
| Apple 账号 | 装到真机时必需 | 给头显 app 签名。只跑模拟器和控制台不需要。 |
| ChatGPT 的 Skydive | AI 自己操作时需要 | 开发时用的 AI。它是付费功能，套餐和额度以 [OpenAI 的说明](https://openai.com/index/meet-skydive/)为准。 |
| [UxPlay](https://github.com/FDH2/UxPlay) | 可选 | 把你在头显里看到的画面投到控制台，让 AI 也能看见。装法见 [agent/README.md](agent/README.md)。 |

**没有 Skydive 也能用**：控制台就是一个普通窗口，你可以自己点，也可以换成别的会操作电脑的 AI。想用程序直接控制，就按 [docs/protocol.md](docs/protocol.md) 发 WebSocket 消息。

## 快速开始

### 1. 先在 Mac 上跑起来（不需要头显）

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

控制台会自己启动状态服务（端口 4517）。点 `Nudge` 里的 `Left`、`Up`，光标就会在房间里移动。

### 2. 装到 Vision Pro

```sh
cd visionos
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
# 编辑 Signing.local.xcconfig，填自己的团队 id 和 bundle id 前缀
xcodegen generate
open RoomHeadset.xcodeproj
```

在 Xcode 里选你的 Vision Pro，点 Run。打开后填 Mac 的局域网 IP，点 `Connect`，再点 `Enter room` 和 `Scan room`。配对、权限和扫描的细节见 [visionos/README.md](visionos/README.md)。

### 3. 接上 AI

打开 Skydive，把 [agent/README.md](agent/README.md) 里"给 Skydive 的说明"贴进它的 Custom instructions，保持控制台窗口可见，然后直接说话。

## 怎么工作的

| 部分 | 位置 | 做什么 |
| --- | --- | --- |
| 状态服务 | `server/`、`shared/` | Bun + TypeScript。唯一的事实来源：位置、规则和物理（Rapier）都在这里算。 |
| Mac 控制台 | `macos/` | SwiftUI + SceneKit。AI 唯一需要看懂的界面。 |
| 头显 app | `visionos/` | SwiftUI + RealityKit + ARKit。画东西，回传头和手的位置。 |
| 共用逻辑 | `visionos/RoomCore/` | 两个 app 共用的 Swift 包。 |
| AI 的说明 | `agent/` | 给 Skydive 的提示词和接法，没有代码。 |

鼠标点击只有两个数，房间里的位置要三个数。这里的做法是**以选目标为主**：AI 点"去桌子""去我指的地方""往左一点"，由程序算出准确位置。到不了的点，再切到分层的二维方格去点。

更多细节：[通信协议和坐标](docs/protocol.md) · [控制台](macos/README.md) · [头显](visionos/README.md) · [开发约定](AGENTS.md)

## 安全和隐私

- **状态服务没有登录和加密**，默认对整个局域网开放。同一网络里的人能控制房间里的东西，也能读到房间网格、画框图片和浏览器画面。只在你信任的网络里运行，不要暴露到公网。
- 房间布局、扫描网格和上传的图片存在本机的 `data/`，它不进 git。提 issue 或 PR 时不要附上里面的文件，那是你家的真实尺寸。
- Skydive 会看到整个 Mac 桌面。开始前先关掉不想让它看到的窗口。

## 已知限制

- 这是一个实验项目，不是成品。规则和换算有自动测试，但真机上的手感、帧率和扫描精度没有系统测过。
- 房间只能是一个长方体，扫描后挪了家具要重新扫。
- visionOS 不向普通 app 开放摄像头画面，所以 AI 要靠 UxPlay 投屏才能看见真实物体。
- 控制台界面只有英文，`docs/` 和各目录的说明是中文。

## 测试

```sh
bun test && bun run typecheck
cd visionos/RoomCore && swift test
```

## 致谢

- 把房间画成软件给 AI 操作，这个想法和控制台的样子来自 [Hank 的演示](https://skydive.h4nk.com/)。本项目是独立实现，没有使用 Hank 的代码。
- 物理引擎是 [Rapier](https://rapier.rs/)，投屏用 [UxPlay](https://github.com/FDH2/UxPlay)（需自行安装，本仓库不包含）。

本项目与 Apple、OpenAI 无关，相关名称是各自公司的商标。

## 许可

[MIT](LICENSE)
