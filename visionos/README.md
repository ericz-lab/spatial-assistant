# visionOS 头显端（Vision Pro 1 代）

Vision Pro 上的头显 app：连上 Mac 上的状态服务器（`ws://<Mac IP>:4517/ws?role=headset`），在彩色透视里把光标、气泡、方块、地标和象棋画在真实房间的对应位置，并以约 20 Hz 回传头和手的姿态。协议见仓库根目录的 `docs/protocol.md`。

## 目录

```
project.yml          XcodeGen 工程描述（生成的 .xcodeproj 不进 git）
Config/App.xcconfig  签名和 bundle id 默认值，末尾可选 include Signing.local.xcconfig
App/                 SwiftUI + RealityKit + ARKit 代码
  AppModel.swift       设置、连接、最新状态、房间坐标系、校准（自动扫描和两次捏合）、20 Hz 姿态循环
  WebSocketClient.swift  URLSessionWebSocketTask，断线自动重连（1→5 秒退避）
  TrackingService.swift  ARKitSession：WorldTrackingProvider + HandTrackingProvider、WorldAnchor；
                         自动扫描用的 PlaneDetectionProvider（水平 + 竖直平面）和 RoomTrackingProvider，
                         房间网格用的 SceneReconstructionProvider（留着最新的 MeshAnchor）
  RoomMeshCapture.swift 房间网格：从每个 MeshAnchor 的 Metal 缓冲读出顶点、法线、三角形和每个面的分类，转成房间坐标再建成一份网格
  RoomRenderer.swift   光标/气泡/方块/地标/房间线框，逐帧插值
  SpriteRenderer.swift AI 的形象：光标处一个带两只眼睛的淡紫色发光小球，轻轻上下浮动，脸朝移动方向或朝人，移动时留下淡紫光点；小球下面什么也不画（没有连到地面的线，也没有光斑或阴影）
  ChessRenderer.swift  棋盘、棋子、拖子走棋、拖动棋盘
  TowerRenderer.swift  积木塔：底板、积木、状态标签、捏住积木往外抽
  TreeRenderer.swift   圣诞树（每棵一个 TreeView）：冷杉、挂线的亮面球、一个个挂上的小灯泡和电线、发光的星星，捏一下挂球/灯或摘掉
  TreeMesh.swift       程序生成的诺德曼冷杉（树干、一轮轮树枝、针叶片、花盆）和装饰的网格、针叶和树皮纹理
  BrowserRenderer.swift 浏览器面板在房间里的位置和朝向、面板下面的蓝色拖动条、键盘附件的位置、拒绝提示
  BrowserPanelView.swift 面板的内容（RealityView 附件）：标题栏（Back、标题 / 地址栏、Keyboard、Reload、关闭）+ 活的 WKWebView
  BrowserKeyboardView.swift 面板自己的键盘（第二个附件，在拖动条下面）
  BrowserWebController.swift 头显的 WKWebView（唯一的浏览器）：新 seq 时加载状态里的网址、用 browser.location 报网页现在的网址和标题、Safari 的 UA、键盘打字、给控制台截画面、执行控制台转来的点击 / 滚动 / 打字 / 后退
  ControlPanelView.swift 2D 控制窗口
  DecorRenderer.swift  墙面挂饰和画框（每件一个 DecorView）：按 id 增删改、贴墙放置、换图、钟走字
  DecorMesh.swift      挂饰的程序网格：画框线条（斜接角）、花环、钟、中国结、福字、圣诞袜、彩旗
  DecorTextures.swift  挂饰的 Core Graphics / CoreText 纹理：木纹、黑漆、做旧金、白漆、卡纸、针叶、缎带、表盘、绳、福字、毛毡
  DecorMaterials.swift 挂饰的网格和材质缓存（按种类 + 尺寸 + 款式），后台生成、主线程建 RealityKit 资源
  PictureStore.swift   画框里的图片：从服务器 /images 下载、缩到 1280 像素、内存和磁盘缓存、失败重试
  PropRenderer.swift   球、气球、骰子：按快照插值画、接触阴影、气球线、可抓的高亮、直接用手抓和扔、拒绝提示
  PropGeometry.swift / PropMesh.swift / PropTextures.swift  道具的程序网格（球、水滴形和心形气球、圆角骰子、骰盅、托盘）、
                       Core Graphics 画的底色 / 法线 / 粗糙度贴图和 PBR 材质（缓存，贴图存进 Caches 下次直接读）
  PropSound.swift      合成的空间音效：各种球的弹跳、气球轻碰、骰子落下、摇骰盅的哗啦声、骰盅扣下和揭开
RoomCore/            纯逻辑 Swift 包（不依赖 RealityKit/ARKit），可在 Mac 上 swift test
  RoomFrame.swift      房间坐标 ⇄ 世界坐标的唯一换算处、校准计算、射线求交
  RoomScan.swift       自动扫描的拟合：平面 → 房间盒子（RoomFrame）+ 家具盒子 + 说明文字（有测试）
  RoomMesh.swift       房间网格：二进制格式（和 shared/mesh.ts 一样）、锚点转房间坐标、裁剪去天花板和聚类简化、法线、镜像画法、状态行（有测试）
  Xiangqi.swift        棋盘交叉点换算、最近交叉点、棋子汉字
  Tree.swift           圣诞树的形状：树冠圆锥、球和灯的位置、灯之间电线的路径、星星、"在我面前"的位置（有测试）
  TreeConsole.swift    控制台用：点击 → 树上的位置、前后两半、圣诞树条文字（有测试）
  TreeSide.swift       控制台"从我站的地方看树"：方位、视图坐标和点击互换、近面、滞后、文字（有测试）
  Browser.swift        浏览器：网址比较、输入框的网址或搜索、面板朝向和"手指在面板上"（有测试）
  BrowserKeyboard.swift 面板键盘：按键布局、shift / 大写锁定 / 数字符号层、地址栏草稿、往网页输入框打字的 JS（有测试）
  BrowserMirror.swift  浏览器镜像：画面帧格式、截图节流、控制台转来的输入消息、在网页里点击和滚动的 JS、控制台画面的换算和状态行（有测试）
  Tower.swift          积木塔的几何和规则：积木位姿、底板、能抽哪些、各抽走几块、槽位字母、状态文字（有测试）
  Protocol.swift       状态和消息的 Codable 模型（宽松解码）
  SpriteFacing.swift   小球的脸朝哪边：移动时朝移动方向，停下时朝头，否则不变
  HandHeuristics.swift / PoseBuilder.swift  指向手势、捏合检测、headset.pose 组装
  CursorPush.swift     用指尖推光标（光标当小球）、发出位置的本地预测
  PropMotion.swift     道具的快照插值（晚一份快照画、瞬移直接跳）、碰撞检测（出声用）、气球线的 verlet 绳子（有测试）
  PropGrab.swift       直接用手抓道具：捏合 / 握住大球的判断、找最近能抓的、一只手只拿一样（有测试）
  PropShapes.swift     骰子贴图布局、点数位置，保证画出来朝上的那面就是服务器报的点数（有测试）
  PropStatus.swift     控制窗口里道具和骰子的状态行（有测试）
```

