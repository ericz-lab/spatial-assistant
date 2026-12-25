# Room Console（Mac 控制台 app）

原生 SwiftUI 的 macOS app。界面参考了 [Hank 演示](https://skydive.h4nk.com/)里的控制台 Slice：一个窗口、一张通用方格，没有为象棋等场景单独做的页面。AI 看这个窗口的截图、点它，就能在用户房间里移动光标、说话、摆东西、下棋、和用户玩抽积木、摆圣诞树挂球、开浏览器、扔球、摇骰子、往墙上挂画。移动光标以"目标"为主：侧栏的 `Go to`（我、我手指指的地方、每个地标、棋盘、积木塔、每棵圣诞树、每副骰子、浏览器面板）和 `Nudge`（按用户的视角往左右、上下、近远挪一步），再加跟随；放方块、棋盘、积木塔用侧栏的 `Place at cursor`。主区域默认是房间的 3D 视图（`3D`），AI 看它就知道光标、用户、家具和放进来的东西在哪。方格（`Front` 一次一层，`Top` 从上往下看）是兜底，也是右键菜单所在的地方：要点一个确切的点，或者用右键放树、球、骰子、挂饰、浏览器以及操作它们时，切到 `Front` 或 `Top`。

app 自己从不改状态：只发意图消息（协议见 `docs/protocol.md`），收到服务器的完整 `state` 快照再画。

## 生成、构建、运行

需要 Xcode（已用 Xcode 27 / macOS 27 SDK 验证）、XcodeGen（`brew install xcodegen`）和 bun。

```sh
cd macos
xcodegen generate                      # 生成 RoomConsole.xcodeproj（不进 git）
xcodebuild -project RoomConsole.xcodeproj -scheme RoomConsole \
  -destination 'platform=macOS' -derivedDataPath build build
open build/Build/Products/Debug/RoomConsole.app
```

也可以 `open RoomConsole.xcodeproj` 用 Xcode 跑。改了 `project.yml` 或增删源文件后要重新 `xcodegen generate`。

- 部署目标 macOS 14。签名是本机 ad-hoc（"Sign to Run Locally"，`CODE_SIGN_IDENTITY = -`），不需要开发者团队。
- 没有 App Sandbox（要启动 bun 子进程），也没开 Hardened Runtime。
- 依赖本地 Swift 包 `../visionos/RoomCore`（协议模型、层/视图/朝向换算、象棋规则、积木塔规则和状态文字，和头显 app 共用）。

## 服务器的启动方式（和 Slice 一样）

1. 启动时先请求 `http://127.0.0.1:<端口>/health`。有回应就直接用那台服务器，退出时**不**关它。
2. 没回应就在仓库根目录运行 `bun server/index.ts`（环境变量 `PORT=<端口>`），等 `/health` 回应（最多 10 秒）。这台是 app 自己启动的，退出 app（⌘Q，或对 app 进程 `kill`）时会关掉它。关掉时服务器先把还没写的房间布局和放的东西（`data/room-layout.json`、`data/room-scene.json`）写掉，所以重开 app 后圣诞树、方块、球、骰子、对局和积木塔都还在（见 `docs/protocol.md`"存盘"）。
3. 连接 `ws://localhost:<端口>/ws?role=console`，断线自动重连（1→5 秒退避）。
4. 窗口最上面一行用文字写状态：`Server: running (started by this app, pid …) · connected`、`Server: running (already on port 4517) · connecting…`、`Server: failed — <原因>`。失败时显示 bun 最后几行输出和 `Retry` 按钮。
5. app 的标准输出会打印 `RoomConsole: …` 日志和 `[bun] …`（子进程输出），从终端直接运行 `RoomConsole.app/Contents/MacOS/RoomConsole` 能看到。

### UserDefaults 键

用 `defaults write com.example.threedai.RoomConsole <键> <值>` 设置，或启动时加参数 `-<键> <值>`。

| 键 | 默认 | 作用 |
|---|---|---|
| `RepoPath` | Info.plist 的 `RoomRepoPath`（构建时填 `$(SRCROOT)/..`，即本仓库） | 仓库位置，里面要有 `server/index.ts` |
| `BunPath` | 依次找 `~/.bun/bin/bun`、`/opt/homebrew/bin/bun`、`/usr/local/bin/bun` | bun 可执行文件 |
| `ServerPort` | `4517` | 端口（探测、启动、WebSocket 都用它） |
| `UxPlayPath` | 依次找 `~/.local/bin/uxplay`、`/opt/homebrew/bin/uxplay`、`/usr/local/bin/uxplay` | `Headset view` 用的 UxPlay 可执行文件 |
| `HeadsetViewPort` | `4518` | UxPlay 把头显画面以 JPEG 帧写到 `127.0.0.1:<端口>`，面板从这里读 |
| `SnapshotPath` | 无 | 调试用：收到第一份状态后把窗口画成 `<值>-front.png` 和 `<值>-top.png`（进程内绘制，不需要屏幕录制权限；截这些图时主区域临时切到方格，因为这种截图画不出 SceneKit）。`SnapshotZoomBoard YES` 时 Top 图缩放到棋盘，`SnapshotZoomTree YES` 时两张图都缩放到圣诞树。`SnapshotBrowser YES` 时再自己开关浏览器面板（会改服务器状态，只对测试服务器用；画面要有头显，比如模拟器，连着同一个服务器、开着房间），把窗口的四种布局各写一张：`<值>-layout-none.png`（没有浏览器）、`<值>-layout-browser.png`（中间一栏是 `Browser view`）、`<值>-layout-headset-browser.png`（放大的 `Headset view` 在它上面）、`<值>-layout-headset.png`（浏览器关掉、只剩放大的 `Headset view`，这时画面必须已经丢掉，日志写 `picture gone`），再重新打开写 `<值>-layout-reopened.png`；每种布局的三栏宽度和画面像素写进日志。另写 `<值>-browser-page.jpg`（头显发来的最新画面）。`SnapshotBrowserURL <网址>` 让打开后先换到这个网址再截图。`SnapshotTreeView YES` 时再把第一棵树"从我站的地方看"画成 `<值>-treeview.png`，并把在那个视图和 Front 视图里右键树冠中部偏左会出现的菜单项写进日志（不点、不发消息）。`SnapshotThings YES` 时再写每副骰子的特写 `<值>-dice1-front.png` / `<值>-dice1-top.png`、后墙挂饰的特写 `<值>-decor-front.png`、3D 预览离屏渲染的 `<值>-3d-room.png`、`<值>-3d-back-wall.png`、`<值>-3d-floor.png`（窗口截图里 SceneKit 是空白的），并把右键在球、气球、骰子、画框、侧墙挂饰、空处和左边缘时的菜单（两个视图）连同那一点挂哪面墙写进日志（不点、不发消息）；`SnapshotPicture <文件>` 时先用控制台自己的转换和上传把这个文件放进第一个空画框（会改服务器状态，只对测试服务器用）。`SnapshotNoReceiver YES` 不启动 uxplay（对着测试服务器截图时用，免得多出一个 `Room View`）；有 `SnapshotPath` 时不读写记住的窗口位置；最后总会切回 `3D` 再写 `<值>-main3d.png`（整个窗口，3D 视图那块用同一场景、同一镜头预设离屏渲染后填进去）和 3D 主视图单独的 `<值>-3d-main-overview.png`、`<值>-3d-main-front.png`、`<值>-3d-main-above.png`、`<值>-3d-main-behind-you.png`（四个镜头预设，没有头显姿态时 `behind-you` 和 `overview` 一样），服务器有房间网格时先等它取回来（最多 10 秒，日志写网格状态行），这几张都画上网格，另写一张不带网格的 `<值>-3d-main-overview-nomesh.png`，并把每棵树、每副骰子和浏览器面板的 `Go to` 目标点写进日志；`SnapshotFit YES` 时再打开 `Fit landmarks to mesh` 面板（不点 Apply，不改服务器状态），把面板的每一行写进日志，选中第一个拆分的行（没有就第一个 big 的行），写 `<值>-fit.png`（整个窗口加 3D 视图）和带橙色盒子的 `<值>-fit-3d-overview.png`、`<值>-fit-3d-above.png`；`SnapshotQuit YES` 截完退出 |

窗口大小和位置自动记住（`NSWindow` 的 frame autosave，名字 `RoomConsoleMainWindow`），默认 1440×960，最小 1280×780（三栏都能用）。

## 界面

**三栏**，从左到右：主栏（下面说的顶栏、各条、3D 视图或方格、滑块，任何时候都至少占窗口宽度的一半）| 中间一栏（只在需要时出现，占窗口的 1/4）| 右侧栏（占窗口的 1/4）。

- 没有浏览器、`Headset view` 没放大：没有中间一栏，主栏占 3/4，`Headset view` 的小图在右侧栏最上面。
- 有浏览器面板（`state.browser`，AI 或用户打开的）：中间一栏出现，是 `Browser view`，主栏占 1/2。
- `Headset view` 放大：它从右侧栏挪到中间一栏。有浏览器时它在上面（16:9），`Browser view` 在下面占剩下的高度；没有浏览器时中间一栏只有它。`Shrink` 把它放回右侧栏。
- 浏览器关掉（控制台的 `Close Browser`、头显面板上的关闭、头显控制面板）时 `Browser view` 消失，最新画面也丢掉（服务器同时丢掉它存的那一帧）。
- 换布局只是把同一个 WKWebView 挪到新位置，不重新加载。
- 主栏里是 3D 视图还是方格都一样：中间一栏的 `Browser view` 和放大的 `Headset view` 照常出现。

**最上面**：服务器状态行；`3D | Front | Top` 切换（默认 `3D`）；只在 `Front` / `Top` 时显示 `Zoom to` 一排（缩放的是方格，不动光标；去地标用侧栏的 `Go to`）：`Whole room`、每个地标、有对局时 `Chessboard`、有积木塔时 `Tower`（在当前视图里放大到塔：Front 看侧面，Top 看占地，不动光标）、每棵圣诞树一个按钮，写树名（`Tree 1`、`Tree 2`…，点了方格换成"从我站的地方看"的那棵树，见下文；背后的 Front / Top 也放大到那棵树，用 `Front | Top` 切回时就是放大的方格）、每副骰子一个（`Dice 1`）、有浏览器面板时 `Browser`（在方格里放大到面板）。原来顶栏的地标按钮（点了去地标）挪进了侧栏的 `Go to`。凡是只有方格才有的操作，在 `3D` 时触发也会自己切到方格：骰子条的 `Zoom In`、`Zoom to Chessboard`（切到 `Top`）、其余缩放和树的视图（切到当前的 `Front` / `Top`，默认 `Front`）。

**象棋条**：只在有对局时出现。写着轮到谁（`Black to move (AI, here)` / `Red to move (You, headset)`）、将军/将死、最后一步 ICCS 记法和步数，按钮 `Undo Move`、`Reset Game`、`End Game`、`Rotate Board 90°`。

**积木塔条**：只在有积木塔时出现（`Block Tower`），只有文字，没有按钮（操作都在右键菜单里）。三行：
- 状态：RoomCore 的 `neutralStatusText`，如 `Tower: AI to move, 12 levels, 3 moves done, taken: human 2 · AI 1`、`Tower: human is holding block 5B, …`、`Tower: setting block 7A aside for the AI, …`、`Tower: settling after the human's move, …`、`Tower: fell — the AI wins, taken: human 3 · AI 2`、`Tower: no block left for the human to take — the AI wins, …`。最后的 `taken:` 是两人各抽走了几块。轮到谁且没有东西在动时后面加 ` (AI, here: right-click → Pull Block)` 或 ` (Human, headset — wait)`。
- 占位图：`Map, top first: L12 ABC · L11 A-C · L10 -B- · … · L1 ABC`。层从下往上数、从 1 开始，最上层写在最前；每层三个字符对应 A、B（中间）、C 槽位，`-` 是空槽，`*` 是正被拿着或移动的那块（还在它原来的位置上记）。抽走、放在一边的积木不算在占位图里（那格是 `-`），最上层永远是满的（它不能抽）。偶数层（L1、L3…）和奇数层方向交错。等宽字体，太长时换行。
- `Can take: 28 blocks on L1–L11 (not the top level, not a level's last block) · Last: human took 5B, put down beside the tower`（服务器摆过去的写 `set aside on the pile`）。可抽的规则：还在塔里、不在最高层、不是那层剩下的最后一块；正在动的那块不能抽。没有时写 `Can take: nothing`，还没走过时写 `Last: none`。

**圣诞树条**：只在有圣诞树时出现，每棵树两行（RoomCore `TreeState.summary` 和 `sidesText`），例如 `Tree 2: 0.60 m, on Table 2 at x 1.00, z 1.00 · lights on · 5 lights (3 warm, 2 red) · 18 balls (3 red, 3 gold, 3 silver, 3 blue, 3 green, 3 white) · star on`，下面 `Front half: 9 balls, 3 lights · back half: 9 balls, 2 lights (Top view shows all)`；最后一行 `2 trees · right-click a tree to decorate it`（满 6 棵时 `6 trees (the most) · …`）。站在哪写 `on the floor`、`on <台面名>`，台面没了时写 `at 0.72 m`；`lights` 后面是 `off` / `on` / `twinkle`（挂上的灯亮不亮）；没有灯时 `no lights`，没有球时 `no balls`。前后两半按球和灯的角度分（`cos(angle) ≥ 0` 是朝前的一半，也就是 Front 视图看得到的）。头显连着、有头的位置时第二行改成按用户站的方向分：`My side: 4 balls, 7 lights · far side: 6 balls, 7 lights (zoom to Tree 1 to see my side)`（`cos(angle − b) ≥ 0` 是用户这一面，`b` 是从树干到头的方位，见下文）。有手指着这棵树时多一行 `◎ Pointing at Tree 1: upper left, my side (right hand)`（放下手后 15 秒内写 `…, 6 s ago`）。

**从我站的地方看一棵树**（`TreeSideView.swift`，换算在 RoomCore `TreeSide.swift`）：点 `Zoom to` 里树的按钮后（只在 `Front` / `Top` 时有这一排），方格的位置换成这棵树的正视图，朝着头显用户：屏幕左边是用户的左边，上是上。标题 `Tree 1, seen from where I stand (I am 1.8 m away, to its back-left)`（方位按 45° 分成 front、front-right、right、back-right、back、back-left、left、front-left，指用户在树的哪边）；右上 `Back to Room Grid`（和 `Whole room`、切 `Front | Top` 一样回到方格）。下面两行：`My side: … (solid, right-click to hang here) · far side: … (faint, not clickable)` 和 `Left and right are as I see them (same as the Headset view) · up is up · lights on · star on`。画面两边写 `◀ my left` 和 `my right ▶`，底下是它立在什么上。用户这一面的球和灯照常画、能右键；另一面的只画淡的虚线圈，不能点。
- 换算：`b = atan2(head.x − base.x, −(head.z − base.z))`（和球的角度同一套约定）。球 `(angle, t)` 画在 `u = r(t)·sin(angle − b)`（米，正是用户的右边）、`y = y(t)`；`cos(angle − b) ≥ 0` 是用户这一面。右键点 `(u, y)`：`t` 由高度定，`angle = b + asin(u / r(t))`。`b = 0` 时就是 Front 视图的换算。
- 跟着人转：每次收到状态，`Tree.stableBearing` 只在头的方位离当前画面超过 10° 时才重新对准（取整到 5°），右键菜单开着时不动。头显没连上、还没有姿态或人站在树干上时 `b = 0`，标题写红字 `Tree 1: Headset not connected: showing the side facing the front of the room`（或 `Headset waiting for its pose`、`I am at its trunk`）。
- 有手指着这棵树时（服务器的 `targetTree`），树上画橙色圈和十字，旁边 `Right hand points here (upper left, my side)`，标题下多一行 `Pointing at Tree 1: … · right-click the tree → Hang … Where I Point`；指的点在另一面时圈是虚线。
- 右键：和方格上点树一样的各项（见下文），另加 `Back to Room Grid` 和撤销。

**骰子条**：只在有骰子时出现（绿色），每副一行（RoomCore `DiceSet.statusText`），如 `Dice 1: 4 4 1 3 6 = 18 · 5 dice on Table 1 at x 2.60, z 1.45`、`Dice 2: covered · 3 dice on the floor at x 1.60, z 0.90`、`rolling`、`shaking`，右边三个大按钮 `Shake`（揭开时灰）、`Lift Cup` / `Cover`、`Zoom In`；最后一行 `Dice round: Shake → Lift Cup → read the total here → Cover`。点数只在揭开、骰子停稳后写。

**球、气球和挂饰条**：有球、气球或挂饰时出现（黄色），只有文字：`Balls and balloons (8): Ball 1 Soccer Ball, on the floor, Layer 13 · …`（被拿着写 `held by the right hand`，气球写 `at the ceiling` / `in the air`）；`Wall decor (9): Frame 1 (back wall x 0.80, 1.50 m up, medium, gold, mat, picture 1600 × 1000) · …`；最近一次放图片的进度或失败（`Picture: uploading 412 KB, 1600 × 1000, for Frame 1…`、`Picture: Frame 1 now shows beach.jpg (1600 × 1000)`、红色的 `Picture failed for Frame 1: …`）；最后一行操作提示。

**浏览器条**：只在有浏览器面板时出现，一行文字（RoomCore `BrowserState.statusLine`），例如 `Browser: Google — https://www.google.com/ · panel 1.00 × 0.65 m at Layer 12, facing you`，后面加 `· read and click it in Browser view`。标题还没报上来时写 `(loading)`，网址超过 60 个字符截断；朝向在网页朝着头 45° 以内时写 `facing you`，否则写房间方向（`facing back left (away from you)`），没有头显姿态时只写房间方向（`facing front`）。

**Browser view**：有浏览器面板时中间一栏里**头显网页的实时画面**。只有一个浏览器，是头显里的 WKWebView（cookie、登录状态都在那边）；控制台没有自己的网页视图，只显示头显每秒最多三张的 JPEG 画面（约 960 像素宽，按网页的宽高比），点击、打字、滚动都转给头显的网页执行（协议见 `docs/protocol.md`"浏览器镜像"，逻辑在 `BrowserMirrorModel.swift` 和 RoomCore `BrowserMirror.swift`）。从上到下：标题行 `Browser view` 和 `Close Browser`；`Back`、`Forward`、`Reload`（只有图标，有无障碍标签，发 `browser.history`）、`URL or search` 输入框、`Go`；`Page: 标题 · 网址`（头显报上来的）；状态行，例如 `Live from headset · updated 0.4 s ago · page 1360 × 828`、`No picture yet: waiting for the headset …`、`No picture: headset not connected. The browser cannot be used until it is.`、`No new picture for 12 s: is the room still open in the headset?`（4 秒没有新画面时画面变淡）；画面；一行 `Click the picture to click the page; after clicking a field, type to type into it`（画面有键盘焦点时是 `Typing goes to the page (Esc to stop)`，画面外框变粗）；`Page Up` / `Page Down` 两个大按钮（各滚 0.85 屏）；`Text to type into the page` 输入框、`Type`、`Return`（把文字打进网页里有焦点的输入框，支持中文输入法，AI 用按钮比按键可靠）。
- 输入框（RoomCore `Browser.resolveAddress`，有测试）：`http://` / `https://` 开头的照用；`localhost`、IPv4 地址、`.local` 名字（可带端口和路径）前面加 `http://`；像 `apple.com`、`www.apple.com/mac`、`bbc.co.uk` 这样的域名（ASCII、结尾是两个字母或常见的 `com`、`org`、`dev` 等）前面加 `https://`；其余（有空格的、中文、`node.js` 这种像文件名的、单个词）都用 Google 搜：`https://www.google.com/search?q=…`（UTF-8 百分号编码，空格写 `+`）。按 `Go` 或回车发 `browser.navigate`，服务器广播后两边一起加载；输入框随后清空。
- 画面上：左键点一下发 `browser.click`（点的位置按画面换成网页视口里的比例），同时画面拿到键盘焦点；之后打的字发 `browser.type`，回车、删除、左右方向键发 `browser.key`，`⌘V` 把剪贴板文字发过去，`Esc` 交出焦点。键盘事件里的字直接发，不走输入法（打中文请用下面的输入框）。滚轮 / 触控板在画面上滚动发 `browser.wheel`（按画面高度换成屏数，最多每 50 毫秒一次）。打的字不写日志。
- 浏览器标识、cookie、登录都在头显那边（见 `visionos/README.md`）。
- 页面文字：AI 读的就是这张画面（截图），控制台不另外取网页文字。
- 面板关掉时这一栏消失，画面丢掉（见上面"三栏"）。

**提示行**：服务器拒绝时写 `Refused by server: <原因>`（如 `Illegal move: Horse cannot go b0 to b2`、`Nothing to undo`、积木塔的 `Not your turn: it is the human's turn`、`That block cannot be taken`、`A block is already moving`、`Game over`），选中棋子时写 `Selected: Black Horse 馬 at b9 · 2 legal moves · click a dot to move`，`3D` 时是 `3D view — move with Go to and Nudge, place with Place at cursor · Switch to Front or Top to right-click things or click an exact point`；`Front` / `Top` 时是 `Use Go to and Nudge first · Grid click (fallback): move the cursor to any point · Right-click: place things · Drag/scroll: pan · Pinch/⌘-scroll: zoom`（一行放不下时字号略缩）。

**3D 视图**（主区域默认）：SceneKit 画的整个房间，和侧栏的小 `3D preview` 同一套代码（`Preview3DView`，`large` 模式）：房间线框、浅色地面（不受光照，不会变成一块暗板；每 1 米一条淡线，四边写 `Front`、`Back`、`Left`、`Right`）、黑色光标球（上面写 `Cursor`，这是 AI 自己）、绿色头显球（写 `You`，这是用户）和一根带箭头的朝向线、地标的半透明绿盒子和名字、方块（带旋转）、棋盘、积木塔、圣诞树（树干、树冠、球、灯、星星和树名）、浏览器面板（半透明蓝板加 `Browser`）、球和气球、骰子（托盘、骰子、盅）、墙上挂饰（画框里是真的图片）、气泡文字。名字字签（`Cursor`、`You`、地标、棋盘、积木塔、树、浏览器、墙名、气泡）不管离镜头多远，在屏幕上都是同一个高度（大视图 17 点，小预览 12 点），画在所有东西上面（不会被网格的墙挡住）；每一帧按镜头重新算，互相重叠时按重要程度留一个、藏掉另一个：气泡 > `Cursor` > `You` > 棋盘、积木塔、树、浏览器 > 地标（大的优先）> `Front` > `Back`/`Left`/`Right`，同级时先出现的留下，结果是确定的（RoomCore 的 `LabelLayout`）。画在物体上的字（如挂饰上的"福"）仍按世界尺寸画。镜头预设都按房间盒子和视图的宽高比算出来（RoomCore 的 `CameraFit`：八个角都在画面里、留 8% 边，再把画面居中），所以细长的房间（比如 6.24 × 2.70 × 9.38 米）也整个框进来；窗口大小变了、用户还没拖过镜头时会重新框。默认镜头（`Reset view`）是俯视的四分之三角度：从右前方、高约 42° 往下看，前墙最近，屏幕左边大致是 `-x`。上面一排镜头按钮：`Reset view`（回到默认）、`From the front`（正前方高 20°，屏幕左边是 `-x`，和 `Front` 视图一致）、`From above`（正上方往下看，前墙在下，和 `Top` 视图一致）、`From behind you`（在用户头后 1.6 米、高 0.9 米处，朝用户面对的方向看；这个视角里不画用户自己的头球和 `You`，免得挡住镜头；没有头显姿态时灰掉，旁边写 `From behind you needs a headset pose`）。拖动旋转视角。
  - **房间网格**：头显扫描后上传了房间网格（见 `docs/protocol.md`"房间网格"）时，3D 视图和侧栏的小预览都把它画成浅灰色的实体：真实的墙、地面、沙发、柜子、床的形状（没有颜色，app 拿不到摄像头画面）。状态里的 `mesh.id` 变了，控制台就在后台取 `GET /mesh`、用 RoomCore 解码（`RoomMeshStore.swift`），做成一个 SceneKit 几何体：平滑法线、哑光浅灰（Lambert）、背面剔除（所以从房间外面看墙是透明的，能看进房间），场景里有一盏主光、一盏补光和环境光，各个面明暗不同。网格在其他东西下面，光标、`You`、地标、东西照样画在上面；有网格时地标只画绿色线框和名字（不画半透明的盒子），免得挡住真实家具。镜头按钮下面一行：`Room mesh` 勾选框（默认勾上，会记住）和状态文字：`Room mesh: 39,762 triangles, updated 21:04`、`Room mesh: loading 39,762 triangles…`、`Room mesh: none — scan the room in the headset`、`Room mesh: could not load (…)`（红字，10 秒后再试）。
  - **按网格校正地标**：`Room mesh` 勾选框右边是 `Fit landmarks to mesh` 按钮。网格还没取回时灰掉（没有网格时旁边的状态行已经写了原因；正在取或取不到时按钮旁写 `The room mesh is still loading` / `The room mesh could not be loaded (…)`）。点了以后主区域切到 3D，中间一栏换成校正面板（浏览器、放大的 `Headset view` 暂时让出来，`Close` 后回来）；再点一次（按钮变成 `Close fit panel`）或点面板的 `Close` 关掉。面板从上到下：一行总数（如 `6 landmarks: 2 small changes, 2 big changes, 2 with nothing to apply · 1 new surface`），`Apply all small changes (2)` 和 `Undo Last Placement (…)`（和侧栏同一个撤销），一行说明，然后每个地标一行：名字；标签 `small change`（绿）、`big change — check in the 3D view`（橙，手标的盒子后面加括号说明）或没有建议的原因（灰：`no mesh near it`、`no flat surface found`、`already matches the mesh`、`door — not fitted` 等）；改动 `top 0.35 → 0.35 m · moves 0.02 m · 1.20×0.65 → 1.25×0.66 m`（底变了时加 `bottom … m`）；支撑面积 `0.81 m² of flat mesh`；有建议的行右边一个 `Apply`。L 形这类不是长方形的顶会拆成几块：标签是 `big change — splits into 2 boxes (L shape) — check in the 3D view`，改动行写最大那块，下面每块一行 `+ Seat 1 B: 1.00×0.80 m, top 0.39 m (new landmark)`，再一行 `One Apply resizes Seat 1 and adds Seat 1 B · Undo takes them back one at a time, Seat 1 B first`；一个 `Apply` 把 `landmark.update` 和每块的 `landmark.add` 一起发出去。3D 视图里每块都画成橙色盒子并写名字（`Seat 1`、`Seat 1 B (new)`），高亮时一起变粗。最后 `Flat surfaces with no landmark` 下每个新台面一行和一个 `Add as Seat 2` 按钮。规则见 `docs/protocol.md`"按网格校正地标"，文字都是 RoomCore 的 `LandmarkFitText`（有 `swift test`）。面板开着时，3D 视图把每个 `small` / `big` 建议和新台面画成橙色盒子（棱是细圆柱，画在网格上面，不会被真实家具挡住），新台面写 `Seat 2 (new)`；鼠标停在哪一行（或点过哪一行）它的盒子画粗、半透明填充、写 `Table 2 fitted`，行本身描橙边、多一行 `Highlighted: the thick filled orange box in the 3D view`。地标或网格一变（包括刚 Apply 完）就在后台重算，列表显示剩下的。
  - 3D 里没有点击移动、没有右键菜单、没有 `Zoom to`：移动用 `Go to` / `Nudge` / 跟随，放方块、棋盘、积木塔用 `Place at cursor`；下面的层/高度滑块也不显示。要点一个确切的点，或者用右键菜单（放树、挂球挂灯、球、气球、骰子、挂饰、画框图片、浏览器、抽积木、删东西）时切到 `Front` 或 `Top`；各条（象棋、积木塔、圣诞树、骰子、东西、浏览器）在 3D 时照样显示，骰子条的按钮也照样能点。

**方格**（`Front` / `Top`，兜底：`Go to` / `Nudge` 到不了的任意点才在这里点）：
- Front 视图：一层深度切片，从前往里看。横向 x、纵向 y。左键点 = 光标移到该 x,y（z 是当前层中心）。
- Top 视图：从上往下看，横向 x、纵向 z（远墙在上），不切层；当前层画成一条浅蓝带。左键点 = 光标移到该 x,z，高度不变。
- 为什么要 Top：平放在桌上的东西（棋盘）沿深度铺开，在 Front 视图里 12.5 cm 一层，会被切到好几层里；Top 视图是"放在平面上的东西"的通用解法。
- 画的东西：0.25 米网格（放大后自动加密）和米数；光标黑点；方块（按服务器的旋转画轮廓，Front 里只画碰到当前层的，中心不在当前层的画淡）；地标（Front 里在它跨的每一层都画虚线浅绿区域加深绿名字签，不在当前层的画淡灰虚线并写 `Layers 18–24`；Top 里画占地）；头显位置（绿圈 `You · Layer 3`，Top 里加朝向箭头）和手指指向的落点（橙色 ×）；棋盘（Top 里画完整棋盘、汉字棋子、路字母 a–i 和行号 0–9、上一步虚框；Front 里画当前层的截面和落在这层的棋子）；积木塔（底板深棕、积木浅木色，按服务器给的位置和旋转画成投影轮廓；Front 里只画伸进当前层的底板和积木，中心不在当前层的积木画淡；Top 里全画，低层先画、高层盖在上面；正被拿着或移动的那块描蓝边；底板下方一个 `Block Tower` 签，倒了写 `Block Tower · fell`，没有能抽的了写 `Block Tower · no block left`；放一边的区域画一个虚线方框，下面一个 `Set aside · human 2 · AI 1` 签（Front 里只在它伸进当前层时画），抽走的积木就画在那里或人放下的地方；积木上不写名字，太小看不清，名字看积木塔条）；圣诞树（Front 里画树干、绿色三角形树冠和三条分层线，不管在哪层都画，树冠不碰当前层时画淡；只画朝前那一半的球、灯和电线，Top 里画树冠圆盘、`t = 1/3`、`2/3` 两圈和全部的球、灯和电线，低的先画，圆盘下沿一道短线标出角度 0（房间前面）；球是带白色高光点的彩色圆点；灯是比球小的圆点（屏幕上至少 3.5 点半径），亮着（`on` / `twinkle`）时是它的颜色加白心和一圈光晕，`off` 时颜色变淡、描黑边；相邻挂上的灯之间画一条深绿细线（电线，规则见 `docs/protocol.md`"圣诞树坐标"）；星星开着时画一颗金色五角星；树下一个 `Christmas Tree · lights on · 5 lights · 18 balls · star` 签）。
- 球和气球（`GridPainterThings.swift`、`ThingsArt.swift`）：按真实大小画，太小时至少 6 点半径。球画出花纹（足球的五边形、篮球的线、沙滩球的彩瓣、网球的缝、弹力球的旋纹）并随服务器的旋转转；气球是有高光的圆或心形，下面有结和线（氦气的线往下垂）。Front 里只画碰到当前层的，旁边有名字签（`Balloon 1 · helium`、被拿着时 `· held`）。
- 骰子：托盘、绿毡、骰子（画朝着看的人那一面的点，一和四是红点）、盅（渐变、金色钮，揭开时放在旁边）。真实大小在整屋视图里只有几个点，所以画小于 44 点时以托盘为中心放大，签上写 `Dice 1: 4 4 1 3 6 = 18 · drawn 5× size`；`Zoom to` 里每副一个 `Dice 1` 按钮放大到它。
- 墙上挂饰：Front 里后墙的正面画（画框有边框材质、斜边、卡纸和真的图片，没有图时是灰板写 `no picture`，在下载时写 `loading…`；花环、按本机时间走的钟、中国结、斜放的福字、袜子、下垂的彩旗），不在当前层时稍淡；前墙的画成虚线框，写 `· front wall, seen from behind`；左右墙的画成方格两边的竖条，签 `Chinese Knot 1 · left wall`，不在当前层时很淡。Top 里每件是它那面墙里面的一条粗线加名字。图片由 `PictureStore` 从 `/images/<id>` 下载一次，在后台解码成长边 640 像素的正向小图，方格和 3D 预览共用。
- 缩放：`Zoom to…` 按钮是主要方式（截图点击的 AI 也能用）。另外支持触控板捏合、⌘+滚轮或鼠标滚轮缩放，触控板双指滚动或按住左键拖动平移。`Zoom to Chessboard` 会切到 Top 视图（棋盘是平的，在 Front 里只是一条线）。

**右键菜单**（两个视图都一样）：`Place Cube`、`Place Chessboard`（没有对局时在这里开局；有对局时把棋盘挪到这里，保持朝向）、`Place Block Tower Here`（在点的位置建一座 12 层的积木塔，x、y、z 取法和 `Place Chessboard` 一样：Front 里 z 是当前层中心，Top 里 y 是光标高度；底板顶面中心在这点，朝向 0；已经有塔时标题是 `Place Block Tower Here (replaces the tower)`），有积木塔时紧接着三项：`Pull Block`、`Reset Tower`（同一位置同样层数重新搭）、`Remove Tower`；然后 `Mark Region Here…`（填名字、宽高深和中心，加一个长方体地标；这是在头显能标记家具之前标记家具的办法），—，`Undo Last Placement (Cube)`（括号里写会撤掉什么：`Cube`、`Chessboard`、`Block Tower` 或地标名；没有可撤的时灰掉），—，`Clear Scene (3 cubes)`。右键点在方块上多一项 `Remove Cube`，点在地标上多一项 `Remove “Island”`。没有点在树上时，积木塔各项后面有 `Place Christmas Tree Here`（已有树时括号里写新树的名字，如 `Place Christmas Tree Here (Tree 2)`；服务器会拒绝时灰掉并写原因：`Place Christmas Tree Here — 6 trees is the most` 或 `— too close to Tree 1`，按 RoomCore `Tree.placeRefusal` 预先算），有树时再有挪树的项：一棵时 `Move Tree 1 Here`，几棵时子菜单 `Move a Christmas Tree Here` 里每棵一项（挪过去，球、灯、星星都保留，会重叠时灰掉写原因）。`Undo Last Placement` 撤树时写树名，如 `Undo Last Placement (Tree 3)`。然后是 `Place Browser Here`（没有面板时在点的位置开一个，`browser.open` 带 `x, y, z`；已有时是 `Place Browser Here (moves it)`，发 `browser.place`；服务器都会把它转向你、推离墙和台面）。右键点在面板上时最上面多一项 `Close Browser`。

- 浏览器面板在方格上：Front 里画成蓝框（侧对着时是一条细条），上沿一条深一点的标题栏，不在当前层时画淡；Top 里画成一条粗蓝线，中间一个箭头指向网页朝的方向。下面一个签 `Browser · Google · facing you`。

- 圣诞树（最多 6 棵）：在点的位置再放一棵树，服务器决定高度：点在台面范围内（Top 视图点在桌子上，或 Front 视图里当前层穿过桌子、点在桌子上方）就立在桌面上，默认 0.6 米，否则立在地上，默认 1.5 米。右键**点在树上**（树冠或树干，边上留 6 点的余量）时最上面是那棵树的各项，每项都以树名开头（如 `Tree 2: Hang Ball Here`）；头显连着时挂球挂灯两项后面写会落在哪一面：`Tree 2: Hang Ball Here (my side)` 或 `(far side from me)`。有手正指着这棵树（或 15 秒内指过）时，最上面先有 `Tree 2: Hang Light Where I Point (upper left, my side)` 和 `Tree 2: Hang Ball Where I Point (…)`（指过的写 `Where I Pointed 6 s Ago`），子菜单和下面的一样，挂在服务器算出的指向点上。点到哪棵树由 RoomCore `Tree.pick` 定：Front 里先看树冠伸进当前层的树（这些画在上面，其余画淡），再看谁的树干横向离点最近（按那个高度的树冠半径算比例）；Top 里看点落在哪个圆里，几个圆都包含时取离圆心最近的。球和灯也是先看画在上面的树。各项：`Hang Ball Here`（子菜单 `Red`、`Gold`、`Silver`、`Blue`、`Green`、`White`，每项带色块，点一项在点的位置挂一个球）、`Hang Light Here`（子菜单 `Warm White`、`Red`、`Green`、`Blue`、`Yellow`、`Pink`，每项带一个带光晕的小色点，点一项在点的位置挂一个灯，和上一个挂的灯之间自动连电线；这两项只有点在树冠上时有）、`Remove This Ball (Red)` / `Remove This Light (Warm White)`（点在一个球或灯上、或离它 4 点以内时）、—、`Lights: On`、`Lights: Twinkle`、`Lights: Off`（现在的模式打勾；只管挂上的灯亮不亮）、`Star on Top` / `Remove Star`、`Remove All Lights (5)`、`Remove All Balls (18)`（没有时是灰掉的 `Remove All Lights` / `Remove All Balls`）、`Remove Tree 2`，然后是平常的各项。Front 视图点到的是树朝房间前面的那一面（点中线就是正对前面，点边缘就是侧面）；要挂到背面，切到 Top 视图点（中心是树尖，越往外越低）。换算见 `docs/protocol.md`"圣诞树坐标"。

- `Pull Block`：轮到 AI 且没有东西在动时是 `Pull Block — AI's turn`，带子菜单，只列现在能抽的积木，最上层在前、同层按 A、B、C，标题如 `Level 11 · A (side) — leaves -BC`、`Level 11 · B (middle) — leaves A-C`、`Level 2 · C (side) — leaves A-- (risky)`（`leaves` 后面是抽走后这层剩下的样子；只剩一块边上的时加 ` (risky)`，上面的层多半会倒。一层剩下的最后一块不列出来，不能抽）。点一项发 `tower.pull`，服务器自己把它推出来，摆到塔旁边放一边的那一堆里，光标跟着那块走。不能抽时是一行灰掉的 `Pull Block — <原因>`，原因有 `waiting for the human`、`the human is holding a block`、`a block is moving`、`the tower is settling`、`game over`、`no block can be taken`。
- `Clear Scene` 只删方块，**不结束象棋对局**、不删地标（结束对局用象棋条的 `End Game` 或 `Undo Last Placement`）。
- Top 视图里放东西用光标当前的高度作 y；Front 视图里用当前层中心作 z。方块放下后由服务器物理下落。

**球、气球、骰子和挂饰的右键各项**（`ThingsMenu.swift`，标题文字和拒绝原因在 RoomCore `PropsConsole.swift`、`DecorConsole.swift`，按服务器的规则预先算，放不下时灰掉写原因）：在 `Place Browser Here` 后面、`Mark Region Here…` 前面：
- `Add Ball ▸`：`Soccer Ball`、`Basketball`、`Beach Ball`、`Tennis Ball`、`Bouncy Ball`（带小图标）。`Add Balloon ▸`：`Round, Helium (floats up) ▸`、`Heart, Helium (floats up) ▸`、`Round, Air (sinks to the floor) ▸`、`Heart, Air (sinks to the floor) ▸`，每个里面八种颜色。满 60 个时灰掉写 `— 60 balls and balloons is the most`。点的位置和 `Place Cube` 一样取（Front 里 z 是当前层中心，Top 里 y 是光标高度）。
- `Place Dice Cup ▸`：`1 Die` … `5 Dice (usual)` … `6 Dice`（满 4 副灰掉）。
- `Hang on Back Wall ▸`（标题写哪面墙，消息里明确带 `wall`）：`Picture Frame ▸`（`Wood Frame`、`Black Frame`、`Gold Frame`、`White Frame`，—，四种 `… with White Mat`）、`Wreath`、`Clock`、`Chinese Knot`、`Fu Sign (福)`、`Stocking`、`Bunting`，—，`Move a Decoration Here ▸`（每件一项）。挂哪面墙：Front 里挂后墙，点的 x 和 y 就是中心；点在离左右边缘 max(0.15 米, 20 点) 以内时挂那面侧墙，沿墙位置取当前层中心的 z、高度取点的 y。Top 里挂离点最近的墙，沿墙位置取点的 x 或 z，高度是 1.5 米（彩旗总是挂在天花板下 0.15 米）。会和别的挂饰重叠或太大时灰掉，如 `Wreath — overlaps Frame 2`。
- 右键点在球或气球上：`Ball 1: Toss to Me`（没有头显时灰掉写 `— needs a connected headset`，被拿着时写 `— held by …`）、`Remove Ball 1`。
- 右键点在骰子上：`Dice 1: Shake`（揭开时灰，`— the cup is off: Cover first`）、`Dice 1: Lift Cup` 或 `Dice 1: Cover`、`Dice 1: Zoom In to Read the Dice`、`Remove Dice 1`。
- 右键点在挂饰上：`Frame 1: Size (Medium) ▸`（三档，写出尺寸，当前的打勾，放不下的灰掉）、画框还有 `Frame 1: Frame Style (Gold) ▸`、`Frame 1: Add White Mat` / `Remove Mat`、`Frame 1: Choose Picture…`（打开文件对话框，任何图片格式）、`Frame 1: Paste Picture`（剪贴板里有图片或图片文件时才能点，否则写 `— the clipboard holds no picture`）、`Frame 1: Recent Pictures ▸`（`GET /images` 的最近 12 张，带缩略图和尺寸，已在别的画框里的写 `(in Frame 2)`，当前的打勾）、`Frame 1: Remove Picture`；最后 `Take Down Frame 1`。
- 也可以把图片文件从 Finder 拖到方格上的画框里。
- 放图片：选的、粘贴的、拖来的都先在后台转成正向的 JPEG（按 EXIF 方向转正，透明处铺白，长边不超过 2048 像素，质量从 0.88 往下试，还超过 8 MB 就再缩小），`POST /images`，拿到 id 后发 `decor.image`。转换在 RoomCore `PictureUpload.swift`，有测试。
- `Clear Scene` 后面：`Remove All Balls and Balloons (8)`、`Take Down All Wall Decor (9)`（有时才出现）。

**选中再移动**：能移动的东西点一下选中（高亮加 `Selected: …` 文字），再点目的地就移动。目前能移动的是棋子：点一个轮到的一方的棋子，合法落点画成绿点（规则在 RoomCore 里），点目的地发 `chess.move`，由服务器判定；不合法时显示服务器给的原因。点空白处取消选中。方块和地标没有"移动"消息，所以只能删了重放。

- 走子方：只能选**轮到的那一方**的棋子。所以轮到黑方时这里动不了红子（红方是戴头显的用户）。轮到红方时这里也能替红方走（服务器不区分角色）。

**格子下面**（只在方格时）：Front 时是 `‹ 滑块 ›  Layer 13 / 32`；Top 时是 `˅ 滑块 ˄  Height 0.92 m`，调光标高度。

**右侧栏**：
- `Headset view`：用户在 Vision Pro 里看到的画面（"镜像我的视野"），16:9 黑底，占满侧栏宽。下面一行文字状态，始终显示，例如 `Starting receiver… 12 s (the first start can take about 30 s)`、`Waiting for headset — on Vision Pro: Control Center → Mirror My View → Room View`、`Headset connected (…) — waiting for picture…`、`Live · 960×540 · 24 fps`、`No new picture for 8 s — on Vision Pro: …`、`uxplay not installed (see agent/README.md)`、`Another uxplay (pid …) is running in its own window — quit it, then Retry`、`Receiver failed — <原因和 uxplay 最后一行输出>`。失败时标题行有 `Retry`。`Enlarge` 把它挪到中间一栏（有浏览器时在 `Browser view` 上面），`Shrink` 放回侧栏。右侧栏放不下所有内容时整栏上下滚动，不会把别的栏挤歪；`Layers` 列表固定 220 点高，自己滚动。顺序是 `Headset view`、`3D preview`（方格时）、状态行、`Go to`、`Nudge`（加 `Step the way I'm pointing`）、浏览器两个按钮、跟随、`Headset prompts`、`Place at cursor`、`Bubble`、`Layers`。
- `3D preview`：只在主区域是 `Front` / `Top` 时出现（主区域是 `3D` 时它是重复的，就藏起来）。SceneKit 小场景（高 120 点，给下面的按钮留地方），和 3D 主视图同一套代码：房间线框、地面、光标、方块（带旋转）、地标盒子和名字、头显位置和朝向、棋盘、积木塔（底板和每块积木，带服务器给的旋转，正在动的那块是蓝色，上方 `Block Tower` 字样）、圣诞树（树干、五层叠起来的锥、球、挂上的灯（亮着时发光，`off` 时变暗）、星星，上方 `Christmas Tree` 字样，灯不闪）、浏览器面板、球、气球、骰子、挂饰、气泡文字。拖动旋转视角，`Reset view` 复位。
- 状态行（Slice 的格式）：`Headset   Layer 15 · Facing front left`（没连时 `Not connected`；同时连着 2 个及以上头显时后面追加 ` · 2 headsets connected, using the one with hand tracking`，服务器只用其中一个的姿态，见 `docs/protocol.md`）、`Cursor   Layer 9 · 0.97 m · Likely in view`，下面一行坐标和房间尺寸。朝向词和"在视野里"的判断和服务器端 `shared/coords.ts` 一致（8 个方向加 up/down；45° 以内算在视野里）。
- `Go to`：移动光标的第一选择。一组会换行的大按钮（侧栏里两列），每个目标一个：
  - `Me`：光标移到头前 0.6 米。没有头显时灰掉并写原因。
  - `Where I'm pointing`：光标移到手指指的落点。副标题如 `Left · Layer 15 · X 44% Y 73%`（哪只手、落点所在层、x 占宽度和 y 占高度的百分比；两只手都在指时取右手），指在桌子上时是 `Right · Table 2, near front-left corner · Layer 15`。没有手在指时灰掉并写原因。
  - 每个地标一个，标题是名字，副标题是种类（有的话）和层，如 `table · Layer 12`；点了光标移到地标中心（服务器再把它抬到桌面上方）。无障碍标签如 `Go to Table 1, table · Layer 12`。
  - 有对局时 `Chessboard`：光标到棋盘中心上方 0.15 米。有积木塔时 `Block Tower`：光标到塔顶（最高那块积木的顶面，没有积木时是底板顶面）上方 0.15 米。位置函数是 RoomCore 的 `RoomMath.chessboardHover` / `towerHover`。
  - 每棵圣诞树一个（`Tree 1`，副标题 `tree · Layer 21`）：光标到树旁边、树冠一半高的地方，离树冠外 0.2 米，在头显用户站的那一边（从树干看过去用户的方位）；没有头显姿态时在树的前面（`-z` 那边）。树靠着墙、那一点会被墙推进树冠时，依次换到左右两侧、再到背面，永远不在树冠里。
  - 每副骰子一个（`Dice 1`，副标题 `dice · Layer 14`）：光标到托盘中心上方 0.25 米。
  - 有浏览器面板时 `Browser`（副标题 `browser · Layer 25`）：光标到网页中心正前方 0.25 米（网页朝着的那边）。
  - 这三种的位置函数是 RoomCore 的 `RoomMath.treeGoTo` / `diceGoTo` / `browserGoTo`，副标题是 `goToSubtitle`，层按树干、托盘、面板中心的 `z` 算；都发普通的 `cursor.set`。
- `Nudge`：六个大按钮，按 `Left`/`Right`、`Up`/`Down`、`Closer`/`Further` 排成三行两列，每点一次光标挪 0.30 米，不需要用户做手势。标题下一行写参照系：有头显姿态时是 `0.30 m per click · left/right as you (the headset wearer) see it`（左右按用户看的方向，上下是竖直方向，`Closer`/`Further` 沿用户头到光标的水平连线，`Closer` 不让光标离用户的水平距离小于 0.30 米，已经这么近时灰掉并写 `Already next to you`）；没有头显姿态时是 `0.30 m per click · room axes (no headset)`（左右是 x，`Closer` 朝前墙、`Further` 朝后墙）。换算见 `docs/protocol.md`，函数是 RoomCore 的 `RoomMath.nudge`。按钮的无障碍标签如 `Nudge cursor left 0.30 m, as the user sees it`。发的是普通的 `cursor.set`，所以也会关掉跟随。
- `Step the way I'm pointing`：光标沿手指指的方向（指尖 → 射线落点）走 0.30 米，夹回盒子内。适合"往左一点""往里一点"这种小步调整。副标题用房间方向词写方向，如 `Right hand · mostly left · 0.30 m`：x 是 `right` / `left`，y 是 `up` / `down`，z 是 `away`（往盒子里，+z）/ `toward`（朝前墙，-z）；第二个轴至少有主轴一半大时写成 `left and up`。哪只手的规则同上（右手优先）；没有手在指时灰掉并写同样的原因。它发的是普通的 `cursor.set`，所以也会关掉跟随。
- `Open browser beside me` / `Move browser to where I'm pointing`：并排两个按钮。前者发 `browser.open`，在你右手边开浏览器面板（副标题 `Panel 0.8 m ahead, on your right`；没有头显姿态时 `No headset pose — goes in front of the cursor`）；已经开着时标题是 `Move browser beside me`，把它挪回你右手边。后者发 `browser.place`（落点是指向的目标，和 `Go to` 的 `Where I'm pointing` 同一个），只在有面板且有手在指时能点，副标题和 `Where I'm pointing` 一样，不能点时写 `Open the browser first`、`Needs a connected headset` 或 `Not pointing — …`。
- `Follow my hand` / `Follow me`：并排两个开关按钮，发 `follow.set`。`Follow my hand` 让光标一直浮在你食指指尖上方 8 厘米，`Follow me` 让光标一直待在你面前 0.6 米。开着时按钮标题变成 `Stop following my hand` / `Stop following me`，再点就关。按钮下面一行文字写现在跟着什么：`Following: your right hand`、`Following: 0.60 m in front of you`、`Following: off`；光标不动时写原因：`Following: your right hand is not in view — cursor is waiting`、`Following: hand not in view — cursor is waiting`（还没见过手）、`Following: you — no headset pose, cursor is waiting`。跟哪只手由服务器决定并写在 `state.followHand` 里：开启时优先右手，之后一直跟这只手，它离开视野 0.5 秒后才换另一只。服务器还会挡掉追踪故障造成的一帧大跳（超过 0.5 米），并把抖动平滑掉，见 `docs/protocol.md`"跟随"。没有头显姿态时不能开启，灰掉并写原因（和 `Go to` 的 `Me` 一样）；已经开着时总能点停。AI 在方格上点一下（或换层、调高度、点 `Go to`、`Nudge` 等任何移动光标的操作、走一步棋）服务器就自动关掉跟随，控制权回到 AI。
- `Headset prompts`：`中文 | English`，头显里游戏提示（积木塔、象棋）的语言，发 `language.set`。
- `Place at cursor`：一排 `Cube`、`Chessboard`、`Block Tower`，和右键菜单的 `Place Cube`、`Place Chessboard`、`Place Block Tower Here` 是同一套操作，只是位置取光标当前所在点。已有对局时第二个写 `Chessboard (moves the board)`（挪棋盘，保持朝向），已有积木塔时第三个写 `Block Tower (replaces the tower)`；标题和菜单的标题出自同一个函数（`ConsoleModel.chessboardPlaceTitle` / `towerPlaceTitle`）。下面是撤销按钮，标题就是菜单里那一项 `Undo Last Placement (Cube)`（发 `placement.undo`，没有可撤的时灰掉）。先用 `Go to` / `Nudge` 把光标移过去，再点这里放。
- `Bubble`：输入框加 `Say` / `Clear`，这是 AI 说话的方式；上面写着现在显示的是什么。文字最多显示 5 秒，由服务器自动清空。按 `Say` 或回车后输入框清空，再输入不会接在旧文字后面。
- `Layers`：层数选择（4–64），每层多厚，层列表 `Layer 09` … 当前层打勾，后面写这层有什么（方块数、地标、头显、棋盘、积木塔、圣诞树）；点一层把光标移到那层，x,y 不变。

## 头显画面（`Headset view`）是怎么来的

visionOS 不向普通 app 开放透视摄像头画面，所以头显 app 发不出画面。改用系统自带的隔空播放"镜像我的视野"：头显把画面投给 Mac 上的开源接收端 UxPlay（安装见 `agent/README.md`），而 UxPlay 不开自己的窗口，把画面转成 JPEG 帧交给控制台：

1. 控制台启动时先探测 `127.0.0.1:<HeadsetViewPort>`（默认 4518）。已经有东西在监听就直接读，退出时**不**关它。
2. 再查有没有别的 `uxplay` 进程。命令行里带着本端口 `tcpserversink` 的，当作已在运行的接收端直接用；别的 uxplay（比如终端里手动开的、有自己窗口的那个）会跟这里抢同一个名字，所以不再开第二个，状态写 `Another uxplay (pid …) is running in its own window — quit it, then Retry`。
3. 否则自己启动 uxplay（PATH 前面补上 `/opt/homebrew/bin:/usr/local/bin`，从 Finder 打开时也能找到 Homebrew 的 GStreamer），参数是：
   ```
   -n "Room View" -nh -as 0 -nc no -vs "videoconvert ! videoscale ! video/x-raw,width=960,pixel-aspect-ratio=1/1 ! jpegenc quality=70 ! multipartmux boundary=frame ! tcpserversink host=127.0.0.1 port=4518"
   ```
   UxPlay 把镜像管线拼成 `appsrc ! … 解码 ! videoconvert ! videoscale ! <-vs 的值> sync=false`，最后的 `sync=false` 落在 `tcpserversink` 上。只定宽 960、像素比 1:1，高度按原画比例算（16:9 的画面就是 960×540），不会拉变形。`-as 0` 关掉声音。`-nc no` 是因为 macOS 上 UxPlay 默认 `-nc`，只在第一次停止镜像后重建视频管线，第三次镜像起就没有画面；`-nc no` 让它每次停止后都重建。`-nc` 是为关窗口出问题准备的绕法，我们没有窗口，用不着。
4. uxplay 的输出接在一个伪终端上（接管道的话 printf 会整块缓冲，状态行来得很晚），打印成 `[uxplay] …`。看到 `Initialized server socket(s)` 算准备好（冷启动第一次要扫 GStreamer 插件，约 30 秒，超过 120 秒算失败）；`connection request from …`、`raop_rtp_mirror starting mirroring` 表示头显连上、开始镜像；`tcp socket was closed by client`、`lost connection with client` 或帧端口断开表示停了。
5. 面板用 Network.framework 连帧端口（没人监听时 0.5→3 秒退避重连），用 RoomCore 的 `MJPEGStreamParser` 切出每一帧（按 `Content-Length`；没有这个头时按 JPEG 的 FF D8…FF D9；中途接入时跳到下一个分界），在后台线程解码，只把最新一帧交给界面，界面跟不上就丢帧。"Live"指 2 秒内收到过帧，fps 按最近 2 秒算。
6. 退出 app 时只关自己启动的 uxplay：先发一次 SIGINT（就是终端里 Ctrl-C 那条路，UxPlay 退出主循环、正常清理），2 秒还没退就 SIGKILL。不发第二个信号：清理期间 UxPlay 换回了普通的 CtrlHandler，再来一个信号会让 cleanup() 重入。

在头显上：控制中心 → 镜像我的视野（Mirror My View）→ 选 `Room View`。

所有按钮都有英文无障碍标签（如 `Go to Table 1, Layer 12`、`Nudge cursor left 0.30 m, as the user sees it`、`Place a cube at the cursor`、`Zoom to the chessboard (Top view)`、`Previous layer`），方格本身的无障碍值写着光标坐标、层号、方块数、棋局状态和积木塔的状态、占位图、可抽范围、圣诞树那一行，方便读屏类自动化找到控件；有浏览器面板时还有浏览器条那一行。

## 目录

```
project.yml           XcodeGen 工程描述
Config/App.xcconfig   bundle id 和 ad-hoc 签名
App/
  RoomConsoleApp.swift  入口、窗口（记住位置）、退出时关服务器和 uxplay、SIGTERM 当作退出、调试截图
  ServerManager.swift   探测端口、启动/停止 bun、收集输出
  HeadsetViewManager.swift  找/启动/停止 uxplay、读它的输出判断状态、Headset view 的状态文字和帧率
  MJPEGClient.swift     连 uxplay 的帧端口、切帧、后台解码、只交最新一帧、断线重连
  WebSocketClient.swift 自动重连的 WebSocket（和 visionos 的一样）
  ConsoleModel.swift    最新状态、发送意图（含 Go to、Nudge、Place at cursor）、主视图（3D / Front / Top）、缩放、选中、象棋点击
  GridPainter.swift     画方格（含积木塔、圣诞树）和命中测试（Front / Top 共用一套几何）
  GridView.swift        Canvas + AppKit 鼠标层（左键、右键菜单含积木塔、圣诞树和浏览器各项、拖动、滚轮、捏合）
  TreeSideView.swift    从我站的地方看一棵树（画法、命中测试、右键），以及各视图共用的树的右键各项（`TreeMenu`）
  BrowserMirrorModel.swift  Browser view 的画面（二进制帧解码）和发给头显网页的输入
  BrowserPane.swift     Browser view（中间一栏：工具栏、状态行、画面和它的鼠标键盘层、翻页按钮、打字框）
  ContentView.swift     三栏布局（主栏、中间一栏、侧栏）、顶栏（3D | Front | Top、Zoom to）、主区域（3D 视图加镜头按钮，或方格）、象棋条、积木塔条、圣诞树条、浏览器条、提示行、滑块、标记区域对话框
  Sidebar.swift         Headset view、3D 预览、状态行、Go to、Nudge、浏览器按钮、跟随、提示语言、Place at cursor、气泡、层列表
  Preview3DView.swift   SceneKit 房间视图（主区域的 3D 视图和侧栏的小预览）、镜头预设、固定屏幕大小的字签和每帧的避让
  Preview3DThings.swift 3D 视图里的球、气球、骰子、挂饰，以及快照用的离屏渲染（含 3D 主视图）
  GridPainterThings.swift  方格上画球、气球、骰子、挂饰和它们的命中测试、挂哪面墙
  ThingsArt.swift       球的花纹、画框颜色（Core Graphics）
  ThingsMenu.swift      球、气球、骰子、挂饰、画框图片的右键各项
  PictureStore.swift    画框图片的下载缓存、最近图片、上传（选文件、粘贴、拖放）和进度文字
  RoomMeshStore.swift   房间网格：状态里的 id 变了就取 GET /mesh，后台解码，做成 SceneKit 几何体，状态文字
  LandmarkFitPanel.swift `Fit landmarks to mesh`：按钮、中间一栏的面板、后台重算、给 3D 视图的橙色盒子
```
