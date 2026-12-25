# 开发说明

给参与开发的人和编码 agent 看。介绍和安装见 `README.md`。

让能操作电脑的 AI 以"光标加气泡"的形态出现在用户的真实房间里。房间是一个盒子，沿深度切成层。Mac 上的原生控制台 app 主区域是房间的 3D 视图；AI 主要靠目标和相对移动来移动光标：侧栏的 `Go to`（用户、手指指的地方、地标、棋盘、积木塔、圣诞树、骰子、浏览器面板）和 `Nudge`（按用户的视角左右、上下、近远挪一步），放东西用 `Place at cursor`。二维方格是兜底：到不了的任意点才切到 Front 视图（一次一层，点击给出左右和上下，当前层给出前后）或 Top 视图（从上往下看，点击给出左右和前后）去点；右键菜单（放树、球、骰子、挂饰、浏览器，抽积木等）也只在方格上。AI 只看并点击控制台。

头显是 Vision Pro，原生 visionOS app 在 `visionos/`（XcodeGen 工程，构建和安装方法见 `visionos/README.md`）。Mac 控制台是原生 SwiftUI app，在 `macos/`（构建方法见 `macos/README.md`），界面参考了 Hank 演示里的 Slice。状态服务器用 Bun 写，在 `server/` 和 `shared/`。两个 app 共用 Swift 包 `visionos/RoomCore`。

## 约定

- 运行时用 Bun，不用 Node、npm、vite 等；服务用 `Bun.serve()`。
- 一个改动一次提交。
- 服务器和 `shared/` 用 TypeScript，测试用 `bun test`。没有网页前端。
- 两个 app 用 Swift（SwiftUI；头显加 RealityKit/ARKit，Mac 加 SceneKit），工程用 XcodeGen 从 `project.yml` 生成，生成的 `.xcodeproj` 和 `build/` 不进 git。不依赖界面框架的逻辑放进 `visionos/RoomCore`，用 `swift test` 测。
- 协议或换算改动时，`shared/*.ts`、`visionos/RoomCore` 和 `docs/protocol.md` 一起改，定义（层、朝向词、视野阈值等）保持一致。
- 控制台界面文字用英文；文档用中文，根目录 README 另有英文版。
- 测试和文档里的房间尺寸、家具位置一律用虚构的，不要把 `data/` 里自己家的数据抄进来。
- 控制台要对鼠标友好、截图可读：大按钮，点击即生效，状态尽量写成文字，控件带无障碍标签。移动以目标按钮（`Go to`、`Nudge`）为主，主视图是 3D 房间；只有一张通用方格作兜底，东西从 `Place at cursor` 或方格的右键菜单放，不为某个场景（如象棋）单独做界面。

## 运行和测试

```sh
bun install
bun run dev        # 热重载启动服务器，端口 4517（可用 PORT 环境变量改）
bun run start      # 不带热重载
bun test           # 坐标换算、状态 reducer、象棋规则、积木塔、圣诞树、球气球骰子、墙面挂饰、图片、物理、WebSocket 集成测试
bun run typecheck  # tsc --noEmit

cd visionos/RoomCore && swift test          # 共用 Swift 逻辑的单元测试

cd macos && xcodegen generate && xcodebuild -project RoomConsole.xcodeproj \
  -scheme RoomConsole -destination 'platform=macOS' -derivedDataPath build build
open macos/build/Build/Products/Debug/RoomConsole.app   # 端口上没服务器时它自己启动 bun

cd visionos && xcodegen generate && xcodebuild -project RoomHeadset.xcodeproj \
  -scheme RoomHeadset -destination 'generic/platform=visionOS Simulator' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

- WebSocket：`ws://localhost:4517/ws?role=console|headset`
- `http://localhost:4517/health` 返回 `{"ok":true}`；`http://localhost:4517/` 是几行纯文本状态。

## 目录