## 生成和构建

需要 Xcode（已用 Xcode 27 / visionOS 27 SDK 验证）和 XcodeGen（`brew install xcodegen`）。

```sh
cd visionos
xcodegen generate                       # 生成 RoomHeadset.xcodeproj
open RoomHeadset.xcodeproj              # 用 Xcode 打开

# 命令行构建（模拟器，不签名）
xcodebuild -project RoomHeadset.xcodeproj -scheme RoomHeadset \
  -destination 'generic/platform=visionOS Simulator' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

# 逻辑单元测试（在 Mac 上跑，不需要模拟器）
cd RoomCore && swift test
```

改了 `project.yml` 或增删源文件后要重新 `xcodegen generate`。

## 设置签名团队

团队 id 不进 git。复制示例文件并填上自己的：

```sh
cd visionos/Config
cp Signing.local.xcconfig.example Signing.local.xcconfig
# 编辑 Signing.local.xcconfig：
#   DEVELOPMENT_TEAM = 你的团队 id（Xcode > Settings > Accounts 里能看到，10 位字母数字）
#   BUNDLE_ID_PREFIX = com.你的名字.threedai   （bundle id 被占用时改这个前缀）
```

`Signing.local.xcconfig` 已被 `.gitignore` 忽略。签名方式是自动签名（Automatic），Xcode 会自己生成描述文件。

## 装到 Vision Pro

1. Vision Pro 和 Mac 连同一个 Wi-Fi。Vision Pro 上打开 设置 > 通用 > 远程设备，Mac 上 Xcode > Window > Devices and Simulators 里配对。头显要打开开发者模式（设置 > 隐私与安全性 > 开发者模式）。
2. Xcode 顶部选 scheme `RoomHeadset`、目标设备选你的 Vision Pro，点 Run。
3. 第一次运行会依次弹出本地网络、手部追踪、周围环境（world sensing）权限，都要允许。拒绝过的话去 设置 > 隐私与安全性 里重新打开。

## 找 Mac 的局域网 IP

Mac 上运行服务器（仓库根目录）：

```sh
bun run dev          # 监听 4517，所有网卡
ipconfig getifaddr en0   # Wi-Fi 的 IP，例如 192.168.1.20（有线网可能是 en1）
```

也可以在 系统设置 > Wi-Fi > 详细信息 里看。Mac 的防火墙若开着，要允许 bun 接受传入连接。

在头显的控制窗口里填 IP 和端口（默认 4517），点 Connect，状态变成 `Connected to ...` 就连上了。地址会保存，下次自动连。

## 使用

1. **Enter room**：打开混合沉浸空间。没校准时用默认房间：4 × 2.5 × 4 米（宽度随服务器的房间尺寸），你进入时站的位置是房间前边的中点，面朝的方向是房间深度方向。房间打开时隐藏系统的手势指示（手掌上的主屏幕圆圈和翻手的状态条）；app 没法完全关掉它，看着手掌点一下仍能调出来，数码旋钮照常可用。
2. **Scan room**（自动扫描，需要真机，推荐）：戴着头显在房间里慢慢环顾、走一圈，app 自己从 ARKit 检测到的平面算出房间盒子和家具。
   - 进入房间后，Room 一栏的追踪状态写明哪些在跑：全部正常是 `Tracking: head, hands, surfaces, room.`；平面检测或房间追踪没起来时写在括号里，例如 `Tracking: head, hands (surface detection not allowed: Settings > Privacy > Surroundings).`、`Tracking: head, hands, surfaces (room tracking failed to start: ...).`。没有 `surfaces` 就不能扫描，按 `Scan room` 会直接写出原因。四个 ARKit provider 在一次 `run` 里一起启动（分两次 `run` 可能把头和手的追踪停掉）；失败时换新的 provider 实例重试：先去掉房间追踪，再去掉平面检测，头和手的追踪不会因为扫描用的 provider 失败而停掉。
   - 扫描中如果拿不到头的姿态，窗口写 `Scanning needs head tracking, which is not running right now.`；开始 5 秒后仍一个平面都没收到，写 `No surfaces reported yet — keep looking around slowly.`；平面检测中途停了，写 `Surface detection stopped (...), so the scan cannot see anything new.`。
   - 扫描时控制窗口实时写出找到了什么和拟合出的尺寸，例如 `Scanning… look around the room. Found: floor, ceiling, 3 walls, 2 tables, 1 seat, 1 door.`、`Proposed room: 4.12 m wide x 2.60 m high x 5.30 m deep.`；沉浸空间里同时画出绿色的房间预览框和橙色的家具框（带名字）。
   - 怎么算：地面取最低的大块 floor 平面（没看到就按眼睛下方 1.6 米猜）；高度取 ceiling 平面到地面（没看到就用 2.5 米）；盒子朝向对齐墙（墙按面积加权，相差 90° 的方向算同一组）；四个方向里离你脸朝向最近的那个是深度方向，所以你站的那边是前面；长宽取墙和地面平面在这个朝向下的外接矩形，每边夹在 0.5–12 米。没看到墙的那几边会写出来（`No wall seen at the back side, ...`），它们取自地面范围。开着房间追踪时只用你所在房间的平面，否则用看到的全部平面（窗口里会写明）。
   - 深度方向一直跟着你脸的朝向，直到你按下按钮：**站在区域前面、面朝里面，再按 `Use this room`**。`Cancel` 放弃。
   - 按下后和两次捏合校准成功一样：存下房间原点、加 WorldAnchor、发 `room.set`；然后同步家具地标：先删掉名字是 `Table N`、`Seat N`、`Door N`、`Window N` 这种自动名字的旧地标，再用 `landmark.add` 加新的。你自己起别的名字的地标不动。
   - 家具：table、seat 平面变成从地面到平面高度的盒子（平面的外接矩形作底）；door、window 变成贴在墙上 5 厘米厚的薄盒子。小于 0.2 米的平面丢掉，同类重叠或挨着的合并，按从前到后、从左到右编号 `Table 1`、`Seat 1`、`Door 1`、`Window 1`，最多 40 个。逻辑在 RoomCore 的 `RoomScan.swift`（有测试）。
   - **房间网格**（真实房间的形状）：进入房间时 ARKit 的场景重建（`SceneReconstructionProvider`，带分类）和上面的 provider 在同一次 `run` 里启动（只在 `isSupported` 而且它的 `requiredAuthorizations`（运行时问 SDK，和平面检测一样是周围环境的权限）都允许时；启动失败时先去掉它重试，不影响头、手和平面）。它一直报房间表面的三角网格（`MeshAnchor`），app 留着最新的一份。按 `Use this room`（或两次捏合校准成功）后，app 在后台把所有锚点转到房间坐标、去掉盒子外 0.3 米以外和天花板的三角形、按 6 厘米格子聚类简化（太大就放大格子，最多 15 万个点、30 万个三角形），等服务器的房间变成新尺寸后 `POST /mesh` 上传（格式和规则见 `docs/protocol.md`"房间网格"）。Calibration 一栏有 **`Send room mesh`** 按钮可以随时再传一次，下面一行写状态：`Room mesh: not sent`、`Room mesh: building from 37 surface pieces…`、`Room mesh: sending 42,180 triangles…`、`Room mesh: sent 21:04, 38,512 triangles`，失败时写原因（`Room mesh: failed — the server answered 409: ...`、`Room mesh: nothing scanned yet — look around the room`、`Room mesh: not available on this device`（模拟器）、`Room mesh: scene reconstruction not allowed: Settings > Privacy > Surroundings`）。房间开着、校准过、网格变过时，每 10 秒检查一次，离上次上传至少 60 秒就自动再传。控制台的 3D 视图把它画成浅灰色的形状。
     - ARKit 接口按 SDK 头文件（visionOS 27 SDK 的 `ARKit.swiftinterface` 和 `scene_reconstruction.h`）写：顶点和法线是 `GeometrySource`（按 `format == .float3`、`offset`、`stride` 读），三角形是 `GeometryElement`（`count` 是三角形数，`bytesPerIndex` 2 或 4），分类是每个面一个值（ceiling 是 3）。ARKit 没写三角形的绕向，所以按顶点法线把每个三角形翻到正面朝外。
     - 模拟器没有场景重建，那里状态行写 `Room mesh: not available on this device`。
3. **Calibrate by hand**（两次捏合，需要真机，扫描不准时的备用办法）：站在房间区域前面、面朝里面，
   - 第一步：在**前-左-地面**那个角用拇指和食指捏一下。此刻头的朝向（投影到地面）就是房间的深度方向。
   - 第二步：走到**后-右-顶**那个角（天花板高度，或你想要的盒子高度）再捏一下。捏之前会有一个预览框跟着手指，任一边小于 0.3 米时预览是橙色，捏了会被拒绝。
   - 成功后发送 `room.set {width,height,depth}` 给服务器，并把房间原点存下来。