```
docs/protocol.md   消息格式和坐标约定，改协议时同步更新
shared/
  coords.ts        坐标换算：层中心、深度求层、地标跨层、方格 uv→xy、视野、朝向词、射线求交
  chessboard.ts    象棋棋盘坐标：交叉点 ↔ 房间坐标
  tree.ts          圣诞树（最多 6 棵）：形状（树干、树冠圆锥、球的位置、灯串、星星）、放置（立在台面或地上）、命名 Tree N、重叠判断、手指射线指到哪棵树的哪里
  browser.ts       浏览器面板：朝向约定、放在用户右手边、挪到指的地方（推离墙和台面）、网址校验
  browserMirror.ts 浏览器镜像：头显网页画面的二进制帧格式、控制台发给头显网页的点击 / 滚动 / 打字 / 后退消息
  props.ts         球、气球、骰子（最多 60 个球和气球、4 副骰子）：真实尺寸和弹性、托盘骰盅骰子的形状、骰子的面和朝上判断、消息校验
  decor.ts         墙面挂饰（最多 60 件）：画框、花环、挂钟、中国结、福字、圣诞袜、彩旗的真实尺寸，墙面坐标、挂到指的墙上、命名、重叠判断、读回校验
  xiangqi.ts       象棋规则（纯函数）：合法走法、将军、将死、ICCS 记法、悔棋重放
  mesh.ts          房间网格（真实房间的形状）：RMSH 二进制格式和上限、读写校验、从头显的原始表面构建（翻面、裁剪、去天花板、按格子简化）
  protocol.ts      状态和消息类型，parseClientMessage 校验
server/
  index.ts         入口
  app.ts           Bun.serve：/ws、/health、/ 纯文本状态、广播、姿态限流 20 Hz、头显连接计数
  state.ts         初始状态和纯函数 reduce；applyMessage 处理 chess.*、tower.*、tree.*、browser.* 和 placement.undo 并给出拒绝原因
  props.ts         球、气球、骰子的纯函数 reducer：放、拿走、谁拿着什么、扔给用户、骰子要做的动作，给出拒绝原因
  propsSim.ts      球、气球、骰子的物理：弹跳滚动、氦气球上飘、腿踢、手拿和扔、摇盅揭盅扣盅、骰子不漏出盅、停稳后读点数
  decor.ts         墙面挂饰的纯函数 reducer：挂、挪、改大小、换画框样式和图片、摘掉
  mesh.ts          房间网格的存取：POST / GET / DELETE /mesh，和当前房间对不上时 409，存在 data/room-mesh.bin
  images.ts        画框的图片库：POST /images 上传 JPEG / PNG，GET /images 和 /images/<id>，按内容哈希命名，存在 data/images/
  physics.ts       权威物理（Rapier）：方块刚体、地面墙壁棋盘、手的运动学球
  persist.ts       房间布局（尺寸、层数、地标、墙上挂饰）存盘和读取
  scene.ts         房间里放的东西（方块、圣诞树、球、气球、骰子、象棋、积木塔、放置记录）存盘和读取
macos/             Mac 控制台 app RoomConsole（SwiftUI，见 macos/README.md）：右键放球、气球、骰盅和挂墙面挂饰，Dice 一栏摇盅揭盅，方格和 3D 预览画出它们，给画框选图 / 粘贴 / 拖进图片并上传
visionos/          Vision Pro 头显 app RoomHeadset（见 visionos/README.md）：程序生成的球、气球、骰子和墙面挂饰（PBR 贴图），用手捏或握住道具抓起来扔，合成的道具音效，画框里显示服务器上的图片
  RoomCore/        两个 app 共用的 Swift 包：协议模型、层/视图/朝向换算、方格视口、象棋规则、手势、校准、浏览器镜像（画面帧、输入、点击滚动的 JS）和面板键盘、从用户站的位置看圣诞树、球气球骰子（Props.swift）、墙面挂饰和图片地址（Decor.swift）
    PropMotion.swift   头显画道具：晚一份快照插值、瞬移直接跳、弹跳检测（给音效）、气球线的 verlet 绳子和系在气球下的哪一点
    PropGrab.swift     头显用手抓道具：捏和握的判断、离哪个道具最近、骰盅骰子的抓取 id
    PropShapes.swift   骰子点数在贴图和骰子上的位置（朝上的面和服务器一致）、房间坐标到 RealityKit 的镜像
    PropStatus.swift   头显窗口里球、气球、骰子的状态行和操作提示
    PropsConsole.swift 控制台的球、气球、骰子：菜单文字和数量上限、位置和状态行、不能用的原因、点数和总和、点选、骰子放大画法和投影点
    DecorConsole.swift 控制台的墙面挂饰：Front / Top 视图点击挂到哪面墙、预判太大和重叠的拒绝、点选、状态行
    PictureUpload.swift 图片转成转正的 sRGB JPEG（最长 2048 像素、最多 8 MB），解析 /images 的回答
    RoomMesh.swift     房间网格：和 shared/mesh.ts 同样的格式和构建（同样的字节）、ARKit 网格锚点换到房间坐标、渲染用的镜像、控制台的网格状态行
    LandmarkFit.swift  按房间网格校正地标：每个桌子、座位的平面顶、建议盒子、small / big 分级、没有地标的新台面（LandmarkFitText.swift 是控制台面板的文字）
    Room3DLayout.swift 控制台 3D 视图的几何：镜头按房间盒子和视图宽高比框住整个房间（CameraFit），字签重叠时按重要程度取舍（LabelLayout）
agent/README.md    Skydive 的接法、给它的说明、打招呼场景的验证办法（没有代码）
```