4. **Show room outline**：显示房间线框和地标（扁平地标是黄色矩形，带深度的地标是黄色线框加半透明的盒子，都带名字）。
5. **用手推光标**：光标当作一个半径 6 厘米的小球（和画出来的光标差不多大）。任一只手的食指指尖伸进球里，光标就沿"指尖 → 光标中心"的方向被推开，停在离指尖正好 6 厘米处（夹回盒子内），发 `cursor.set`（约 20 Hz）。所以手指往哪推光标就往哪走，手指一直顶着就一直带着走；指尖正好在中心时按手的移动方向推。服务器的回传要晚一个来回，所以推的时候按头显自己最近 0.5 秒内发出的位置算，不按快照里落后的 `state.cursor` 算，手指移得快也不会"甩掉"光标。逻辑在 RoomCore 的 `CursorPush.swift`（有测试）。校准时、拖棋子或浏览器面板时、指尖在浏览器面板旁时，以及控制台开着跟随（`state.follow` 不是 `off`）时不推。
   - **跟随**：Mac 控制台点 `Follow my hand` 后，服务器按头显上报的姿态让光标一直浮在食指指尖上方 8 厘米（开启时优先右手，之后一直跟这只手，它离开视野 0.5 秒才换另一只）；点 `Follow me` 则一直在你面前 0.6 米。这是服务器做的（含防跳和平滑，见 `docs/protocol.md`"跟随"），头显 app 只照常上报姿态。同时开着模拟器里的一份时，服务器只用带手部追踪的那台的姿态。AI 在控制台上移动光标时跟随自动关掉。
6. **象棋**：Mac app 里右键 `Place Chessboard` 开局，或在窗口里点 `New game in front of me`（棋盘放在你面前约 0.45 米、低于头 0.5 米处，红方朝你）。轮到红方时，看着一个红子捏住拖动，松手吸附到最近的交叉点并发送 `chess.move`；服务器判为不合规（回 `error`）或 1 秒内状态没变，棋子退回原位。拖棋盘右侧的蓝色把手可以挪棋盘，松手时棋盘转向让红方朝你，并发送 `chess.place`。
7. **抽积木（积木塔）**：你和 AI 轮流从塔里抽出一块积木，拿出来放在塔旁边的桌上（或地上），不放回塔顶；谁让塔倒了谁输，轮到谁时已经没有能抽的了也算输。在窗口里点 `New tower in front of me`（塔放在你面前约 0.55 米、塔底低于眼睛约 0.75 米处），或从 Mac app 开局；`Rebuild tower` 按原位置重搭，`Remove tower` 去掉。
   - 塔是一块深色底板加上浅色木头积木（每块颜色略有不同），默认 12 层、每层 3 块、相邻层交叉摆放。位置和姿态都来自服务器的物理，头显只按快照画、平滑过渡。
   - 轮到你时，能抽的积木（最高层以下、那层不止剩一块的）看过去会有系统的高亮。看着一块捏住（只认看着捏；手指直接碰到积木不会拿起它，而是像真的手指一样轻轻推它，见 `docs/protocol.md`"物理"的软指尖），往外拉：头显发 `tower.grab`，拉动时把手从捏住那一刻起的位移换成房间坐标、最多 30 Hz 发 `tower.drag`，松手发 `tower.release`。积木本身由服务器移动，头显不在本地挪它。拉出塔外再松手，积木就在你松手的地方落到桌上或地上，留在那里；举到塔顶上方再松手，服务器把它摆到塔旁边放一边的那一堆里；没拉出来就松手，积木留在原处，仍然轮到你。
   - 正在被拿或被移动的积木变成琥珀色。塔上方浮着两行状态：第一行如 `Your turn — pinch a block and pull it out`、`Pull it out and put it down beside the tower`、`Setting your block aside…`、`AI's turn`、`AI is taking a block out…`、`Waiting for the tower to settle…`、`Tower fell — you win!`、`Tower fell — the AI wins`、`No block left for you to take — the AI wins`，第二行是两人各抽走了几块，如 `You 3 · AI 2`（中文时是 `你 3 · AI 2`，按 `state.language`）。服务器拒绝时（例如不能抽的积木）这行改为显示原因 2.5 秒。
   - AI 走棋不用你做任何事：它在控制台上选一块，服务器自己把它滑出来，摆到塔旁边放一边的那一堆里（三块一层、层层交叉，像一座小塔；桌上放不下时放到桌边的地上），你看到积木自己动。放在一边的积木还是普通的物理积木，会被碰动，但不算倒塔。
8. **圣诞树**：窗口里 `Christmas trees` 一节，房间里最多 6 棵，各自装饰。`Christmas tree in front of me` 在你面前约 1.2 米的地上再放一棵树（满 6 棵时灰掉，写 `— 6 trees is the most`；离别的树太近时服务器拒绝，原因显示在那棵树上方）；那里有桌子或凳子时服务器把它立在台面上（默认 0.6 米，地上 1.5 米）。有两棵以上时有一排 `Tree` 选择（`Tree 1`、`Tree 2`…，默认最新放的那棵），下面的按钮都只管选中的那棵：`Move Tree 2 in front of me`、`Tree 2 lights`（`Off` / `On` / `Twinkle`，只管挂上的灯亮不亮）、`Pinch hangs`（`Balls` / `Warm lights` / `Colour lights`，捏树枝挂什么，只存在头显上，不发给服务器）、`Tree 2 star` 开关（树顶的星星绕竖轴慢慢转，约 7 秒一圈，光晕始终朝着你）、`Remove all lights from Tree 2`、`Remove all balls from Tree 2`、`Remove Tree 2`，上面每棵树一行写着现状。捏哪棵树的树枝就挂在哪棵上。AI 也可以从 Mac 控制台的右键菜单放树、一个一个地挂球和挂灯、开灯、放星星。
   - 树是程序生成的诺德曼冷杉（`TreeMesh.swift`，没有素材文件）：一根带树皮纹理、往上变细的树干；每 11 厘米左右一轮树枝（至少 9 轮），每轮 7–10 根，轮与轮之间再插几根短的，下面的长、稍微下垂，上面的短、微微上翘，带随机的方位、长短和弯曲（种子固定，所以每次都是同一棵）；每根枝上成对长出侧枝，长的侧枝上再长小枝；枝上贴着用 Core Graphics 画的针叶片（平平的一片针叶，向上折成浅 V 形，下面另有一片朝下的银绿色背面），按离树心远近用深、中、浅（新芽）三种绿；里面一个暗绿色的小芯让枝间的空隙显得深；树干立在一个浅色陶瓷花盆里。枝梢大致碰到 `docs/protocol.md`"圣诞树坐标"那个圆锥，所以挂在圆锥上的球和灯正好在枝梢上。网格按树高（毫米）缓存，只生成一次，同样高的几棵树共用同一套网格（星星、星星的尖、柔光片、树冠的点击形状、球和灯泡的网格和材质也都共用）；新快照里没变的树什么都不重建。1.5 米的树约 14.2 万个三角形（179 根枝、约 2.2 万段针叶片），0.6 米的约 7.2 万个；树本身 5 个网格实体（针叶、木头、芯、花盆加土），针叶是一张 512×256 的 alpha 镂空纹理、低高光的 PBR 材质。
   - 球：亮面上漆的玻璃球（金、银是镜面），顶上一个金属帽和一小段线，挂在圆锥点稍外一点的地方，往下垂，靠在下面的枝梢上。灯：一个个挂上去的小灯泡（暖白、红、绿、蓝、黄、粉），深绿塑料灯座加玻璃泡，尖朝外朝上，插进枝梢约 1 厘米；`On` 时玻璃发它的颜色（中心偏白），外面一圈朝向人的柔光片；`Twinkle` 时每个灯泡按自己的两个慢正弦（频率、相位各不同）独立地明暗，像真的串灯，不是一起闪；`Off` 时是暗的有色玻璃。相邻挂上的灯之间是一根深绿色细电线，路径见 `docs/protocol.md`。灯亮时按高度把灯分成最多 3 组，每组在树里放一个点光源（颜色是这组灯的平均色，闪烁时跟着变暗变亮），让灯照亮周围的针叶；星星上再有一个暖色点光源。真的动态光源按像素算，开销大，所以每棵树最多 4 个，而且只有离头最近的 2 棵树有（每半秒重新挑一次，一共最多 8 个）；其余的树灯泡、光晕和星星照样发光，只是不照亮针叶。只有一棵树时和以前完全一样。几棵树的三角形是相加的：N 棵 1.5 米的树约 N × 14.2 万个（6 棵约 85 万），没有做远近细节层次（LOD）。星星是有棱面的金色五角星，带暖色自发光和一圈柔光，朝房间前面，立在树尖的一根小尖上，不转。树没有碰撞体，方块和积木不会碰到它。
   - 看着树枝捏一下（移动不到 3 厘米算点一下）就在那里挂一个：头显把捏的位置换成 `(angle, t)` 发 `tree.ornament.add`。`Pinch hangs` 是 `Balls` 时挂球，颜色按红、金、银、蓝、绿、白轮着来；`Warm lights` 时挂暖白灯；`Colour lights` 时挂彩灯，按红、绿、蓝、黄、粉轮着来。点的目标还是一个看不见的圆锥，和树的样子无关。看着一个球或灯捏一下就摘掉它（`tree.ornament.remove`）。球看过去会有系统的高亮。拖动不算点，所以不会和推光标、拖棋子、抽积木冲突（那些手势落在各自的东西上）。服务器拒绝时（比如已经 200 个球）树上方显示原因 2.5 秒，按 `state.language` 显示中文或英文。
   - 调试用启动参数 `-AutoEnterRoom YES`：窗口出现时自动进房间，供模拟器截图用。服务器地址存在 `serverHost`（字符串）和 `serverPort`（整数）两个 defaults 里；端口要用 `defaults write … serverPort -int 4598` 写，作为启动参数传进去的是字符串，读不到。