## 关键设计

- 物理只在服务器上跑（60 Hz 步进，有方块在动时约 30 Hz 广播），客户端只画快照。棋子不是物理刚体。
- 服务器是唯一的事实来源。客户端只发意图消息，收到完整 `state` 快照后再渲染，不在本地改状态。
- 服务器把房间尺寸、层数、地标和挂饰存到 `data/room-layout.json`（`ROOM_LAYOUT_FILE` 可改，`data/` 不进 git），把放的东西（方块、圣诞树和它上面的装饰、球、气球、骰子、象棋、积木塔、放置记录）按静止的样子存到 `data/room-scene.json`（`ROOM_SCENE_FILE` 可改），启动时都读回；头显、光标、气泡、跟随、浏览器和提示语言重启后回到初始值。初始状态没有地标。测试里的 `startApp` 不给 `layoutFile` / `sceneFile`，不碰磁盘。
- 房间网格（真实的墙、地面、家具的形状）：头显用 ARKit 场景重建拿到网格，用 RoomCore 构建成 RMSH 二进制后 `POST /mesh`；服务器只存最新一份（不进 WebSocket 状态，状态里只有 `mesh` 的 id、数量和房间尺寸），存在 `data/room-mesh.bin`（`ROOM_MESH_FILE` 可改）；换成别的尺寸的 `room.set` 会清掉它；控制台 `mesh.id` 变了就 `GET /mesh`，在 3D 视图里画成浅灰色实体。见 `docs/protocol.md`"房间网格"。控制台的 `Fit landmarks to mesh` 用网格给地标算建议盒子（RoomCore 的 `LandmarkFit`），人看过后用 `landmark.update` 原地改（`placement.undo` 能撤）；头显重新扫描会覆盖对自动名地标的校正。
- 控制台的 `Go to`、`Nudge`、`Place at cursor` 只发已有的消息（`cursor.set`、`object.add`、`chess.start` / `chess.place`、`tower.start`），换算在 `RoomMath`（`Nudge` 和 `shared/coords.ts` 的 `nudge` 一致）。
- 控制台的当前层由 `cursor.z` 推出，没有单独的"选中层"状态；换层就是把光标移到该层中心。用户在头显里推光标，控制台的层会跟着变。
- 地标是长方体（`x,y,z` 是中心，`w,h,d` 是三边），在它跨的每一层都画出来。
- 只有一个浏览器：头显里的 WKWebView。控制台的 `Browser view` 显示它每秒几张的画面（二进制帧，服务器只转发、记住最新一张，不进状态、不存盘），控制台的点击、打字、滚动作为消息转给头显的网页执行；头显用 `browser.location` 报网页现在的网址和标题。见 `docs/protocol.md`"浏览器镜像"。
- 放置记录 `placements` 在状态里，`placement.undo` 撤最近一次放置（方块、地标、开局、积木塔、某一棵圣诞树连同它的装饰）。
- 坐标：原点在盒子前左下角，x 右、y 上、z 往里，单位米。RealityKit / SceneKit 是右手系，渲染时 z 取反。细节见 `docs/protocol.md`。