9. **浏览器**：窗口里 `Browser` 一节。`Browser on my right`（已有时是 `Move browser to my right`）在你右手边开一块 1 × 0.65 米的网页面板：头前方 0.8 米、往右 0.55 米、比眼睛低 0.15 米，转向你（位置由服务器按头部姿态算，见 `docs/protocol.md`"浏览器面板"），默认是 Google；`Close browser` 关掉。AI 也可以从控制台开、换网址、挪到你指的地方。
   - 面板是 RealityView 的附件（SwiftUI），里面是一个真的 WKWebView：可以看着点链接、滚动、在输入框里打字。上沿一条标题栏：`Back`、本机网页的标题、`Reload`、关闭（`Close browser`）。大小按 `PhysicalMetric` 换成米，跟着状态里的 `width × height`。
   - 面板下面有一条蓝色拖动条：捏住拖动，面板跟着手走，每秒发约 10 次 `browser.place`，松手再发一次；服务器把它转向你、推离墙和台面，下一份快照到了面板平滑转过去。
   - 网页的 UA 和控制台一样补成 Safari（`applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"`）。visionOS 的 WebKit 要的是桌面网页，默认 UA 是 Mac 的，补完就是 `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15`，和 Mac / visionOS 上的 Safari 一样，Google 登录不会把它当成嵌入的网页视图拒掉。
   - **键盘**：沉浸空间附件里的 WKWebView 点输入框时网页能拿到焦点，但系统键盘不出来（模拟器里也看不到，模拟器还接着 Mac 的硬件键盘，所以真机上系统键盘到底出不出来没法在模拟器里确认）。所以面板有自己的键盘：一块和面板一样宽、约 0.31 米高的键盘挂在拖动条下面（第二个 RealityView 附件），每个键 5 厘米高（约 68 pt，超过 visionOS 60 pt 的最小点击区），看着捏一下就按，有悬停高亮。
     - 出现：点网页里的输入框（任何 frame 里的 text / search / email / url / tel / password / number、textarea、contenteditable）时自己弹出，焦点离开输入框或换页时自己收起；标题栏的 `Keyboard` / `Hide keyboard` 按钮随时手动开关，手动打开的不会自己收起；键盘右下角 `hide` 也能收起。点标题栏的标题进入地址栏：原网址整段选中，第一下按键替换它，`return` 打开（`Browser.resolveAddress`：网址或 Google 搜索），像点了链接一样回报给服务器。
     - 按键：第一行数字 + `delete`，QWERTY 字母，`return`，`shift`（按一下只管下一个字母，再按一下大写锁定 `caps`，再按关掉），`@` `.` `-` `_`，`#+=` 切到符号层（`` ! @ # $ % ^ & * ( ) - _ = + [ ] { } \ | ' " , ; : ? / < > ~ ` . ``），`space`，◀ ▶ 移光标。
     - 打字：一小段 JS 在 WebKit 的客户端 content world 里跑（网页看不到也改不了），只报"有没有输入框拿到焦点"，从不读值。按键时在那个 frame 里执行：先用 `document.execCommand('insertText' / 'delete')`（会按光标和选区插入、触发正常的 beforeinput / input，React 之类的框架也认）；不起作用时退回用 `HTMLInputElement` / `HTMLTextAreaElement` 原生的 value setter 改值、按 `selectionStart/End` 放光标（email 等没有选区的类型就追加 / 删最后一个字），再发 `InputEvent('input')`。`return` 先发 keydown / keypress / keyup Enter，网页没拦就：单行输入框（以及 Google 这种 `role=combobox` 或搜索表单里的 textarea）点表单的提交按钮，没有提交按钮时 `requestSubmit()`；多行 textarea 和 contenteditable 换行。
     - 按键是普通 SwiftUI 按钮，不抢第一响应者，网页里的焦点一直在原来的输入框上。打的字只进网页或地址栏草稿，不发给服务器、不写日志。
     - 键盘开着时，指尖在键盘前面也算"在用面板"，不推光标。
   - **只有这一个浏览器**（`docs/protocol.md`"浏览器镜像"）：状态里的 `seq` 变了就加载状态里的网址；之后网页去了哪里（你点的链接、地址栏、网站跳转、控制台转来的点击）都用 `browser.location {url, title, seq}` 报给服务器，控制台的网址和标题跟着变。cookie 和登录状态只在这里，控制台看到的就是你登录后的页面。
   - 给控制台的画面：开着浏览器、有控制台连着（`state.consoles > 0`）、面板在沉浸空间里显示着时，每 0.1 秒看一次，最多每秒 3 张用 `WKWebView.takeSnapshot`（`afterScreenUpdates = false`，宽 960 像素）截网页视口，在后台线程编成 JPEG（质量 0.6），和上一张一样就不发（至少每 2 秒发一张），作为二进制帧发给服务器。模拟器里测试页每张约 14–34 KB；静止的页面约每 2 秒一张，有变化时约 3 张 / 秒。截图里 `<video>` 等硬件解码的画面可能是黑的或旧的。
   - 控制台转来的输入：点击和滚动用 RoomCore `BrowserInputScript`（客户端 content world 里的 JS：`elementFromPoint` 找到元素，进同源 iframe 和 shadow root，发 pointer / mouse 事件、聚焦、click；跨域 iframe 由子 frame 在文档开始时报的地址找到它的 `WKFrameInfo` 再在里面跑一次），打字和按键用面板键盘同一段脚本，打进最近获得焦点的输入框。事件是脚本造的（`isTrusted` 为 false），`<select>` 的下拉、文件选择框不会弹出。点到输入框时面板键盘会自己弹出（和你自己点一样）。
   - 指尖离面板 12 厘米以内时不推光标（在用网页），拖动条拖动时也不推。

10. **墙面挂饰和画框**：从 Mac 控制台的右键菜单挂，或让 AI 挂（`decor.*`，见 `docs/protocol.md`"墙面挂饰"）。头显只按 `state.decor` 画，每件的背面贴着墙，正面离墙 `d`，位置和大小全部来自 RoomCore 的 `Decor.swift`。窗口里 `Wall decorations` 一节写着墙上有几件、几个画框、各叫什么。
   - 全部程序生成（`DecorMesh.swift` + `DecorTextures.swift`，没有素材文件），PBR 材质加环境光，每件下面一张按轮廓画的柔和接触阴影。中号的大致三角形数：画框 90–170（4 种款式：木纹、黑漆、做旧金、白漆；线条有截面、四角斜接；可选带 45° 斜边的卡纸；背板；玻璃是 6 % 不透明的光滑高光层，不会把画盖白）、花环约 3.1 万（几圈松枝、冷杉和雪松小枝、红浆果、松果、小彩球、带金边的红色蝴蝶结和两条燕尾）、钟约 3.8 千（黑色外壳、黄铜圈、带数字和刻度的表盘、玻璃罩，三根针按本地时间走，秒针每秒跳一下带一点回弹）、中国结约 1.5 万（盘长结编织、两侧耳圈、挂绳、玉珠、流苏）、福字约 800（红色菱形纸、金色楷体福字和边框，纸边微微翘起）、圣诞袜约 6 千（红毛毡、绿色袜跟袜尖、白色毛绒袜口、挂绳）、彩旗约 3.8 千（下垂的绳和红金绿交替的双面三角旗，和 `Decor.buntingFlags` 一致）。
   - 网格和材质按种类 + 尺寸 + 款式（画框再加卡纸和图片比例）缓存，在后台一件一件生成（福字纹理在调试构建里约 1.6 秒），生成好之前那件先不显示；同样的几件共用同一套网格和材质；新快照里没变的挂饰什么都不重建。
   - 画框里的图片：从 `Decor.imageURL(server:id:)` 异步下载，用 ImageIO 按 EXIF 方向转正、缩到最长边 1280 像素，内存里留着正在用的和最近 6 张，磁盘缓存在 `Caches/DecorPictures/<id>`（id 是内容哈希，不会过期）；失败按 2、4、8… 秒重试，最多 30 秒一次。换图时旧图留到新图好了才换；空画框显示一张奶白色的衬纸（线性反照率约 0.5，不是接近 1 的纯白，也不发光；有纸浆云纹、短纤维、淡淡的帘纹、偶尔的小黑点，四边被画框压着稍暗），上面照样有玻璃。

11. **球、气球和骰子**：由 Mac 控制台的右键菜单或 AI 放（`prop.add`、`dice.place`，见 `docs/protocol.md`），服务器跑物理，头显只画快照、发抓和放的意图。窗口里 `Balls, balloons and dice` 一节写着有几个球（哪几种）、几个气球（颜色、心形）、谁在你哪只手里，每套骰子一行：`Dice 1: covered, 5 dice`、`Dice 1: 3 + 5 + 1 = 9`、`(rattling)`，下面一行操作提示。
   - **样子**（全部程序生成，没有素材文件；贴图 Core Graphics 画，底色 + 法线 + 粗糙度，PhysicallyBasedMaterial）：
     - 足球：截角二十面体的 12 块黑五边形、20 块白六边形，缝线凹槽和针脚，略带清漆光泽；篮球：橙色颗粒皮面（Worley 小凸点）、8 条黑色凹槽（两个大圆加两侧的弧）；沙滩球：红白蓝白黄白 6 瓣、两头白色圆帽、焊缝、一个小气嘴，半透明的亮面塑料；网球：荧光黄绿毛毡、白色的弧形胶缝；弹力球：品红和青色的大理石纹、白色折痕、黄色小点、一圈合模线。大球 96 段（约 1.8 万三角形），小球 48 段（约 4600）。
     - 气球：圆气球是上宽下窄的水滴形，底下一个收口、打结的小圈和结，乳胶半透明、下面渐亮，金色是金属感；心形是铝膜气球，鼓起的心形加一圈压过的封边和扁平的气嘴，铝膜褶皱，金属反光（约 1.6 万三角形）。线是 12 段（空气球 5 段）的细线，按 verlet 绳子摆动：氦气球的 1.2 米线垂着跟着晃，碰到地面和桌面会弯着躺下；停稳后不再算。
     - 骰子：象牙白的圆角立方体（约 1200 三角形），半球形凹点，1 和 4 点是红色（中国骰子）；面的排法和 RoomCore `DiceSpec.faces` 一样，所以朝上的面就是服务器的 `value`（RoomCore 有 4000 个随机姿态的测试）。骰盅是深红皮面，两圈金边、顶上金色花托和圆钮，里面是深红绒布衬里；托盘是深色木头圆盘，绿色绒面，一圈金线。扣着（`covered`）时骰子没有姿态，不画。
     - 每样东西下面有一块柔和的接触阴影，落在下面的地面或桌面上，离得越高越淡越大，0.9 米以上没有。
   - **动起来**：每个道具都比最新的快照晚约一份快照画（按快照间隔自适应，20–90 毫秒），位置线性插值、姿态球面插值，所以服务器 30 Hz 不均匀的快照也画得平滑；球按服务器的四元数滚动。一下子跳很远（大于 0.6 米、像 14 m/s 以上）时直接跳过去，不拉一条轨迹。拿在手里的球按你此刻的指尖画（加上服务器里球和指尖的偏移），不等快照；服务器把它挡住（桌子、墙）时按快照画。
   - **抓和扔**（只用手，不用看着捏）：
     - 拇指和食指在一个道具表面 4.5 厘米以内（小东西 3 厘米）捏下去（指尖间距小于 1.5 厘米），头显发 `prop.grab {id, hand}`；手指张开（大于 3.5 厘米）发 `prop.release {hand}`，服务器按手最后的速度把它扔出去。半径 9 厘米以上的大球（足球、篮球、沙滩球）也可以直接握住：掌心离球面 5 厘米以内、手指弯着、至少两根指尖贴着球面（3.5 厘米以内）就算抓住，手张开就放。服务器自己的判断是指尖离表面 12 厘米以内。
     - 一只手一次只拿一样。手能抓到的那个东西会微微发暖色的光（高亮），拿在手里时不亮。
     - 骰子：骰盅扣着时捏骰盅的侧面拿起整套（托盘、骰盅、骰子一起），拿着摇就会有哗啦哗啦的声音（`shaking`），放下松手；捏骰盅顶上的钮（或扣着时的骰盅）揭开骰盅看点数；揭开后可以捏单个骰子拿起来扔。服务器忙着（比如正在揭开）时会拒绝。
     - 服务器拒绝时（太远、已被拿着、骰盅扣着等），手边显示原因 2.5 秒，按 `state.language` 中文或英文（RoomCore `Prompts`）。被拒绝后这次捏合作废，张开手再捏才会再试。
     - 不冲突：校准时（两次捏合还没完成）不抓道具；捏合一开始就在道具上时，这一下算抓道具，象棋、积木塔、圣诞树、浏览器的看着捏手势这次都不理。推光标照旧。
   - **声音**（合成的，没有音频文件，RealityKit 空间音频从东西本身的位置发出）：每种球不同的弹跳声（足球闷、篮球"嘭"带回响、沙滩球软、网球和弹力球脆），按落地速度定响度；气球轻碰的"噗"；骰子落下的哒哒声；骰盅揭开时的摩擦声、扣下的木头声；摇骰盅时循环的闷哗啦声，停下时淡出再来一下骰子落定。同时最多约 6 个声音，0.5 秒内多的不放。
   - **怎么验证**：
     - 逻辑：`cd visionos/RoomCore && swift test`（插值、碰撞、绳子、骰子朝上的面、抓的判断、状态行都有测试）。
     - 样子：在 Mac 上用 RealityKit 的 `RealityRenderer` 离屏渲染（和头显同一个引擎），把 `PropGeometry.swift`、`PropTextures.swift`、`PropMesh.swift` 链进一个依赖 RoomCore 的小 SwiftPM 可执行程序（会话的临时目录里，不进仓库），输出每种球的近景、两种气球的正面和侧面、托盘上 6 个骰子显示 1–6 点、骰盅外面和里面，逐张看过。

## 已知限制

- **自动扫描**：只认 ARKit 平面分类里的 wall、floor、ceiling、table、seat、door、window，其他东西（柜子、床、电视、植物等）不变成地标。房间只能是一个长方体：L 形或斜墙的房间按主方向的外接矩形算。扫出来的家具只是地标（画框、给 AI 看），方块还不会和真实的桌子碰撞。扫描和平面换算只在代码层面写好，**没有在真机上验证**：Vision Pro 1 代实际能报出哪些分类、`RoomTrackingProvider` 在它上面是否可用，都按 SDK 接口假设；房间追踪不可用时退回用全部平面。不准的话用 `Calibrate by hand`。

- **校准持久化**：校准结果存在 UserDefaults（原点、朝向、尺寸），同时加了一个 ARKit `WorldAnchor`。visionOS 每次打开沉浸空间都会把世界原点重设到你脚下，所以单靠 UserDefaults 的数值只在世界原点不变时有效；WorldAnchor 被系统重新定位到后（控制窗口显示 `world anchor found`）会自动纠正位置。WorldAnchor 这条路径只在代码层面写好，**没有在真机上验证**；如果房间看起来偏了，重新校准。服务器那边会把房间尺寸和地标存盘（见 `docs/protocol.md`"存盘"），所以只是重启服务器（或 Mac app）不用重新扫描。
- **没有摄像头画面**：Vision Pro 的主摄像头画面只对企业开发者账号开放，本 app 不回传画面。
- **模拟器**：本机目前没装 visionOS 模拟器运行时（只装了 iOS 的），所以只做了编译验证。装上后（Xcode > Settings > Components）模拟器里没有手部追踪：不会上报姿态、不能校准、不能用手推光标，但能连服务器、渲染状态，并能用模拟的捏合（鼠标）拖棋子和棋盘。模拟器里连 `localhost` 即可。
- **服务器以房间尺寸为准**：服务器把每边夹在 0.5–50 米；校准出小于 0.5 米的边时，服务器上的尺寸会比本地测的大。
- 手势判断是简单的关节距离比，`pointing` 需要食指伸直且中指、无名指、小指里至少两根弯曲。
