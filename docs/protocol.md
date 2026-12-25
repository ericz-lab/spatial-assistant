# 通信协议与坐标约定

状态服务器（`server/`）持有全部状态，是唯一的事实来源。Mac 控制台 app（`macos/`，`role=console`）和 Vision Pro 头显 app（`visionos/`，`role=headset`）都是 WebSocket 客户端。协议是纯 JSON。

类型定义以 `shared/protocol.ts` 为准，换算函数在 `shared/coords.ts`（棋盘换算在 `shared/chessboard.ts`，象棋规则在 `shared/xiangqi.ts`，积木塔的几何和规则在 `shared/tower.ts`，圣诞树的形状和放置在 `shared/tree.ts`，浏览器面板的位置和网址校验在 `shared/browser.ts`，浏览器镜像的画面帧和输入消息在 `shared/browserMirror.ts`，墙面挂饰的几何、尺寸和消息校验在 `shared/decor.ts`）。Swift 版在 `visionos/RoomCore`（`Protocol.swift`、`RoomMath.swift`、`XiangqiRules.swift`），两个 app 共用。改协议时几处一起改。

## 连接

- 地址：`ws://<Mac 的地址>:4517/ws?role=console` 或 `?role=headset`。`role` 缺失或取其他值时返回 HTTP 400。
- 每帧一条 JSON 文本消息，每条都有 `type` 字段。唯一的例外是头显浏览器的画面：二进制帧，见下文"浏览器镜像"。
- 连上后服务器立刻发一份完整的 `state` 快照；之后每次状态变化都再发一份完整快照（不发增量）。
- 由 `headset.pose` 引起的广播限流到约 20 Hz（间隔 50 ms）；其他消息引起的变化立即广播。
- 格式不对的消息（不是 JSON、缺字段、类型不对、数字不是有限值、未知 `type`）一律静默忽略，连接不断开。多余字段丢弃。
- 例外：格式正确但被规则拒绝的消息（象棋：不该你走、走法不合法、没有对局等；积木塔：没有塔、不该你、那块不能抽等；浏览器：没有面板、网址不行；`placement.undo`：没有可撤销的），服务器只给**发送者**回一条 `{ "type": "error", "reason": "...", "code": "..." }`，状态不变，也不广播。`reason` 是英文短句（控制台显示它，测试也读它）；积木塔、象棋和 `placement.undo` 的拒绝另带一个稳定的 `code`（见下文"错误消息"），头显按 `state.language` 把它换成对应语言的提示，其他拒绝没有 `code`。客户端收到不认识的 `type` 应忽略。
- 物理运行时（有方块或积木在动，或者积木塔正在走一步），服务器按约 30 Hz 广播快照；全部睡着后再发最后一份，然后不再因物理广播。
- 只有 `role=headset` 的连接发的 `headset.pose` 才生效。
- 至少有一个头显连接时 `headset.connected` 为 `true`；最后一个头显断开时，头和手的数据清空。
- 同时开着多个头显连接时（例如真机 Vision Pro 加上 Mac 上 visionOS 模拟器里的一份），只采用其中一个"姿态源"的 `headset.pose`，其余连接的姿态静默丢弃（不回 `error`）；它们发的其他消息（`cursor.set` 等）照常处理。选姿态源的规则（`server/poseSource.ts`，有测试）：
  - 带着被追踪到的手（任一只手的 `indexTip` 或 `palm` 不为 `null`）的姿态，立刻让它的连接成为姿态源，说明那是一台真在追踪的设备。
  - 否则姿态源只要最近 2 秒内发过姿态就一直保持。
  - 没有姿态源时（还没有、它断开了、或者它 2 秒没发姿态），下一个发姿态的连接成为姿态源。
  - 姿态源断开而还有别的头显连着时，头和手的数据先清空，等新的姿态源发来姿态。
  - `/` 页面在有 2 个及以上头显时多一行，例如 `Pose source: headset 2 of 2 (has hand tracking)`（编号按连接先后）。
- 服务器路由：`/ws` WebSocket，`/health` 返回 `{"ok":true}`（Mac app 用它探测服务器在不在），`/images`、`/images/<id>` 是画框用的图片（见下文"图片"），`/mesh` 是房间网格（见下文"房间网格"），`/` 返回几行纯文本状态（头显连接数、多个头显时的姿态源、方块数、对局状态、积木塔状态、圣诞树、浏览器、球和气球、骰子、挂饰和图片数、跟随）。挂饰那一行例如 `Decor: none, 0 pictures stored`、`Decor: 3 on the walls, 5 pictures stored`。挂饰后面是房间网格一行，例如 `Mesh: none`、`Mesh: 38512 triangles, 21034 vertices (698 KB), for a 6.24 x 2.70 x 9.38 m room, updated 2026-12-20T21:04:00.000Z`。圣诞树先是一行 `Trees: none` 或 `Trees: 2`，再每棵一行，例如 `Tree 1: at (2.70, 0.00, 2.00) on the floor, 1.50 m, 7 balls, 5 lights, lights on, star on`（立在台面上时是 `on Table 2`）。浏览器那一行例如 `Browser: none`、`Browser: Google — https://www.google.com/ (panel 1.00 x 0.65 m, seq 3)`（标题还没报上来时写 `(loading)`）。积木塔那一行例如 `Tower: none`、`Tower: playing, ai to move, taken human 1 ai 0`、`Tower: playing, human to move (held), taken human 1 ai 1`（不在 `idle` 时括号里写 `phase`）、`Tower: human_wins (fell), taken human 3 ai 3`（括号里是 `endReason`）；最后是两人各抽走了几块。球和气球一行，例如 `Props: none`、`Props: 2 balls (soccer, tennis), 1 balloon (red helium); Ball 1 in the right hand`；骰子先是 `Dice: none`，或每副一行，例如 `Dice 1: covered, 5 dice`、`Dice 1: open, 3 + 5 + 1 + 6 + 2 = 17`、`Dice 1: open, rolling`（还没停稳），有动作时末尾加 `(shake)` 之类。不再提供网页。

## 坐标约定

房间是一个长方体盒子，单位米。

- 原点：盒子**前面、左边、地面**的那个角。
- `x` 向右（宽度方向），`y` 向上（高度方向），`z` 从前面往里（深度方向）。
- 默认房间 宽 4 × 高 2.5 × 深 4 米。尺寸范围每边 0.5 到 50 米。
- 盒子沿 `z` 切成 `N` 层，默认 32 层，可调范围 1 到 64。层号从 1 开始。
  - 第 `i` 层是深度 `(i−1)·depth/N` 到 `i·depth/N` 的一片；中心深度 `z = (i − 0.5) · depth / N`。
  - 给定深度求层号：`floor(z / depth · N) + 1`，再夹到 1..N。正好落在分界上的点归更深的那一层。
- 控制台的 Front 视图显示一层，视角是从前面往里看。点击位置 `u`、`v` 取值 0..1，`u` 从左到右，`v` 从上到下：
  - `x = u · width`
  - `y = (1 − v) · height`
- 控制台的 Top 视图从上往下看整个房间，不切层：横向是 `x`，纵向是 `z`，远墙（`z = depth`）在上，`x = u · width`、`z = (1 − v) · depth`；点击时光标的 `y` 保持不变。换算在 `RoomCore` 的 `RoomMath` / `GridViewport`。
- 朝向文字（`Facing ...`）由头部朝向向量 `forward` 决定（`shared/coords.ts` 的 `facingLabel`，Swift 版 `RoomCore` 的 `RoomMath.facingLabel` 与之一致）：
  - 仰角或俯角超过 45°（`|y| > √(x² + z²)`）时为 `up` / `down`。
  - 否则按水平方位角分成 8 个 45° 扇区，每个扇区以坐标轴或对角线为中心（边界在 ±22.5°）：`front`（`-z`，看向 z=0 的前墙）、`front right`、`right`（`+x`）、`back right`、`back`（`+z`）、`back left`、`left`（`-x`）、`front left`。
  - 所以站在前面往盒子里看，显示的是 `Facing back`。
- "在视野里"：光标相对头部正前方的夹角不超过 45° 时显示 `Likely in view`，否则 `Out of view`。距离是头到光标的直线距离（米）。控制台状态行格式：`Headset   Layer 15 · Facing front left`、`Cursor   Layer 9 · 0.97 m · Likely in view`。
- `Come back to me`：把光标放到头部正前方 0.6 米处（超出盒子时夹回盒子内）。
- 手指指向：从指尖沿方向射出一条射线，取它碰到盒子表面的点。起点在盒子内时取射线离开盒子的点（墙、地面或天花板）；在盒子外时取进入点。
- `Step the way I'm pointing`：光标沿指尖 → 射线落点的方向走 0.30 米（`STEP_DISTANCE`，Swift 版 `RoomMath.stepDistance`），夹回盒子内（`RoomMath.step`）。
- `Nudge`（`Left`、`Right`、`Up`、`Down`、`Closer`、`Further`）：不用手势，按用户的视角把光标挪一步，每次 0.30 米。函数是 `shared/coords.ts` 的 `nudgeVector` / `nudge`（Swift 版 `RoomMath.nudgeVector` / `RoomMath.nudge`）。
  - 有头显姿态时：`f` 是头部 `forward` 去掉 `y` 后归一化；水平长度不到 0.1（几乎正对上下看）时用 `(0, 0, 1)`。`right = (f.z, 0, −f.x)`，`left` 取反（房间坐标是左手系，面朝 `+z` 时右边是 `+x`）。`up` / `down` 是 `±y`。
  - `closer` / `further` 沿头到光标的水平连线：`u` 是 `(光标 − 头)` 去掉 `y` 后归一化，`further = +u`，`closer = −u`；水平距离不到 0.05 米时 `u` 用 `f`。`closer` 不让光标离头的水平距离小于 0.30 米（`NUDGE_MIN_HEAD_DISTANCE`）：步长缩短到正好停在 0.30 米，已经在 0.30 米以内时步长为 0，按钮灰掉并写 `Already next to you`。
  - 没有头显姿态时按房间坐标轴：`left = −x`、`right = +x`、`further = +z`、`closer = −z`，界面写 `room axes (no headset)`。
  - 结果夹回盒子内，按钮发普通的 `cursor.set`，服务器的 `placeCursor` 再做最后的夹取和抬到台面上方。

### 给 visionOS / RealityKit 的提示

本协议的房间坐标是左手系（x 右、y 上、z 往里）。RealityKit 和 Three.js 都是右手系，`-z` 为前方。渲染时把房间点 `(x, y, z)` 放到 `(x, y, −z)`（相对房间原点锚点），上报头和手时再把 `z` 取反回来。`forward` 向量同理。

- 方块的旋转四元数 `q = {x, y, z, w}` 是房间坐标系里的；换到 RealityKit / Three.js 时取 `(−x, −y, z, w)`（z 镜像下四元数的换法）。
- 棋盘的 `yaw` 是绕房间 `+y` 的角度（见下文"象棋棋盘坐标"）；换到 RealityKit / Three.js 时是绕 `+y` 转 `−yaw`，棋盘局部点 `(lx, 0, lz)` 放在实体局部 `(lx, 0, −lz)`。
- 积木的 `q` 和方块的一样是房间坐标系里的，同样取 `(−x, −y, z, w)`；积木实体的局部 x 是长边（尺寸 `l × h × w`，见下文"积木塔坐标"）。塔底板的 `yaw` 换法同棋盘。

### 象棋棋盘坐标

换算函数在 `shared/chessboard.ts`，有测试。

- 交叉点用 `(file, rank)` 表示：`file` 0..8（路），`rank` 0..9（行）。`rank 0` 是红方底线，`file 0` 是红方左手边那一路。黑方底线是 `rank 9`。
- 棋盘局部坐标（米），原点在棋盘中心、棋盘**上表面**：
  - `lx = (file − 4) · cell`
  - `lz = (rank − 4.5) · cell`
  - `cell` 是相邻交叉点间距，默认 `0.045`。
- 局部 → 房间（`yaw` 弧度，绕 `+y`）：
  - `room.x = board.x + lx·cos(yaw) + lz·sin(yaw)`
  - `room.z = board.z − lx·sin(yaw) + lz·cos(yaw)`
  - `room.y = board.y`
- 房间 → 局部（逆变换）：`dx = room.x − board.x`，`dz = room.z − board.z`，`lx = dx·cos(yaw) − dz·sin(yaw)`，`lz = dx·sin(yaw) + dz·cos(yaw)`；最近的交叉点 `file = round(lx/cell + 4)`，`rank = round(lz/cell + 4.5)`，超出 0..8 / 0..9 时视为不在棋盘上。
- 所以 `yaw = 0` 时红方坐在 z 小的一侧（前面），面朝 `+z`；黑方在 z 大的一侧。`yaw` 为正时棋盘的 `+lz` 方向转向 `+x`。
- 棋盘实体（物理碰撞体、渲染用）：一块薄板，局部尺寸 宽 `10·cell`（x 方向）× 深 `11·cell`（z 方向）× 厚 `0.02` 米，上表面在 `board.y`。
- 河界在 rank 4 和 rank 5 之间；九宫是 file 3..5 × rank 0..2（红）和 rank 7..9（黑）。

### 积木塔坐标

换算和规则函数在 `shared/tower.ts`，有测试（Swift 版在 `RoomCore`）。

- 积木尺寸（米）：长 `l = 0.15`，宽 `w = 0.05`，高 `h = 0.03`。三块并排正好是 `l × l` 的正方形。
- `base = {x, y, z, yaw}`：塔底板**上表面**的中心（房间坐标），`yaw` 是绕 `+y` 的弧度，和棋盘同一套约定，服务器归一到 `[0, 2π)`。塔局部 → 房间：
  - `room.x = base.x + lx·cos(yaw) + lz·sin(yaw)`
  - `room.z = base.z − lx·sin(yaw) + lz·cos(yaw)`
  - `room.y = base.y + ly`
- 底板：一块 `(l + 0.06) × 0.02 × (l + 0.06)` 的薄板（静态碰撞体），上表面在 `base.y`。
- 第 `k` 层（0 是最底层）的第 `s` 格（`s` 为 0、1、2；给人看时写成 `A`、`B`（中间）、`C`，例如第 3 层中间那块写 `3B`，层号从 1 数）：
  - `k` 为偶数：长边沿塔局部 x，中心在局部 `(0, (k+0.5)·h, (s−1)·w)`；
  - `k` 为奇数：长边沿塔局部 z，中心在局部 `((s−1)·w, (k+0.5)·h, 0)`。
- 积木自己的局部 x 是长边（半尺寸 `l/2, h/2, w/2`）。它的旋转只有绕 `+y` 的转角：偶数层是 `yaw`，奇数层是 `yaw − π/2`（这样局部 x 指向塔局部 `+z`）。转角 `θ` 的四元数是 `(0, sin(θ/2), 0, cos(θ/2))`，和棋盘薄板一样。状态里的 `q` 是物理读回来的实际旋转。
- 抽出来的积木**拿出塔外，放到塔旁边**（桌面或地上），不往塔顶上放，所以塔只会越来越空，不会变高。积木的 `level`、`slot` 一直是它在塔里的位置；被抽走后 `takenBy` 记下是谁抽的（`"human"` / `"ai"`），在塔里时是 `null`。
- 能抽哪块：还在塔里（`takenBy` 为 `null`）、不是 `active`、不在最高层（`top` 是还有积木在塔里的最高层；最高层不能抽，这样塔一直保持原来的高度，每一抽都压着上面的重量，不会有"从顶上拿一块"这种零风险的走法）、而且不是它那一层剩下的最后一块（抽掉最后一块只会让上面整段落下一层，没有意义）。所以每层最多抽掉两块，12 层的塔最多 22 步。
- 结束：塔倒了，弄倒的一方输（见下文 `tower`），`endReason` 为 `"fell"`；或者轮到的一方已经没有能抽的积木了，他输（上一个抽成功的人赢），`endReason` 为 `"no_moves"`。
- 倒塌判定：只看还在塔里的积木（已经抽走的不算），除 `active` 外，任何一块积木的中心比它所在逻辑层的中心高度 `base.y + (level + 0.5)·h` 低了 `1.5·h` 以上，就算塔倒了。
- "离开塔柱"：积木在它那一层的朝向下，水平投影和 `l × l` 的塔柱不重叠；或者它整块都在塔顶（还在塔里的最高那块积木的上表面）之上。
- 放一边的地方（`aside`，`shared/tower.ts` 的 `chooseAside`，`tower.start` 和 `tower.reset` 时由服务器选定）：一个 `l × l` 的方块区域，中心离塔中心 `底板半边 + 0.04 + l/2`（默认 0.22 米），和塔同一个朝向，在底板所在的那个面上。按塔局部 `+x`、`−x`、`+z`、`−z` 的顺序选第一个合适的：整块落在塔下那张桌子（或椅子）的台面里（离边至少 1 厘米；塔在地上时是在房间里），上方 0.3 米内不碰别的地标、棋盘（按它的外接正方形）和圣诞树（按树冠底的圆的外接正方形）。台面上一个都放不下时，放到台面离塔最近的那条边外面的地上（`onFloor: true`）；还是不行就用第一个位置（`+x`）。塔是悬空放的（底下没有台面也不在地上）时，这块区域在它旁边的地上。之后再放进来的树、棋盘不会让它换地方（重搭塔时重新选）。
- 放一边的摆法（`asidePose`）：服务器摆的第 `k` 块（从 0 数）放在这块区域里像一座小塔那样的第 `⌊k/3⌋` 层第 `k mod 3` 格，层层交叉，即把 `aside` 当成底板上表面去算 `blockPose`。如果那里已经有别的被抽走的积木（例如人放下的），就落在它上面。

### 圣诞树坐标

形状和放置函数在 `shared/tree.ts`，有测试（Swift 版在 `RoomCore` 的 `Tree.swift`、`TreeConsole.swift`）。圣诞树不是物理刚体，没有碰撞体。房间里可以有好几棵树（最多 6 棵，`MAX_TREES`），每棵都按下面的规则各算各的。

- 两棵树**重叠**（`treesOverlap`，Swift 版 `Tree.overlap`）：树冠底面的圆（以 `base` 为圆心、半径 `0.36·h`，在 `x-z` 平面上）相交，而且高度范围（`base.y` 到 `base.y + 1.1·h`，连星星）也相交。正好相切不算重叠。两棵 1.5 米的树中心至少要隔 1.08 米。

- `base = {x, y, z}`：树干**底面**的中心。`height`（记作 `h`）是从底面到树尖的高度，米。下面的尺寸都按 `h` 缩放：
  - 树干：半径 `0.035·h` 的圆柱，从 `base.y` 到 `base.y + 0.12·h`。
  - 树冠：**一个圆锥**，底面在 `y0 = base.y + 0.12·h`、半径 `R = 0.36·h`，尖在 `base.y + h`。头显把它画成一圈圈树枝，枝梢大致碰到这个圆锥面；球、灯和灯之间的电线都放在这个圆锥面上。
  - `t` 从 0（最下面的枝）到 1（树尖）：高度 `y(t) = y0 + t·(h − 0.12·h)`，半径 `r(t) = R·(1 − t)`。
- 角度 `angle`（绕 `+y` 的弧度，归一到 `[0, 2π)`）：**0 朝房间前面（`−z`，也就是 Front 视图看过来的方向）**，`π/2` 朝 `+x`（右），`π` 朝 `+z`（远墙），`3π/2` 朝 `−x`（左）。在 Top 视图（x 向右、远墙在上）里从下方开始逆时针增大。
- 球的中心：`(base.x + r(t)·sin(angle), y(t), base.z − r(t)·cos(angle))`。球半径 `0.022·h`。`t` 夹到 `0..0.92`（不碰到星星），最多 200 个球。颜色是固定的六种：`red`、`gold`、`silver`、`blue`、`green`、`white`（显示用的颜色值是 `ORNAMENT_HEX`）。
- 星星：中心在树尖上方 `0.04·h`（`(base.x, base.y + 1.04·h, base.z)`），外半径 `0.06·h`。整棵树连星星最高到 `base.y + 1.1·h`。
- 灯：一个一个挂上去，和球一样在圆锥面上 `(angle, t)` 的那一点，灯泡半径 `0.007·h`。颜色六种：`warm`（暖白 `#ffd38f`）、`red`（`#ff3b30`）、`green`（`#34c759`）、`blue`（`#2f7bff`）、`yellow`（`#ffcc00`）、`pink`（`#ff4fa3`），显示用的颜色值是 `LIGHT_HEX`。`lights` 只管挂上的灯亮不亮：`off` 不亮、`on` 亮、`twinkle` 亮并且每个灯各自慢慢明暗变化；一个灯都没挂时它不改变任何看得见的东西。
- 电线（`wirePath`、`treeWires`，Swift 版 `TreeState.wirePath`、`wires`）：按挂上去的先后（`ornaments` 里灯的顺序，中间夹着的球不算），每两个相邻的灯之间连一根电线，像一串真的灯。两个灯的直线距离超过 `0.4·h`（1.5 米的树是 0.6 米）就不连，免得电线横穿过树，这一串在那里断开。电线是 12 段、13 个点，两头是两个灯的中心，中间的点在圆锥面上：角度走短的那一边（差值取 `(−π, π]`），`t(u) = t_a + u·(t_b − t_a) − sag·sin(πu)`，`sag = 0.12·直线距离/(h − 0.12·h)`（按 `t` 往下垂，所以还在圆锥面上；`t` 不小于 0），`u = i/12`。
- 控制台点击换算（`RoomCore` 的 `TreeState.spot`）：Front 视图里点 `(x, y)`，`t` 由高度算，角度由横向偏移算，取朝房间前面的那一半：`angle = asin((x − base.x) / r(t))`（在 `−π/2..π/2`，再归一）；Top 视图里点 `(x, z)`，角度 `atan2(x − base.x, −(z − base.z))`，`t = 1 − 距中心的水平距离 / R`（中心是树尖，边缘是 `t = 0`）。点在树冠轮廓外（Front 的三角形、Top 的圆）就不算点在树上。头显点在树冠上时用 `coneSpot`：角度同上，`t` 由高度算。

### 浏览器面板

位置函数和网址校验在 `shared/browser.ts`，有测试（Swift 版的朝向和文字在 `RoomCore` 的 `Browser.swift`）。面板不是物理的。

- 面板是一块竖直的长方形，`pos` 是它的**中心**，`width × height` 米（默认 1.0 × 0.65）。
- `yaw`（绕 `+y` 的弧度，归一到 `[0, 2π)`）是**网页那一面朝的方向**，和圣诞树的角度同一套：0 朝房间前面（`−z`，也就是 Front 视图看过来的方向），`π/2` 朝 `+x`，`π` 朝远墙，`3π/2` 朝 `−x`。
  - 法向（网页朝向）`normal = (sin yaw, 0, −cos yaw)`；看网页的人沿 `−normal` 看过去。
  - 网页的"从左到右"`right = (cos yaw, 0, sin yaw)`；四个角是 `pos ± (width/2)·right ± (height/2)·(0,1,0)`。
  - "朝着头"：`yaw = atan2(head.x − pos.x, −(head.z − pos.z))`，即法向是从面板指向头的水平方向（头正好在正上方或正下方时保持原来的 `yaw`）。
  - 给 RealityKit：实体放在 `(x, y, −z)`，绕 `+y` 转 `yaw`（`simd_quatf(angle: yaw, axis: +y)`）；这样实体局部 `+z` 就是网页朝的方向（`normal` 的 z 取反）。
- "我旁边"（`browser.open` 不带位置时）：有头部姿态时，中心在头前方 0.8 米（`forward` 压平到水平面；几乎垂直看上下时当作朝 `+z`）、右边 0.55 米（看向 `(fx, fz)` 时右边是 `(fz, −fx)`）、比眼睛低 0.15 米的地方，转向头，再"收进房间"（见下）；收完按新位置再转一次向头、再收一次。没有头部姿态时：光标往前（`−z`）0.3 米、高 1.3 米，`yaw = 0`，收进房间。
- "收进房间"（`fitPanel`）：左右两条边离墙至少 0.05 米（房间比面板窄时放在中间）；底边比地面、也比它下面（两端、四分之一处、中间五个点）最高的台面顶高至少 0.02 米；顶边比天花板低至少 0.02 米（两者冲突时台面优先）。
- `browser.place` 和带 `x, y, z` 的 `browser.open`：中心先放在给的点，转向头（没有头部姿态时保持 `yaw`），再收进房间。所以指着墙的点（落点就在墙上）会被推回墙内 0.05 米，指着桌面的点会站到桌面上方。
- `room.set` 后面板按原来的朝向再收一次。

### 浏览器镜像

只有**一个**浏览器：头显里的 WKWebView（用户看到、点、登录的那个）。Mac 控制台不再有自己的网页视图，它的 `Browser view` 显示头显网页的画面，点击、打字、滚动都转给头显的网页去做。所以 cookie、登录状态、页面里的状态只有一份，AI 看到的就是用户看到的。

- 网址和标题（状态里的 `browser.url`、`title`、`seq`）：
  - `browser.navigate`（控制台的地址栏，或任何一边）让 `seq` 加 1。头显看到新的 `seq` 就加载状态里的 `url`（网址和当前一样也重新加载）。
  - 头显的网页每次提交新页面、页面内改网址（单页应用、`#`）、标题变化时，发 `browser.location {url, title, seq}`，`seq` 填它正在显示的那一页所属的状态 `seq`。服务器只接受头显发的、`seq` 等于当前 `browser.seq` 的、`url` 是 http / https 的（别的静默丢弃，不回 `error`）；接受后 `url` 和 `title` 换成报上来的，`seq` 不变，所以头显不会因此重新加载。用户在面板上点的链接、面板地址栏打开的网址、网站的跳转，都这样更新到状态里。
  - 控制台刚导航（`seq` 变了）而头显还在报旧页面时，那些报告的 `seq` 是旧的，被丢掉，不会把网址拉回去。头显在自己为新 `seq` 开始的加载提交之前不报。
- 画面（头显 → 服务器 → 控制台）：二进制 WebSocket 帧，不是 JSON，不进状态，不存盘，不写日志。格式（`shared/browserMirror.ts` 的 `encodeFrame` / `decodeFrame`，Swift 版 `RoomCore` 的 `BrowserFrame`，有测试）：
  - 第 0–3 字节：ASCII `RBF1`；
  - 第 4–7 字节：头部长度 `N`，32 位无符号大端；
  - 接着 `N` 字节 UTF-8 JSON 头部 `{"h": 视口高, "seq": 这页所属的 browser.seq, "w": 视口宽}`（`w`、`h` 是网页视口的 CSS 像素）；
  - 剩下的是视口的 JPEG（以 `FF D8` 开头）。整帧最多 2 MB，头部最多 1024 字节。
  - 头显只在开着浏览器、`state.consoles > 0`（有控制台连着）、面板在沉浸空间里显示着的时候截图（`WKWebView.takeSnapshot`），最多每秒 3 张、一次一张；和上一张发出的字节完全一样的不发，但至少每 2 秒发一张，好让控制台知道画面是新的（`RoomCore` 的 `BrowserFrameThrottle`）。
  - 服务器只转发头显发来的、格式正确的帧，而且只在开着浏览器时；它记住最新一帧，控制台连上时在 `state` 快照之后立刻发给它。浏览器关掉、最后一个头显断开时这一帧丢掉。
- 输入（控制台 → 服务器 → 头显）：JSON 文本消息，服务器校验后原样（去掉多余字段）转发给所有头显连接，**不进状态、不存、不写日志**（打的字也一样）。只接受控制台发的；没有面板时给发送者回 `"No browser"`（`no_browser`），没有头显连着时回 `"Headset not connected"`（没有 `code`）。见下文消息表的 `browser.click`、`browser.wheel`、`browser.type`、`browser.key`、`browser.history`。点的位置 `u, v` 是网页视口里的比例（左上 `0, 0`，右下 `1, 1`），滚动量 `dx, dy` 以视口宽 / 高为单位（`dy: 1` 是往下一屏）。
- 头显怎么执行（`RoomCore` 的 `BrowserInputScript`，在 WebKit 的客户端 content world 里跑，网页看不到也改不了）：
  - 点击：`document.elementFromPoint` 找到点下的元素，进到同源的 iframe 和开放的 shadow root 里面；依次发 `pointerover`、`mouseover`、`pointerdown`、`mousedown`、聚焦（最近的可聚焦元素或可编辑区域，输入框的光标放到末尾；点在别处时让原来有焦点的元素失焦）、`pointerup`、`mouseup`、`click`。这些是脚本造的事件（`isTrusted` 为 `false`）：链接、按钮、label、复选框和大多数网页脚本都认；`<select>` 的下拉列表、文件选择框之类的原生控件不会弹出。
  - 跨域 iframe：父页面进不去，脚本返回那个 frame 的 `src` 和点在 frame 里的坐标；头显记着每个子 frame 报过的地址（子 frame 在文档开始时向 app 报一声），找到对得上的就在那个 frame 里再跑一次。对不上（frame 还没报过、地址被改过）时这一下点不到。
  - 滚动：点下最近的、那个方向还能滚的可滚动祖先；没有就滚那个 frame 的窗口，窗口滚不动再往外一层（同源）。
  - 打字和按键：用面板键盘的同一段脚本（`BrowserKeyboardScript`），打进最近获得焦点的输入框所在的 frame。
  - `browser.history`：WKWebView 的 `goBack`、`goForward`、`reload`。

### 墙面挂饰坐标

几何和尺寸函数在 `shared/decor.ts`，有测试（Swift 版在 `RoomCore` 的 `Decor.swift`，同样的数字有同样的测试）。挂饰不是物理的，没有碰撞体。尺寸都是**真实尺寸**（米），头显按它画，看上去才像真的。

- 每件挂饰平贴在四面墙中的一面上，用墙面坐标表示：
  - `wall`：`"back"`（远墙，`z = depth`）、`"front"`（前墙，`z = 0`）、`"left"`（左墙，`x = 0`）、`"right"`（右墙，`x = width`）。
  - `u`：沿墙方向的房间坐标。前后墙上是 `x`，左右墙上是 `z`。所以房间尺寸变了，挂在右墙上的东西自动跟着右墙走。
  - `y`：挂饰**中心**的高度。
  - `w × h`：沿墙的外框尺寸（`w` 横、`h` 竖），`d`：从墙面往房间里凸出多少。挂饰的背面贴在墙面上，正面在墙面往里 `d` 处。
- 站在房间里面朝那面墙看（`wallRight`、`wallNormal`，Swift 版 `Decor.right`、`Decor.normal`）：

  | 墙 | 看过去的"右" | 墙面指向房间里的法向 | `u` |
  |---|---|---|---|
  | `back` | `+x` | `(0, 0, −1)` | `x` |
  | `front` | `−x` | `(0, 0, +1)` | `x` |
  | `left` | `+z` | `(+1, 0, 0)` | `z` |
  | `right` | `−z` | `(−1, 0, 0)` | `z` |

  所以"右"`= (−n.z, 0, n.x)`（`n` 是往里的法向）。给 RealityKit：实体放在中心 `(x, y, −z)`，让实体局部 `+z` 朝房间里（房间法向的 z 取反），局部 `+x` 是上面的"右"（z 取反）。前墙上的东西正面朝 `+z`，Front 视图里看到的是它的背面。
- 墙上的点 `wallPoint(wall, u, y, out)`：`back` 是 `(u, y, depth − out)`，`front` 是 `(u, y, out)`，`left` 是 `(out, y, u)`，`right` 是 `(width − out, y, u)`。反过来 `wallCoords` 给出 `u`、`y` 和离墙多远 `out`。
- 中心 `decorCenter` 是墙面上的 `(u, y)`；四个角 `decorCorners` 按面朝墙看的 左上、右上、右下、左下 排，是 `中心 ± (w/2)·右 ± (h/2)·(0, 1, 0)`。
- 占的盒子 `decorBox`（Swift 版 `DecorState.box`）：棱和坐标轴平行，从墙面到往里 `d`。控制台 Front 视图按这个盒子的 `z` 范围决定在哪些层画（前后墙上的东西只在第一层或最后一层出现，左右墙上的东西在 Front 视图里是贴着两边的一条窄条）；Top 视图画它的 `x-z` 范围（贴着墙的一条）。
- 最近的墙 `nearestWall`：到四面墙所在平面的距离最小的那面，一样近时按 `back`、`front`、`left`、`right` 的顺序取。
- 留在墙上 `clampOnWall`：`u` 夹到 `[w/2, 墙长 − w/2]`，`y` 夹到 `[h/2, 房高 − h/2]`，整件东西都在墙上；某个方向放不下时那个方向放在中间（只有 `room.set` 把房间改小时才会这样，放置和挪动时放不下会被拒绝，见下文）。墙长：前后墙是 `width`，左右墙是 `depth`。
- 重叠 `decorOverlap`：同一面墙上、两个 `w × h` 矩形有公共面积。正好挨着不算。不同墙上的东西不算重叠（墙角处两件凸出的东西可能挨得很近，这里不管）。
- 点中了哪件 `decorAt`（Swift 版 `Decor.item(at:in:)`）：从最新的往前找，第一件盒子四周放大 `tol`（默认 0.02 米）后包含这个点的。射线 `rayDecorHit`（Swift 版 `Decor.rayHit`）：从房间里射向墙的射线和每件挂饰的正面（墙面往里 `d` 的那个 `w × h` 矩形）求交，取最近的，给出距离、交点和它的 `u`、`y`；背着墙走、和墙平行、起点在正面和墙之间的都不算。

尺寸（`DECOR_DIMS`、`FRAME_*`、`BUNTING_*`，Swift 版 `Decor.table`、`Decor.frame*`、`Decor.bunting*`），单位米，`w × h × d`：

| 种类 `kind` | 是什么 | `small` | `medium`（默认） | `large` |
|---|---|---|---|---|
| `frame` | 画框（见下） | 长边 0.30，凸出 0.02 | 长边 0.50，凸出 0.025 | 长边 0.80，凸出 0.03 |
| `wreath` | 圣诞花环（带蝴蝶结），`w` 是外径 | 0.30 × 0.30 × 0.08 | 0.45 × 0.45 × 0.10 | 0.60 × 0.60 × 0.12 |
| `clock` | 圆挂钟，`w` 是表壳直径 | 0.25 × 0.25 × 0.04 | 0.30 × 0.30 × 0.045 | 0.40 × 0.40 × 0.05 |
| `knot` | 中国结（上面挂绳、中间结、下面流苏），`h` 从挂绳顶到流苏底 | 0.14 × 0.40 × 0.02 | 0.20 × 0.60 × 0.02 | 0.28 × 0.85 × 0.025 |
| `fu` | 福字（斜放的正方形，`w`、`h` 是两条对角线） | 0.30 × 0.30 × 0.002 | 0.42 × 0.42 × 0.002 | 0.60 × 0.60 × 0.002 |
| `stocking` | 圣诞袜，`w` 是袜口宽，`h` 从挂绳到袜底 | 0.18 × 0.30 × 0.06 | 0.25 × 0.45 × 0.07 | 0.32 × 0.60 × 0.08 |
| `bunting` | 三角彩旗串，`w` 是两端距离，`h` = 下垂 + 旗高 | 1.2 × 0.28 × 0.01 | 2.0 × 0.34 × 0.01 | 3.0 × 0.42 × 0.01 |

各种东西在 `w × h` 盒子里怎么画（形状细节由头显决定，但都不出这个盒子）：花环是外径 `w` 的一圈，蝴蝶结压在圈的下方；挂钟显示**看的那台设备上的本地时间**（服务器不发时间）；中国结的结在上半、流苏在下半；福字是红纸斜放、字是正的；圣诞袜袜口在上，袜尖朝面朝墙看的右边。

画框（`frameGeometry`，Swift 版 `Decor.frameGeometry`）：

- `style`：边框的材质，`"wood"`（默认，木色）、`"black"`、`"gold"`、`"white"`。`mat`：有没有白色卡纸（passe-partout）。
- 边框宽 `moulding`：small 0.02、medium 0.03、large 0.04 米。卡纸宽 `mat`：small 0.03、medium 0.05、large 0.07 米（没有卡纸时是 0）。记 `b = moulding + mat`。
- 外框的**长边**固定为这一档的长边 `L`（0.30 / 0.50 / 0.80），中间露出图片的开口和图片同一个宽高比 `aspect`（图片宽 / 高，夹到 0.25..4）：
  - `aspect ≥ 1`（横图）：`w = L`，开口宽 `L − 2b`，开口高 `(L − 2b) / aspect`，`h = 开口高 + 2b`；
  - `aspect < 1`（竖图）：`h = L`，开口高 `L − 2b`，开口宽 `(L − 2b) · aspect`，`w = 开口宽 + 2b`。
  - 例：medium、没卡纸、从没放过图片（默认 `aspect = 0.75`，竖的 3:4）是 0.39 × 0.50，开口 0.33 × 0.44；large、有卡纸、3:2 横图是 0.80 × 0.6067，开口 0.58 × 0.3867。
- 图片铺满开口（宽高比一样，不用裁）。

彩旗串（`buntingCord`、`buntingFlags`，Swift 版 `Decor.buntingCord`、`Decor.buntingFlags`）：

- 两端在盒子的左上角和右上角（面朝墙看），绳子往下垂成抛物线：离中心往右 `s` 米（`−w/2..w/2`）处的高度是 `top − sag·(1 − (2s/w)²)`，`top = y + h/2`，下垂 `sag`：small 0.10、medium 0.16、large 0.24 米。画绳子用 25 个点（24 段）。
- 旗子个数：small 7、medium 12、large 18 面，每面是上边宽 0.14、高 0.18 米的三角形。第 `i` 面（从左数，0 开始）上边的中点在 `s_i = −w/2 + (i + ½)·w/n`，上边两个角在绳子上 `s_i ± 0.07` 处（所以旗子跟着绳子斜），尖在绳子 `s_i` 处正下方 0.18 米。颜色从左往右轮流：`#d62828`（红）、`#e3a400`（金）、`#2a9d4b`（绿）、`#1f5fd6`（蓝）、`#f5f5f0`（白）。

## 状态（服务器 → 客户端）

```json
{
  "type": "state",
  "state": {
    "room": { "width": 4, "height": 2.5, "depth": 4 },
    "layerCount": 32,
    "cursor": { "x": 2, "y": 1.25, "z": 1.0625 },
    "bubble": "Hi!",
    "objects": [
      { "id": "obj-1a", "kind": "cube", "x": 1.6, "y": 0.1, "z": 1.0625, "size": 0.2, "color": "#2f6fec", "q": { "x": 0, "y": 0, "z": 0, "w": 1 } }
    ],
    "landmarks": [
      { "id": "lm-island", "name": "Island", "x": 1.6, "y": 0.45, "z": 2.5625, "w": 1.2, "h": 0.9, "d": 0.8 }
    ],
    "headset": {
      "connected": true,
      "count": 1,
      "head": { "pos": { "x": 2, "y": 1.6, "z": 0.3 }, "forward": { "x": 0, "y": -0.12, "z": 0.99 } },
      "hands": {
        "left":  { "indexTip": null, "palm": null, "pointing": false, "target": null },
        "right": { "indexTip": { "x": 2.15, "y": 1.35, "z": 0.75 }, "palm": { "x": 2.12, "y": 1.3, "z": 0.65 }, "pointing": true, "target": { "x": 2, "y": 1.15, "z": 4 } }
      }
    },
    "consoles": 1,
    "chess": null,
    "tower": null,
    "trees": [],
    "browser": { "pos": { "x": 2.55, "y": 1.45, "z": 1.3 }, "yaw": 5.68, "width": 1, "height": 0.65, "url": "https://www.google.com/", "title": "Google", "seq": 1 },
    "props": [],
    "dice": [],
    "decor": [],
    "placements": [ { "kind": "cube", "id": "obj-1a" } ],
    "follow": "off",
    "followHand": null,
    "language": "zh",
    "mesh": { "id": "5d0c3e1f9a7b2c4d6e8f0a1b", "vertices": 21034, "triangles": 38512, "bytes": 714436, "room": { "width": 4, "height": 2.5, "depth": 4 }, "updatedAt": 1766264640000 }
  }
}
```

字段说明：

- `cursor`：光标位置。**控制台当前显示哪一层由 `cursor.z` 推出来，没有单独的"选中层"状态。** 控制台滚轮或点层列表时，就是把 `cursor.z` 移到那一层的中心。这样以后用户在头显里用手推光标，控制台的层会自动跟着变。
  - 光标不进桌子、不沉到地下：`cursor.set`、跟随（见下文"跟随"）和 `room.set` 放光标时，服务器先夹回盒子内，再保证 `y ≥ 0.07`（`CURSOR_MIN_Y`；头显里光标是半径 0.06 米、上下浮动 0.008 米的球，这个高度刚好不碰地），最后如果它在某个"台面"（见 `landmarks` 的 `kind`）的 `x-z` 范围内（含边）、又低于台面顶 `y + h/2` 加 0.08 米（`CURSOR_SURFACE_CLEARANCE`），就把 `y` 抬到台面顶上方 0.08 米（几张台面重叠时按最高的；不超过天花板）。函数是 `shared/coords.ts` 的 `placeCursor`（Swift 版 `RoomMath.placeCursor`）。所以点地标、Top 视图点在桌子范围里，光标都落在桌面上。服务器自己为 `chess.move`、`tower.pull` 移光标时不做这一步。
- `bubble`：气泡文字，空字符串表示不显示。最长 500 字符，超出截断。最后一次 `bubble.set` 之后 5 秒，服务器自动清空并广播。
- `objects`：目前只有方块。`x,y,z` 是方块中心，`size` 是边长（米），`color` 是 `#rrggbb`，`q` 是旋转（房间坐标系里的单位四元数 `{x,y,z,w}`，默认 `{0,0,0,1}`）。最多 500 个。方块由服务器上的物理模拟驱动：会下落、堆叠、被手推动，位置和旋转随快照更新。
- `landmarks`：地标是房间里一个有名字的长方体（家具、开关等），棱和房间坐标轴平行。
  - `x,y,z` 是**长方体的中心**（不是角，也不是底面中心）。`w` 是沿 `x` 的宽度，`h` 是沿 `y` 的高度，`d` 是沿 `z` 的深度，单位米。所以它占据 `x ± w/2`、`y ± h/2`、`z ± d/2`。
  - `d = 0` 表示一个扁平的矩形，只在深度 `z` 处、`x-y` 平面上（旧版地标就是这种）。状态里 `d` 总是有；`landmark.add` 可以不带 `d`，等于 0。
  - 地标跨的层：`d = 0` 时就是 `z` 所在的那一层；否则是第一层 `zToLayer(z − d/2)` 到最后一层 `ceil((z + d/2) / 层厚)`（夹到 1..N）。正好落在层分界上的面不算进下一层。函数是 `shared/coords.ts` 的 `layerSpan`。控制台在它跨的每一层都画出它的截面。
  - `kind`：可选，房间扫描认出的类别，`"table"`、`"seat"`、`"door"` 或 `"window"`；手动标的地标没有这个字段。**台面**：`kind` 是 `table` 或 `seat`；或者没有 `kind`、名字是扫描的自动名 `Table N` / `Seat N`（N 是正整数，兼容加 `kind` 之前存下的布局）。台面的顶 `y + h/2` 是能放东西的面（`shared/coords.ts` 的 `isSurface` / `surfaceTop` / `surfaceAt`，Swift 版在 `RoomMath`）。
  - 改一个地标用 `landmark.update`（见下文消息表；控制台的 `Fit landmarks to mesh` 就是发它，见下文"按网格校正地标"）：`id` 不变、`kind` 不变，只换给出的 `name` 和 `x, y, z, w, h, d`，中心和 `landmark.add` 一样夹回盒子内，台面的碰撞体照常重建，布局照常存盘。注意：头显再按一次 `Scan room` 的 `Use this room` 时，会删掉所有自动名（`Table N`、`Seat N`、`Door N`、`Window N`）的地标、换成新扫描的，所以对扫描地标的校正、按 `Add as Table N` 加的新台面都会被这次扫描覆盖；手动起的名字（如 `Island`，或用 `name` 改过名的）不受影响。
  - 初始状态没有地标（也没有放置记录）：地标由用户在控制台标出或在头显里扫描得到。存过的布局文件里有什么就读回什么（早先存下的 `Island`、`Lightswitch` 也照样读回，用户可以自己删掉）。上面示例状态里的地标只是示例。
- `headset.count`：开着的头显连接数。多于 1 个时只采用姿态源的姿态（见上文"连接"）。旧服务器没有这个字段，客户端按未知处理。控制台的 Headset 状态行在 2 个及以上时追加 ` · 2 headsets connected, using the one with hand tracking`（姿态源的手没在视野里时是 `using one (no hands in view)`，还没有姿态时是 `waiting for one to send a pose`）。
- `consoles`：开着的控制台连接数。头显只在它大于 0 时发浏览器画面（见上文"浏览器镜像"）。旧服务器没有这个字段，头显按"有控制台"处理。
- `headset.head`：未连接或还没收到姿态时为 `null`。`forward` 是单位向量。
- `hands.*.indexTip`：食指指尖位置，没追踪到时为 `null`。`palm`：手掌中心位置，没追踪到时为 `null`（状态里总有这个字段；上报时可省略，省略等于 `null`）。`pointing`：食指是否伸进盒子在指。`target`：射线落点，没有时为 `null`。头显先拿射线和每个台面地标（见 `landmarks` 的 `kind`）的整个长方体求交，取最近的、在指尖前方的入射点（桌面、桌子侧面都算）；一个都没打中才用射线和房间盒子的交点（指尖在盒子里时是射线离开盒子的点）。所以指桌角得到的是桌上的点，不是桌子后面的地面或墙。函数是 `shared/coords.ts` 的 `pointingHit`（Swift 版 `RoomMath.pointingHit`，`PoseBuilder.hand` 用它）。
- `hands.*.targetLandmark`：可选，`target` 落在台面上时是那个地标的 `id`；落在房间盒子上（或旧头显）时省略。服务器校验：有就必须是非空字符串（`null` 当作没有）。控制台用它把指向写成文字（`RoomMath.landmarkSpot`）：`Table 2, near front-left corner`（角）、`Table 2, front edge`（边）或 `Table 2, top`（中间）。左右按 `x`（小的是 left），前后按 `z`（小的是 front，和方格一致）；某一边"近"指落点离那条边不超过 0.15 米、也不超过台面在那个方向上长度的四分之一（`x` 方向看 `w`，`z` 方向看 `d`，取两者中小的，免得小凳子处处都"近"）。`x`、`z` 两个方向都近就是角，只有一个近就是那条边，都不近就是 top。`Go to where I'm pointing` 的副标题是 `Right · Table 2, near front-left corner · Layer 15`，方格上橙色叉的标签是 `Right hand → Table 2, near front-left corner`；没有手在指时两个指向按钮的副标题都是 `Not pointing — point with one finger, other fingers curled`。点按钮照旧发 `target`，服务器的 `placeCursor` 把光标抬到桌面上方。
- `hands.*.targetTree`：可选，`{ tree, angle, t }`，**只由服务器填**（头显发来的会被 `parseClientMessage` 丢掉）。服务器每收到一次 `headset.pose`，对每只在指（`pointing` 为真、有 `indexTip` 和 `target`）的手，取从 `indexTip` 指向 `target` 的射线，和每棵树的树冠求交（`shared/tree.ts` 的 `rayFoliageHit`：圆锥侧面加底面那个圆盘，不算树干和星星；指尖在树冠里面时不算）；交点比 `target` 近的树里取最近的一棵（`pointingTreeHit`，所以挡在树前面的桌子或墙仍然算数）。命中时 `target` 改成树冠上的交点（毫米取整），去掉 `targetLandmark`，`targetTree` 写那棵树的 `id` 和交点的 `angle`、`t`（`coneSpot`，取到 0.001）。没指着树就没有这个字段。树挪走或删掉后，下一次姿态会重新算；客户端用之前要确认那棵树还在。RoomCore 的 `TreeState.rayHit` / `Tree.pointingHit` 是同一套算法。
- `chess`：没有对局时为 `null`，否则是一局象棋，见下节。
- `tower`：没有积木塔时为 `null`，否则是一局抽积木，见下文 `tower`。旧服务器没有这个字段，客户端按 `null` 处理。
- `trees`：房间里的圣诞树，按放的先后排，最多 6 棵；没有树时是 `[]`。每棵见下文 `trees`。以前的单棵 `tree` 字段已经去掉，客户端不再读它。
- `browser`：浏览器面板，关着时为 `null`。`pos`、`yaw`、`width`、`height` 见上文"浏览器面板"；`url` 是头显网页的网址（服务器解析后的 href，所以 `https://apple.com` 会变成 `https://apple.com/`）：`browser.navigate` 要它打开的，之后是头显用 `browser.location` 报上来的它实际所在的页面；`title` 是头显报上来的标题，换网址时清成 `""`；`seq` 新开时是 1，每次 `browser.navigate`（和带 `url` 的 `browser.open`）加 1，头显看到新的 `seq` 就加载 `url`（见上文"浏览器镜像"）。都不存盘。旧服务器没有这个字段，客户端按 `null` 处理。
- `props`：球和气球，按放的先后排，最多 60 个，见下文 `props`。旧服务器没有这个字段，客户端按 `[]` 处理。
- `dice`：骰子（每副是托盘、骰盅和 1–6 颗骰子），最多 4 副，见下文 `dice`。旧服务器没有这个字段，客户端按 `[]` 处理。
- `placements`：放置记录，旧的在前，供 `placement.undo` 用。每条是 `{ "kind": "cube", "id": ... }`（`object.add` 放的方块）、`{ "kind": "landmark", "id": ... }`（`landmark.add` 加的地标）、`{ "kind": "chess" }`（`chess.start` 开的对局）、`{ "kind": "tower" }`（`tower.start` 搭的积木塔）、`{ "kind": "tree", "id": ... }`（`tree.place` 新放的一棵圣诞树，`id` 是那棵树的；`tree.move` 不加记录）、`{ "kind": "browser" }`（`browser.open` 新开的面板；挪动不加记录）、`{ "kind": "prop", "id": ... }`（`prop.add` 放的球或气球）、`{ "kind": "dice", "id": ... }`（`dice.place` 放的一副骰子）、`{ "kind": "decor", "id": ... }`（`decor.add` 挂上的一件挂饰；挪动、改大小、换样式、换图片都不加记录）或 `{ "kind": "landmarkUpdate", "id": ..., "prev": { "name", "x", "y", "z", "w", "h", "d" } }`（一次真改了东西的 `landmark.update`，`prev` 是改之前的名字和长方体；撤销它就是把 `prev` 放回去，中心夹回当前盒子内，地标本身留着；同一个地标改几次就有几条，一次撤一条；`landmark.remove` 会把这个地标的 `landmark` 和 `landmarkUpdate` 记录一起去掉）。客户端解码要宽松：不认识的 `kind` 整条跳过（RoomCore 用 `LossyArray`），所以旧头显、旧控制台看不到这种记录也不会出错，只是它们的撤销标题会写成前一条记录。`prop.remove`、`props.clear`、`dice.remove` 也会去掉对应记录。只记还在场的东西：`object.remove`、`objects.clear`、`landmark.remove`、`chess.end`、`tower.end`、`tree.remove`、`browser.close`、`decor.remove`、`decor.clear` 会把对应记录去掉；同一时间只有一局棋、一座塔，所以 `chess.start` / `tower.start` 替换旧的时只留一条记录。客户端可以用它判断 `Undo Last Placement` 能不能点、会撤掉什么。
- `decor`：墙上的挂饰和画框，按挂上去的先后排，最多 60 件（`MAX_DECOR`）；没有时是 `[]`。每件见下文 `decor`。和房间布局一起存盘，服务器重启后还在（见"存盘"）。旧服务器没有这个字段，客户端按 `[]` 处理。
- `mesh`：服务器上存的房间网格（见下文"房间网格"），没有时为 `null`。`id` 是网格字节 SHA-256 的前 24 位十六进制，`vertices`、`triangles` 是点数和三角形数，`bytes` 是编码后的大小，`room` 是网格头里写的房间尺寸（取到毫米），`updatedAt` 是存下的时间（毫秒）。只由服务器设：`POST /mesh` 成功、`DELETE /mesh`、换了尺寸的 `room.set`（见下文）。客户端看到 `id` 变了就去 `GET /mesh` 取字节。旧服务器没有这个字段，客户端按 `null` 处理。
- `follow`：光标跟随什么，`"off"`（默认，不跟随）、`"hand"` 或 `"head"`。由 `follow.set` 设置，见下文"跟随"。旧服务器没有这个字段，客户端按 `"off"` 处理（不认识的值也按 `"off"`）。
- `language`：头显里游戏提示的语言，`"zh"`（默认）或 `"en"`。由控制台发 `language.set` 设置，不存盘，服务器重启后回到 `"zh"`。头显的积木塔和象棋状态标签、以及闪在上面的拒绝提示按它显示（`visionos/RoomCore` 的 `Prompts`、`TowerState.statusText(_:)`），**不看头显系统语言**；头显的控制面板和 Mac 控制台始终是英文。旧服务器没有这个字段，客户端按 `"zh"` 处理（不认识的值也是）。
- `followHand`：`follow` 为 `"hand"` 时服务器正在跟的那只手，`"left"` 或 `"right"`；不跟手、或者开启后还没见过手时为 `null`。客户端用它写 `Following: your right hand`，不要自己按"右手优先"重新推。旧服务器没有这个字段，客户端按 `null` 处理（不认识的值也是）。

### `chess`（中国象棋）

```json
{
  "board": { "x": 2, "y": 0.75, "z": 1.2, "yaw": 0, "cell": 0.045 },
  "pieces": [ { "id": "red-R-0", "type": "R", "side": "red", "file": 0, "rank": 0 }, "..." ],
  "turn": "red",
  "status": "playing",
  "inCheck": false,
  "lastMove": { "from": { "file": 7, "rank": 2 }, "to": { "file": 4, "rank": 2 } },
  "moves": ["h2e2"]
}
```

- `board`：棋盘中心（房间坐标，米，`y` 是棋盘上表面高度）、`yaw`（弧度，绕 `+y`，服务器归一到 `[0, 2π)`）、`cell`（交叉点间距，米）。换算见上文"象棋棋盘坐标"。
- `pieces`：场上的棋子。被吃掉的棋子直接从数组里去掉。
  - `type`：`K` 帅/将，`A` 仕/士，`B` 相/象，`N` 傌/马，`R` 俥/车，`C` 炮/砲，`P` 兵/卒。
  - `side`：`red` 或 `black`。
  - `id` 在整局里不变，格式 `<side>-<type>-<序号>`，序号按开局时 file 从小到大，从 0 开始，例如 `red-R-0`（file 0 的红车）、`red-R-1`（file 8）、`black-P-4`。
- `turn`：轮到哪方。红先。
- `status`：`playing`、`red_wins`、`black_wins`、`draw`。轮到的一方没有合法走法（将死或困毙）就判负。目前不会自动判和（`draw` 预留）。
- `inCheck`：轮到的一方是否正被将军。
- `lastMove`：最近一步的起点和终点，开局时为 `null`。
- `moves`：走法记录，用 ICCS 记法：`<起点 file 字母><起点 rank 数字><终点 file 字母><终点 rank 数字>`，file 0..8 写成 `a`..`i`，rank 就是 0..9。例如红方开局"炮二平五"是 `h2e2`（从 file 7 rank 2 到 file 4 rank 2）。

规则引擎是 `shared/xiangqi.ts` 里的纯函数，客户端可以直接用 `legalMoves(chess, from)` 求某个棋子的合法落点来高亮。

### `tower`（抽积木）

两人轮流从积木塔里抽一块出来，拿出塔外放到旁边（不放回塔顶），谁让塔倒了谁输；轮到谁时已经没有能抽的了，谁也输。人在头显里（`human`），AI 通过控制台（`ai`）。人先手。

```json
{
  "base": { "x": 2, "y": 0.8, "z": 2, "yaw": 0 },
  "size": { "l": 0.15, "w": 0.05, "h": 0.03 },
  "blocks": [ { "id": "tb-0-0", "level": 0, "slot": 0, "takenBy": null, "x": 2, "y": 0.815, "z": 1.95, "q": { "x": 0, "y": 0, "z": 0, "w": 1 } }, "..." ],
  "turn": "ai",
  "status": "playing",
  "phase": "idle",
  "active": null,
  "moves": 1,
  "lastMove": { "by": "human", "id": "tb-3-1", "from": { "level": 3, "slot": 1 }, "put": "down" },
  "aside": { "x": 2.22, "y": 0.78, "z": 2, "yaw": 0, "onFloor": false },
  "endReason": null
}
```

- `base`、`size`：塔底板上表面中心和朝向、积木尺寸，换算见上文"积木塔坐标"。
- `blocks`：全部积木，包括已经抽走放在一边的。`id` 在整局里不变，是它开局时的位置 `tb-<层>-<格>`。`level`、`slot` 是它在塔里的位置（不会变）。`takenBy`：还在塔里时 `null`，抽走后是抽它的人。`x, y, z`、`q` 是物理读回来的中心和旋转，随快照更新（放在一边的也是）。每人抽走了几块就数 `takenBy`。
- `turn`：轮到谁，`"human"` 或 `"ai"`。
- `status`：`playing`、`human_wins`、`ai_wins`。`endReason`：进行中为 `null`；结束后是 `"fell"`（塔倒了）或 `"no_moves"`（轮到的一方没有能抽的了）。
- `aside`：放一边的区域（见上文"积木塔坐标"）：`x, y, z` 是区域底面中心（`y` 是台面或地面的高度），`yaw` 是第一层的朝向，`onFloor` 表示台面放不下、放到了地上。
- `phase`：`idle`（等着走）、`held`（人手里拿着一块）、`moving`（服务器在把一块抽出来或往旁边放）、`settling`（放好了或松手了，等所有积木静下来）。
- `active`：被拿着或正在动的那块的 `id`，没有时为 `null`。
- `moves`：已经走完的步数。`lastMove`：最近一步，谁（`by`）、哪块（`id`）、从哪（`from`）、放到了哪（`put`：`"pile"` 是服务器摆到放一边的区域，`"down"` 是人自己在塔外松手放下的）；开局时为 `null`。
- 默认 12 层（36 块），`tower.start` 的 `levels` 可以是 3..18。

一步怎么走（都由服务器做，客户端只发意图、画快照）：

- AI（或人用 `tower.pull`）：服务器把那块变成运动学刚体，沿它的长边以约 0.15 m/s 抽出 `l + 0.03`（长边两头都能抽时朝放一边的区域那头抽），然后摆到放一边的区域（见下文）。
- 人用手：`tower.grab` 拿住一块（变成运动学刚体，和邻居之间几乎没摩擦），之后的 `tower.drag` 给出手从抓住时起的位移，积木跟到"抓住时的位置 + 位移"，朝向不变，速度上限约 1 m/s。积木还在塔柱里时，垂直于长边的位移（横向和上下）先乘 0.25，再夹到横向 ±4 毫米、上下 ±1 毫米以内（一条软导轨，免得把邻居推出去或把上面的塔顶起来）；离开塔柱 3 厘米以上后完全跟手（1 厘米不够：那时积木上表面还和上一层的底面齐平，Rapier 还留着它们之间的接触，积木往上一跟手就把塔上半截掀飞）。积木被抬到塔顶之上以后导轨也不再起作用。`tower.release` 时按积木在哪（`shared/tower.ts` 的 `releaseOutcome`）分三种：
  - 水平投影已经离开塔柱，而且压在放一边的区域上（那块方形四周再放宽 2 厘米，多高都算），或者还在塔柱上方但整块高过塔顶：服务器把它整齐地摆到放一边的区域（同下一条），`lastMove.put` 为 `"pile"`。这样人顺手放在区域里的积木不会把那一堆弄乱。
  - 水平投影离开塔柱（其他地方），或者中心已经出了塔柱（再松手它会从边上翻下去）：在那里松手，变回普通刚体（被手按进桌面、地面或底板里的话先抬到上面），在物理下落到桌面或地上，就留在那里。`takenBy` 记为 `human`，`phase` 为 `settling`，`lastMove.put` 为 `"down"`。
  - 其他（中心还在塔柱里、低于塔顶，没抽出来）：它变回普通刚体留在原处，`phase` 回到 `idle`，还是人走。
  拿着积木的头显断开连接等于 `tower.release`。
- 摆到放一边的区域：`phase` 为 `moving`，积木在路上不和任何东西碰撞：先升高，再平移，再落到区域里下一个位置（见上文"放一边的摆法"）上方 2 毫米，然后变回静止的普通刚体，`takenBy` 记为抽它的人。直线路线经过塔附近（离塔中心不到底板半对角线加 `l/2`）时升到塔顶之上 0.06 米再过去，否则只比起点和终点高 0.03 米。
- 放好或松手以后：`phase` 为 `settling`，等所有积木都睡着（至少 0.5 秒，最多 3 秒）。然后 `moves` 加 1，写 `lastMove`，换人走，`phase` 回到 `idle`，`active` 为 `null`；这时如果轮到的一方已经没有能抽的积木，局就结束（`endReason: "no_moves"`，刚走完的一方赢）。
- 放在一边的积木仍是普通动态刚体（塔倒下来、手指、方块都能碰动它们），睡着后不占计算；它们不算倒塌，也不算塔顶。一直保持动态是为了和其他东西一样真实，并且不用为"冻住的积木被撞"另做处理。
- `tower.pull` 来自控制台时，积木动的过程中光标跟着它（在它上方 0.08 米处，夹回盒子内），`follow` 设为 `"off"`，和控制台的 `chess.move` 移动光标是一个意思。
- 倒塌：`status` 为 `playing` 时每个物理步都检查（判定见上文"积木塔坐标"）。塔倒前 1 秒内人的软指尖（见下文"物理"）碰过塔里的积木，就算人弄倒的，人输（哪怕轮到 AI）；否则就是轮到的那一方输（包括正拿着、正在动、正在等静下来的时候）：`status` 变成对方赢，`phase` 回到 `idle`，`active` 为 `null`（手里的积木被放开）。之后 `tower.pull` / `tower.grab` 都回 `"Game over"`；积木留在物理把它们留下的地方，直到 `tower.reset` 或 `tower.end`。`endReason` 为 `"fell"`。

### `trees`（圣诞树）

```json
[
  {
    "id": "tree-3k7",
    "name": "Tree 1",
    "base": { "x": 2.7, "y": 0, "z": 2 },
    "height": 1.5,
    "lights": "twinkle",
    "star": true,
    "ornaments": [
      { "id": "orn-1a", "kind": "ball", "color": "red", "angle": 0.52, "t": 0.4 },
      { "id": "light-1b", "kind": "light", "color": "warm", "angle": 0.3, "t": 0.35 },
      "..."
    ]
  },
  "..."
]
```

- `id`：服务器给的，`tree-…`，这棵树在场期间不变。除了 `tree.place`，每条树消息都用 `tree` 字段带上它，说明是哪一棵。
- `name`：`Tree N`，N 是放这棵树时别的树都没用的最小正整数（`treeName`）：第一棵是 `Tree 1`，再放是 `Tree 2`；拿走 `Tree 1` 后再放的又叫 `Tree 1`。控制台、头显、`/` 页面都用这个名字称呼树，不显示 `id`。
- `base`、`height`：树干底面中心和树高，形状见上文"圣诞树坐标"。
- `lights`：`"off"`、`"on"` 或 `"twinkle"`，只管这棵树上挂的灯（见上文）。新放的树是 `"off"`。旧服务器的 `"warm"`、`"color"` 头显和控制台按 `"on"` 处理，其他不认识的值按 `"off"`。
- `star`：树尖上有没有星星。新放的树是 `false`。
- `ornaments`：这棵树上挂着的球和灯，按挂上去的先后排。`kind` 是 `"ball"`（球，`id` 是 `orn-…`，颜色是球的六种）或 `"light"`（灯，`id` 是 `light-…`，颜色是灯的六种）；客户端遇到没有 `kind` 的按球处理，`kind` 或颜色不认识的丢掉。`angle`、`t` 见上文。新放的树什么都没挂。每棵树各自最多 200 个；电线只连同一棵树上的灯。
- 每棵树各自装饰，互不影响。树不是物理的：方块、积木不会碰到它。

### `props`（球和气球）

```json
[
  { "id": "prop-1a", "name": "Ball 1", "kind": "ball", "variant": "soccer", "x": 1.2, "y": 0.11, "z": 2, "q": { "x": 0, "y": 0, "z": 0, "w": 1 }, "radius": 0.11 },
  { "id": "prop-1b", "name": "Balloon 1", "kind": "balloon", "color": "red", "shape": "heart", "gas": "helium", "x": 2, "y": 2.36, "z": 2, "q": { "x": 0, "y": 0, "z": 0, "w": 1 }, "radius": 0.14, "held": "right" }
]
```

- `id`：服务器给的 `prop-…`。`name`：`Ball N` / `Balloon N`，N 是同类里没用的最小正整数。
- `x,y,z` 是球心，`q` 是旋转（和方块一样），`radius` 是碰撞半径（米）。由服务器物理驱动，约 30 Hz 更新。
- `held`：拿着它的手，`"left"` 或 `"right"`；没人拿时没有这个字段。
- 球：`variant` 是下面之一（`shared/props.ts` 的 `BALLS`，RoomCore `Props.balls`），尺寸和质量照真实的球：

| `variant` | 半径 | 质量 | 弹性 | 说明 |
|---|---|---|---|---|
| `soccer`（默认） | 0.11 | 0.43 | 1.8 米落下弹回约 1.1 米 | 5 号足球，白底黑五边形 |
| `basketball` | 0.119 | 0.62 | 1.8 米落下弹回 1.2–1.4 米 | 7 号篮球，橙色带黑线 |
| `beach` | 0.2 | 0.12 | 弹得低，空气阻力大 | 充气沙滩球，六色瓣 |
| `tennis` | 0.0335 | 0.058 | 弹回约 55% | 荧光黄绿，白色弧线 |
| `bouncy` | 0.0225 | 0.05 | 弹回约 85% | 小弹力球 |

  另有摩擦、滚动阻力（滚动的球每秒减速"系数 × g"，足球从 1.5 m/s 约 3.5 秒停下）和空气阻力系数，见表。
- 气球：`color` 是 `red`、`pink`、`orange`、`yellow`、`green`、`blue`、`purple`、`gold` 之一（颜色值见 `BALLOON_HEX`），`shape` 是 `round` 或 `heart`，`gas` 是 `helium`（氦气，约 0.5 m/s 往上飘，顶到天花板停住）或 `air`（吹的，约 1 m/s 慢慢落到地上）。碰撞都按半径 0.14 米的球算（心形画成宽 0.3、高 0.28、厚 0.15 米，中心不变）；底下的结（局部 −y）总是朝下（服务器把它扶正）。绳子不模拟，客户端从结往下画：氦气球 1.2 米，空气球 0.3 米。手碰一下气球只会让它慢慢飘开。

### `dice`（骰子和骰盅）

```json
[
  {
    "id": "dice-1", "name": "Dice 1",
    "base": { "x": 2, "y": 0.75, "z": 2, "q": { "x": 0, "y": 0, "z": 0, "w": 1 } },
    "cup": { "id": "dice-1.cup", "x": 2, "y": 0.762, "z": 2, "q": { "x": 0, "y": 0, "z": 0, "w": 1 } },
    "dice": [ { "id": "dice-1.d1" }, { "id": "dice-1.d2" }, "..." ],
    "covered": true, "shaking": false, "action": null
  },
  {
    "id": "dice-2", "name": "Dice 2",
    "base": { "...": "..." },
    "cup": { "id": "dice-2.cup", "x": 1.15, "y": 0, "z": 1, "q": { "...": "..." } },
    "dice": [ { "id": "dice-2.d1", "x": 1, "y": 0.02, "z": 1, "q": { "...": "..." }, "value": 3 }, "..." ],
    "covered": false, "shaking": false, "action": null, "total": 9
  }
]
```

- 一副骰子：一个圆托盘（`base` 是托盘底面中心和旋转，半径 0.062、厚 0.012 米，深红木边、绿绒面），一个骰盅（`cup` 的位置是盅口中心，局部 +y 是盅的轴，正放时口朝下；盅口外半径 0.046、内 0.042，顶外 0.04、内 0.036，高 0.088 米，顶壁厚 0.005，顶上有个半径 0.01 米的金色钮，钮心在盅口上方 0.092 米），1–6 颗骰子（默认 5 颗，边长 16 毫米、圆角 1.8 毫米，象牙白，点是钻出来的半球，1 点和 4 点是红色）。尺寸表在 `shared/props.ts` 的 `DIE`、`DICE_TRAY`、`DICE_CUP`（RoomCore `DiceSpec`）。
- 骰子的面（骰子自己的坐标系，和房间坐标同样的轴）：+y 是 1，−z 是 2，+x 是 3，−x 是 4，+z 是 5，−y 是 6；对面加起来是 7，1-2-3 绕那个角逆时针（右手骰）。每面点的排布见 `DIE_FACES` / `DIE_PIPS`。某面的法线和竖直向上的夹角在约 15° 以内（余弦 ≥ 0.966）就算那面朝上（`dieValue`）。
- `covered`：骰盅扣在托盘上、骰子在里面。**盖着的时候服务器只发每颗骰子的 `id`，不发位置、旋转和点数**，谁都看不到里面。
- `value`：这颗骰子朝上的点数。只有在盅不扣着、整副没有动作、这颗骰子静止且放平时才有；还在滚、靠在东西上斜着时没有。`total`：所有骰子都有 `value` 时的总和，否则没有。被拿在手里的骰子没有 `value`。
- `action`：服务器正在做的动作，`null` 表示没有。`"shake"`：摇盅（约 1.6 秒：把整副提起 10 厘米左右快速摇几下再放回原处，里面的骰子真的在物理里乱滚）；`"lift"`：把盅提起来放到托盘旁边（用户右手边，同一个台面上）；`"cover"`：把滚出去的骰子收回托盘，再把盅扣上；`"drop"`：手里拿着的整副松手后落下，服务器让它正着落稳；`"seat"`：手里的盅松手时正好在托盘上方，服务器让它扣好。有动作时其他骰子消息和抓取都回 `dice_busy`。
- `shaking`：里面的骰子在撞来撞去（摇盅动作，或手拿着整副摇），给客户端放声音用。
- `held`：整副（盖着的）被哪只手拿着；`cup.held`：盅被哪只手拿着；骰子的 `held`：那颗被哪只手拿着。
- 抓取的 `id` 约定（`prop.grab`）：整副用 `<set>`（只有盖着时能整副拿起，摇它骰子就在里面响，松手落下后自动正过来）；盅用 `<set>.cup`（拿起盅就是揭开，`covered` 变成 `false`；拿着盅松手时盅口在托盘上方 3.5 厘米内、且基本正着，就扣回去，变回盖着）；一颗骰子用它的 `id`（只有揭开时）。头显按捏的位置选：盖着时捏在盅的上半部（离盅口高于盅高的 55%）拿盅，否则拿整副；揭开时拿离手最近的盅或骰子（`diceGrabId`，RoomCore `DiceSet.grabID(at:)`）。
- 服务器保证骰子不会从扣着的盅里漏出来：盅的碰撞体比画的厚一点，手拿着整副时加速度有上限，万一有骰子跑出去会被放回里面。
### `decor`（墙面挂饰）

```json
[
  { "id": "decor-1a", "name": "Frame 1", "kind": "frame", "wall": "back", "u": 1.2, "y": 1.5, "w": 0.5, "h": 0.3533, "d": 0.025,
    "size": "medium", "style": "wood", "mat": false, "image": "3f2a9c0d1e4b5a6978c0d1e2", "aspect": 1.5 },
  { "id": "decor-2b", "name": "Wreath 1", "kind": "wreath", "wall": "left", "u": 2.5, "y": 1.6, "w": 0.45, "h": 0.45, "d": 0.1, "size": "medium" }
]
```

- `id`：服务器给的，`decor-…`，这件挂饰在场期间不变。`decor.add` 之外的挂饰消息都用 `id` 指明是哪一件。
- `name`：按种类分别编号，`<种类名> N`，N 是同名里没用过的最小正整数（`decorName`）。种类名：`frame` → `Frame`、`wreath` → `Wreath`、`clock` → `Clock`、`knot` → `Chinese Knot`、`fu` → `Fu Sign`、`stocking` → `Stocking`、`bunting` → `Bunting`（`DECOR_LABELS`）。例如 `Frame 1`、`Frame 2`、`Wreath 1`、`Chinese Knot 1`。控制台、头显、`/` 页面都用这个名字。
- `kind`：`"frame"`、`"wreath"`、`"clock"`、`"knot"`、`"fu"`、`"stocking"`、`"bunting"`，各是什么、多大见上文"墙面挂饰坐标"。
- `wall`、`u`、`y`：挂在哪面墙、中心在墙上的哪里，见上文"墙面挂饰坐标"。服务器保证整件都在墙上。
- `w`、`h`、`d`：外框尺寸（米），由服务器按 `kind`、`size`（画框还有 `aspect`、`mat`）算好放进来，客户端直接用，不用自己查表。
- `size`：`"small"`、`"medium"`、`"large"`。
- 只有画框（`kind` 为 `"frame"`）才有的字段：
  - `style`：`"wood"`、`"black"`、`"gold"`、`"white"`；`mat`：有没有白卡纸（布尔）。
  - `image`：图片的 id（见下文"图片"），`null` 是空画框（头显画一块浅灰的衬板）。客户端从 `http://<服务器>:4517/images/<image>` 取图片（RoomCore 的 `Decor.imageURL`），取不到时当空画框画。
  - `aspect`：图片的宽 / 高（摆正以后），夹到 0.25..4；从没放过图片的画框是 0.75。换成 `null` 时保持原来的值，所以清空图片不改变画框的形状。
- 客户端遇到不认识的 `kind` 或 `wall` 就丢掉那一件；`name` 缺了用 `id`，`size` 缺了按 `medium`，`w`、`h`、`d` 缺了或不是正数时按种类和尺寸自己算（RoomCore 的 `DecorState`）。

## 客户端 → 服务器

所有坐标都是房间坐标（米）。超出盒子的位置会被夹回盒子内。任何客户端都可以写光标。

| type | 字段 | 作用 |
|---|---|---|
| `cursor.set` | `x, y, z` | 移动光标（不低于 0.07 米，在台面范围内时抬到台面上方，见上文 `cursor`） |
| `bubble.set` | `text` | 设置气泡文字，`""` 清空；5 秒后自动清空，再发一次（文字相同也算）重新计时 |
| `layers.set` | `count` | 设置层数，取整后夹到 1..64；光标不动，层号随之重新推算 |
| `room.set` | `width, height, depth` | 设置房间尺寸；光标、方块、地标都夹回新盒子内；尺寸和存着的房间网格不一样（差 1 毫米以上）时把网格清掉（见"房间网格"） |
| `object.add` | `x, y, z`，可选 `size`（>0，默认 0.2）、`color`（`#rrggbb`，默认 `#2f6fec`） | 放一个方块，id 由服务器生成 |
| `object.remove` | `id` | 删一个方块 |
| `objects.clear` | 无 | 清空所有方块 |
| `landmark.add` | `name`（非空，最长 60）, `x, y, z, w, h`（w、h ≥ 0），可选 `d`（≥ 0，默认 0），可选 `kind`（`"table"`、`"seat"`、`"door"`、`"window"`，其他值是格式错误） | 加地标（长方体，`x,y,z` 是中心），见上文 `landmarks` |
| `landmark.remove` | `id` | 删地标 |
| `landmark.update` | `id`（非空），可选 `name`（非空，去掉首尾空白，最长 60）、`x, y, z`、`w, h, d`（≥ 0） | 原地改地标，没给的字段不变，`kind` 改不了（多带的字段忽略）。中心夹回盒子内。没有这个 `id`、或改完和原来一样时什么也不做（不回错误、不加放置记录）；否则加一条 `landmarkUpdate` 放置记录，`placement.undo` 能撤回。见上文 `landmarks` |
| `headset.pose` | `head: {pos, forward}`, `hands: {left, right}`，手的格式同上（`palm` 可省略） | 头显上报姿态，只接受 `role=headset` |
| `chess.start` | `x, y, z`，可选 `yaw`（默认 0） | 开新局，棋盘中心放在那里（夹回盒子内）。`x, z` 落在台面（见 `landmarks` 的 `kind`）范围内时不管发来的 `y`，棋盘放在台面上：`y` = 台面顶 + 棋盘厚 0.02 米（`board.y` 是棋盘上表面，棋盘底正好贴着台面）。已有对局时直接替换 |
| `chess.place` | `x, y, z, yaw`，可选 `snap`（布尔，默认 `true`） | 移动 / 转动棋盘，不动棋局。`snap` 为 `true` 且落在台面范围内时和 `chess.start` 一样放到台面上；`false` 时 `y` 照发来的用（头显里用手拖棋盘时发 `false`，好让用户自己调高度） |
| `chess.move` | `from: {file, rank}`, `to: {file, rank}` | 走一步，服务器校验 |
| `chess.undo` | 无 | 悔一步（回到上一步之前） |
| `chess.reset` | 无 | 重新开局，棋盘位置不变 |
| `chess.end` | 无 | 结束对局，`chess` 变回 `null` |
| `tower.start` | `x, y, z`，可选 `yaw`（默认 0）、`levels`（整数 3..18，默认 12） | 搭一座新塔，底板上表面中心放在那里（夹回盒子内，底板离开墙）。中心落在台面范围内时不管发来的 `y`，底板放在台面上：`y` = 台面顶 + 底板厚。已有塔时直接替换 |
| `tower.pull` | `id` | 让服务器自己把那块抽出来摆到旁边放一边的区域。控制台发的是 AI 的一步，头显发的是人的一步 |
| `tower.grab` | `id` | 只有头显能发：人拿住一块 |
| `tower.drag` | `dx, dy, dz` | 只有头显：手从 `tower.grab` 起的位移（房间坐标，米）。`phase` 不是 `held` 时静默忽略 |
| `tower.release` | 无 | 只有头显：放手。没拿着时静默忽略 |
| `tower.reset` | 无 | 在原地按原来的层数重新搭塔，重新开局 |
| `tower.end` | 无 | 拆掉积木塔，`tower` 变回 `null` |
| `tree.place` | `x, y, z`，可选 `height`（> 0） | 再放一棵圣诞树（加一条放置记录）。已经有 6 棵、或者会和别的树重叠（见上文"圣诞树坐标"）时拒绝。树总是立在东西上：`(x, z)` 在台面范围内时 `base.y` = 台面顶，否则是地面 0，**不管发来的 `y`**。`height` 不给时地面默认 1.5 米、台面默认 0.6 米。高度夹到 0.3..2.5 米，并且星星不顶到天花板（`base.y + 1.1·h ≤ room.height`）。`x, z` 夹到让树冠不出墙（房间比树窄时放在中间），夹完再按新位置找一次台面。重叠按夹完、立好之后的位置和高度判断 |
| `tree.move` | `tree`，`x, y, z`，可选 `height`（> 0） | 把那棵树挪过来（球、灯、星星都保留，不加放置记录）。位置和高度的规则同 `tree.place`，只是 `height` 不给、而且还在同一类支撑上（地面 / 台面；`base.y > 0` 算在台面上）时保留原来的高度。挪完会和别的树重叠时拒绝 |
| `tree.remove` | `tree` | 拿走那棵树（连同它的装饰），去掉它的放置记录 |
| `tree.ornament.add` | `tree`，`kind`（`"ball"` 或 `"light"`，不给是 `"ball"`），`color`（球：`red`、`gold`、`silver`、`blue`、`green`、`white`；灯：`warm`、`red`、`green`、`blue`、`yellow`、`pink`），`angle`、`t`（有限数字） | 在那棵树上 `(angle, t)` 挂一个球或一个灯（一次一个）；`angle` 归一到 `[0, 2π)`，`t` 夹到 `0..0.92`。这棵树上球和灯合起来最多 200 个。新挂的灯和这棵树上一个挂的灯之间按上文的规则连电线 |
| `tree.ornament.remove` | `tree`，`id`（非空） | 从那棵树上摘掉一个球或灯 |
| `tree.ornaments.clear` | `tree`，可选 `kind`（`"ball"` 或 `"light"`） | 那棵树上：有 `kind` 时只摘掉那一种，没有时全摘掉 |
| `tree.lights` | `tree`，`mode`：`"off"`、`"on"`、`"twinkle"` | 让那棵树上挂的灯不亮、亮、亮并闪 |
| `tree.star` | `tree`，`on`（布尔） | 给那棵树放上或拿掉星星 |
| `browser.open` | 可选 `url`（字符串），可选 `x, y, z`（三个一起给） | 没有面板时开一个：`url` 不给时是 `https://www.google.com/`；不给位置时放在用户右手边（见上文"浏览器面板"），给了就放在那点附近、转向头。已有面板时把它挪过去（不加放置记录），给了 `url` 就同时换网址（`seq` 加 1、标题清空） |
| `browser.navigate` | `url` | 让头显打开这个网址：`url` 换掉，`title` 清成 `""`，`seq` 加 1（网址和现在一样也加，头显会重新加载）。控制台和头显都能发 |
| `browser.place` | `x, y, z` | 把面板中心挪到那点附近，转向头，推离墙、地面、台面（见上文） |
| `browser.location` | `url`, `title`（超过 200 截断）, `seq`（整数） | 只有头显：它的网页现在的网址和标题，属于状态 `seq`。`seq` 不等于当前 `browser.seq`、`url` 不是 http / https、或都没变时什么也不变；控制台发的、没有面板时发的都静默忽略。`seq` 不变 |
| `browser.click` | `u, v`（0–1） | 只有控制台，转给头显，不进状态：在网页视口的 `(u, v)` 处点一下（见上文"浏览器镜像"） |
| `browser.wheel` | `u, v`（0–1），`dx, dy`（视口宽 / 高，夹到 ±5） | 只有控制台，转给头显：在 `(u, v)` 处滚动 |
| `browser.type` | `text`（非空，超过 500 个字符截断） | 只有控制台，转给头显：打进网页里有焦点的输入框。不写日志 |
| `browser.key` | `key`：`"return"`、`"backspace"`、`"left"`、`"right"` | 只有控制台，转给头显：在有焦点的输入框里按这个键（`return` 会提交单行输入框所在的表单） |
| `browser.history` | `action`：`"back"`、`"forward"`、`"reload"` | 只有控制台，转给头显：后退、前进、刷新 |
| `browser.close` | 无 | 关掉面板，`browser` 变回 `null` |
| `decor.add` | `kind`，`x, y, z`，可选 `wall`、`size`（默认 `"medium"`），画框还可选 `style`（默认 `"wood"`）、`mat`（默认 `false`）、`image`（图片 id） | 挂一件新挂饰（加一条放置记录），中心在这个点：没给 `wall` 时挂到离这点最近的那面墙（`nearestWall`），`u` 取这点的 `x`（前后墙）或 `z`（左右墙），`y` 是这点的高度；再挪到整件都在墙上（`clampOnWall`）。带 `image` 的画框直接按图片的宽高比做。拒绝见下文 |
| `decor.move` | `id`，`x, y, z`，可选 `wall` | 把那件挪过来，规则同 `decor.add`（可以换墙），大小不变，不加放置记录 |
| `decor.resize` | `id`，`size` | 换尺寸档，中心不动（放不下时挪回墙内） |
| `decor.style` | `id`，`style` 和 / 或 `mat`（至少一个） | 只对画框：换边框材质、加或去掉卡纸。卡纸变了外框的短边会跟着变（长边不变） |
| `decor.image` | `id`，`image`（图片 id 或 `null`，必须带） | 只对画框：放上这张图片（必须已经上传，见下文"图片"），`aspect` 换成图片的宽高比，画框按新形状重算、中心不动、挪回墙内；`null` 把图片拿掉，形状不变 |
| `decor.remove` | `id` | 摘掉那一件，去掉它的放置记录 |
| `decor.clear` | 无 | 摘掉所有挂饰 |
| `follow.set` | `mode`：`"off"`、`"hand"` 或 `"head"` | 设置光标跟随（控制台和头显都能发），见下文"跟随"；其他取值是格式错误，静默忽略 |
| `language.set` | `language`：`"zh"` 或 `"en"` | 设置头显游戏提示的语言（见上文 `language`）；其他取值是格式错误，静默忽略。只有控制台能发，头显发的回 `error`，`reason` 为 `"Only the console can set the language"`（没有 `code`） |
| `prop.add` | `kind`：`"ball"` 或 `"balloon"`；`x`、`y`、`z`；球可带 `variant`（默认 `soccer`）；气球可带 `color`（默认 `red`）、`shape`（默认 `round`）、`gas`（默认 `helium`） | 在那个点放一个球或气球（球心先夹回盒子内、不进桌子里；放在桌面范围内又低于桌面时抬到桌面上），然后交给物理；加一条放置记录。最多 60 个，多了回 `too_many_props`。取值不对是格式错误，静默忽略 |
| `prop.remove` | `id` | 拿走那个球或气球 |
| `props.clear` | 无 | 拿走所有球和气球（不动骰子） |
| `prop.toss` | `id` | 把它轻轻扔给头显用户：落点在头前方 0.45 米、比眼睛低 0.35 米（胸口）。控制台和头显都能发；没有头的姿态回 `no_headset`，正被拿着回 `prop_held`。沙滩球和气球阻力大，只能尽量扔近 |
| `prop.grab` | `id`、`hand`：`"left"` 或 `"right"` | 只有头显能发：用这只手拿起一个球、气球，或骰子的一部分（`id` 约定见上文 `dice`）。这只手要被追踪到（`indexTip` 或 `palm`），而且离东西表面不超过 0.12 米；一只手一次只拿一样，拿新的会放下旧的；可以从另一只手里接过来 |
| `prop.release` | `hand` | 只有头显能发：这只手放下拿着的东西。手在动就是扔出去（速度取放手前约 0.1 秒的手速，最多 10 m/s），手不动就落下。手丢失追踪或头显断开时服务器自动放下 |
| `dice.place` | `x`、`y`、`z`；可带 `count`：1–6 的整数（默认 5） | 在 `(x, z)` 下面的台面顶上放一副骰子（不在台面上就放地上；托盘不碰墙），盖着，骰子随机朝向；加一条放置记录。最多 4 副，多了回 `too_many_dice` |
| `dice.shake` | `set` | 摇盅（`action` 变成 `"shake"`），只能在盖着时；揭开的回 `dice_not_covered` |
| `dice.lift` | `set` | 揭盅（`action` 变成 `"lift"`，`covered` 变成 `false`），盅放到托盘旁边；骰子停稳后有 `value` 和 `total`。已经揭开的回 `dice_not_covered` |
| `dice.cover` | `set` | 把骰子收回托盘、扣上盅（`action` 变成 `"cover"`）；已经盖着的什么也不做 |
| `dice.remove` | `set` | 拿走这副骰子 |
| `placement.undo` | 无 | 撤销最近一次放置（`placements` 的最后一条还在场的）：方块 → 删掉；地标 → 删掉；对局 → 结束（同 `chess.end`）；积木塔 → 拆掉（同 `tower.end`）；圣诞树 → 拿走最近放的那一棵，连同它的装饰（同 `tree.remove`）；浏览器 → 关掉（同 `browser.close`）；球或气球 → 拿走；骰子 → 拿走（同 `dice.remove`）；挂饰 → 摘掉最近挂的那一件（同 `decor.remove`）。没有可撤销的时只给发送者回 `error`，`reason` 为 `"Nothing to undo"` |

象棋消息的细节：

- `file`、`rank` 必须是整数，范围 0..8 / 0..9，否则消息格式不对，静默忽略。
- `chess.move` 校验：有对局、对局还在 `playing`、起点有棋子、是轮到的一方的棋子、走法合法。合法性包括全部规则：帅仕不出九宫，相不过河、塞象眼，马蹩腿，炮隔一子吃，兵过河前只能前进、过河后可横走，将帅不能照面（飞将），走完不能让自己被将军。不合法时状态不变，发送者收到 `error`，`reason` 是英文短句，例如 `"Not your turn: it is Black to move"`、`"Illegal move"`、`"No game"`、`"Game over"`。
- 合法时：吃子则去掉被吃的棋子，更新 `turn`、`inCheck`、`status`、`lastMove`、`moves`。
- 如果 `chess.move` 来自 `role=console` 的连接，服务器同时把光标移到终点交叉点正上方 0.08 米处（夹回盒子内），这样头显里能看到 AI 的光标"走"了这步棋。
- `chess.undo`：没有对局或一步都没走时回 `error`。服务器按 `moves` 从开局重放来悔棋，所以悔棋后 `status` 会回到 `playing`。
- `chess.place`、`chess.reset`、`chess.end` 在没有对局时回 `error`。

积木塔消息的细节：

- `levels` 必须是 3..18 的整数，`id` 必须是非空字符串，`dx, dy, dz` 必须是有限数字，否则消息格式不对，静默忽略。
- 被拒绝时状态不变，只给发送者回 `error`，`reason` 是下面之一（按这个顺序检查）：
  - `"No tower"`：没有塔（`tower.pull`、`tower.grab`、`tower.reset`、`tower.end`）。
  - `"Only the headset can grab blocks"`：`tower.grab` 不是头显发的。
  - `"Game over"`：塔已经倒了。
  - `"Not your turn: it is the AI's turn"` / `"Not your turn: it is the human's turn"`：控制台只能在轮到 AI 时走，头显只能在轮到人时走。
  - `"A block is already moving"`：`phase` 不是 `idle`。
  - `"That block cannot be taken"`：没有这块，或者按规则不能抽（已经抽走了、在最高层、是那层最后一块，见上文"积木塔坐标"）。
- `tower.drag`、`tower.release` 在没拿着积木时（或不是头显发的）静默忽略，不回 `error`。

圣诞树消息的细节：

- `kind` 不认识、颜色不在那一种的列表里（比如 `"pink"` 的球、`"gold"` 的灯）、灯的模式不在列表里，`angle`、`t`、`height` 不是有限数字（`height` 不是正数），`on` 不是布尔，`id` 是空串，除 `tree.place` 外没带 `tree` 或 `tree` 不是非空字符串，都是格式错误，静默忽略。
- 被拒绝时状态不变，只给发送者回 `error`：
  - `"Too many trees: 6 is the most"`（`too_many_trees`）：已经有 6 棵树时发了 `tree.place`。
  - `"Too close to Tree 2: trees may not overlap"`（`tree_overlap`）：`tree.place` 放的、或 `tree.move` 挪到的位置会和那棵树重叠（名字是挡着的第一棵）。
  - `"No such tree"`（`no_tree`）：`tree` 不是现在哪一棵树的 `id`（包括一棵树都没有时）。
  - `"Too many balls and lights: 200 is the most"`（`too_many_ornaments`）：这棵树上球和灯已经一共 200 个。
  - `"No such ball or light"`（`no_ornament`）：`tree.ornament.remove` 的 `id` 不在这棵树上（在别的树上也算不在）。
- `tree.lights` / `tree.star` 设成现在的值、`tree.ornaments.clear` 时本来就没有要摘的：什么也不变，不回 `error`。
- `room.set` 后每棵树按原来的高度重新放一次（保持在新房间里）；这时不检查重叠，挤到一起的树可能重叠。

浏览器消息的细节：

- `url`、`title` 不是字符串，`seq` 不是整数，`x, y, z` 只给了一部分或不是有限数字，`u, v` 不在 0–1，`key`、`action` 不是表里的值，都是格式错误，静默忽略。
- 网址校验（`shared/browser.ts` 的 `checkBrowserUrl`）：去掉首尾空白后不能为空，最长 2048 个字符，要能解析成网址，协议只能是 `http:` / `https:`，要有主机名。存的是解析后的 href。
- 被拒绝时状态不变，只给发送者回 `error`：
  - `"No browser"`（`no_browser`）：没有面板时发了 `browser.navigate`、`browser.place`、`browser.close`，或控制台发了输入消息（`browser.click` 等）。
  - `"Headset not connected"`（没有 `code`）：没有头显连着时控制台发了输入消息。
  - `bad_url`：`"Only http and https addresses can be opened"`、`"Not a web address: only http and https addresses can be opened"`、`"Address too long: 2048 characters at most"`、`"Empty address"`（`browser.open` 的 `url`、`browser.navigate`）。
- 服务器把每次改了状态的浏览器消息写进日志（`browser.navigate from console: seq 4 https://…`、`browser.location from headset: seq 4 https://… "标题"`）。输入消息和画面帧不写日志。

挂饰消息的细节：

- `kind`、`wall`、`size`、`style` 不在列表里，`x, y, z` 缺了或不是有限数字，`mat` 不是布尔，`id` 不是非空字符串，`image` 不是 24 位小写十六进制的图片 id（`decor.image` 还可以是 `null`），`decor.style` 一个都没给，都是格式错误，静默忽略。
- 被拒绝时状态不变，只给发送者回 `error`（按这个顺序检查）：
  - `"Too many decorations: 60 is the most"`（`too_many_decor`）：已经有 60 件时发了 `decor.add`。
  - `"No such decoration"`（`no_decor`）：`id` 不是现在哪一件挂饰的。
  - `"Only picture frames have a style, a mat or a picture"`（`not_a_frame`）：给不是画框的 `decor.add` 带了 `style`、`mat` 或 `image`；`decor.style` / `decor.image` 指的不是画框时 reason 是 `"Only picture frames have a style or a mat"` / `"Only picture frames can show a picture"`。
  - `"No such picture: upload it to /images first"`（`no_image`）：图片库里没有这个 id。
  - `"Too big for the back wall: 3.00 m wide, the wall is 2.50 m"`（`decor_too_big`）：这面墙比它短（或房间比它矮：`"... 0.85 m tall, the room is 0.80 m"`）。
  - `"Overlaps Frame 2 on the back wall: decorations may not overlap"`（`decor_overlap`）：放好（挪回墙内）之后和同一面墙上别的挂饰重叠（名字是挡着的第一件）。挪动、改尺寸、换卡纸、换图片导致的重叠也一样拒绝。
- 结果和现在一样（挪到原地、换成同样的尺寸或样式、同一张图片、`decor.clear` 时本来就没有）：什么也不变，不回 `error`。
- `room.set` 后每件挂饰重新挪回墙内（中心挪得最少）；这时不检查重叠，墙太短放不下的那个方向放在中间。
- 挂饰不避开门窗地标，也不管墙角处相邻两面墙上的东西挨得多近。

跟随（`state.follow`）：

- `"hand"`：光标跟着一只手的食指指尖，停在指尖正上方 0.08 米处（`y` 加 0.08，夹回盒子内）。常量是 `shared/protocol.ts` 的 `FOLLOW_HAND_OFFSET`（Swift 版 `RoomMath.followHandOffset`）。
  - 跟哪只手（`state.followHand`）：开启时右手的 `indexTip` 不为 `null` 就跟右手，否则跟左手。之后一直跟这只手；只有它连续 0.5 秒没追踪到、而另一只手追踪到了，才换成另一只手。跟的那只手没追踪到时光标不动（等它回来）。
- 跟随算出的光标位置也和 `cursor.set` 一样不低于 0.07 米、在台面范围内时抬到台面上方（见上文 `cursor`），平滑的每一步都再检查一次，所以光标不会穿过桌子。
- `"head"`：光标待在头部正前方 0.6 米处，和 `Come back to me` 一样（`shared/coords.ts` 的 `pointInFront`）。
- 两种跟随都由服务器做防抖（`server/follow.ts`，有测试；状态只在服务器内存里，不广播）。每条被接受的 `headset.pose` 算一次目标点：
  - 防跳：目标点离上一次接受的目标点超过 0.5 米时，当作追踪故障，这一帧光标不动；连续 3 条姿态都落在这个新位置附近（每条离上一条不超过 0.15 米）才接受。
  - 平滑：光标每帧走到目标点的 60%（`新 = 旧 + 0.6 × (目标 − 旧)`），离目标不到 2 毫米时直接落到目标上。开启跟随后的第一个目标点直接跳过去，不平滑。
  - 跟的点（指尖或头）丢了 0.5 秒以上再出现，或者换了手时，在新位置重新开始，不做防跳检查（仍然平滑）。
- `follow.set` 设成 `"hand"` / `"head"` 时，如果已经有头和手的数据，光标立刻按它移一次，不等下一条姿态。
- 来自 `role=console` 的 `cursor.set`（AI 点方格、换层、调高度、`Come back to me`、`Go to where I'm pointing`）和来自控制台的合法 `chess.move`、`tower.pull`（它们会移动光标）都会把 `follow` 设回 `"off"`：AI 自己动光标就是收回控制。
- 跟随期间（`follow` 不是 `"off"`），来自 `role=headset` 的 `cursor.set`（手指推光标）被忽略，免得两边抢；头显 app 跟随期间也不推。
- 头显断开时 `follow` 不变，但没有姿态，光标停在原地。

错误消息（服务器 → 发送者）：

```json
{ "type": "error", "reason": "Not your turn: it is Red to move", "code": "not_your_turn" }
```

`code` 和 `reason` 的对应（`shared/protocol.ts` 的 `ErrorCode`；`reason` 不变）：

| `code` | `reason` | 头显中文提示 |
|---|---|---|
| `no_game` | `"No game"` | 现在没有棋局 |
| `no_tower` | `"No tower"` | 现在没有积木塔 |
| `game_over` | `"Game over"`（象棋和积木塔） | 这局已经结束了 |
| `not_your_turn` | `"Not your turn: it is ..."`（象棋和积木塔） | 还没轮到你 |
| `off_board` | `"Off the board"` | 超出棋盘了 |
| `no_piece` | `"No piece at e4"` 之类 | 那里没有棋子 |
| `illegal_move` | `"Illegal move: Horse cannot go ..."` 之类 | 这步不合规则 |
| `king_in_check` | `"Illegal move: your king would be in check"` | 不能这样走：走完会被将军 |
| `nothing_to_undo` | `"Nothing to undo"`（`chess.undo`、`placement.undo`） | 没有可以撤销的 |
| `only_headset_grabs` | `"Only the headset can grab blocks"`；`prop.grab` / `prop.release` 是 `"Only the headset can grab props"` | 只有头显能拿起东西 |
| `block_moving` | `"A block is already moving"` | 有积木正在移动，稍等一下 |
| `cannot_take` | `"That block cannot be taken"` | 这块积木不能抽 |
| `no_tree` | `"No such tree"` | 没有这棵圣诞树 |
| `too_many_trees` | `"Too many trees: 6 is the most"` | 圣诞树太多了，最多 6 棵 |
| `tree_overlap` | `"Too close to Tree 2: trees may not overlap"` 之类 | 离另一棵树太近了，树不能叠在一起 |
| `too_many_ornaments` | `"Too many balls and lights: 200 is the most"` | 球和灯太多了，最多 200 个 |
| `no_ornament` | `"No such ball or light"` | 那个球或灯已经不在了 |
| `no_browser` | `"No browser"` | 现在没有打开浏览器 |
| `no_prop` | `"No such prop"`（也用于骰子里不存在的部分） | 那个东西已经不在了 |
| `too_many_props` | `"Too many props: 60 is the most"` | 球和气球太多了，最多 60 个 |
| `prop_held` | `"Ball 1 is being held"` 之类 | 它正被拿在手里 |
| `no_headset` | `"No headset pose to toss it to"` | 看不到你在哪，没法扔给你 |
| `hand_not_tracked` | `"The right hand is not tracked"` 之类 | 没看到你的手 |
| `too_far` | `"Too far away to grab"` | 离得太远了，够不着 |
| `no_dice` | `"No such dice set"` | 没有这副骰子 |
| `too_many_dice` | `"Too many dice sets: 4 is the most"` | 骰子太多了，最多 4 副 |
| `dice_busy` | `"Dice 1 is busy"` 之类（有动作或正被拿着） | 骰子正在动，稍等一下 |
| `dice_covered` | `"The dice are under the cup"` | 骰子还盖在骰盅里 |
| `dice_not_covered` | `"Cover the dice first"`、`"The cup is already off"`、`"Only a covered set can be picked up whole"` | 骰盅没有盖上 |
| `bad_url` | `"Only http and https addresses can be opened"` 之类 | 只能打开 http 或 https 网址 |
| `no_decor` | `"No such decoration"` | 那件挂饰已经不在了 |
| `too_many_decor` | `"Too many decorations: 60 is the most"` | 挂饰太多了，最多 60 件 |
| `decor_overlap` | `"Overlaps Frame 2 on the back wall: decorations may not overlap"` 之类 | 和墙上另一件挂饰叠在一起了 |
| `decor_too_big` | `"Too big for the back wall: 3.00 m wide, the wall is 2.50 m"` 之类 | 这面墙放不下这么大的 |
| `not_a_frame` | `"Only picture frames have a style, a mat or a picture"` 之类 | 只有画框能换样式和图片 |
| `no_image` | `"No such picture: upload it to /images first"` | 找不到这张图片，请先上传 |

`language` 是 `"en"` 时头显直接显示 `reason`；没有 `code` 或 `code` 不认识时也显示 `reason`（`Prompts.refusal`）。

示例：

```json
{ "type": "cursor.set", "x": 1.2, "y": 0.9, "z": 2.5625 }
{ "type": "bubble.set", "text": "I'm over here" }
{ "type": "follow.set", "mode": "hand" }
{ "type": "object.add", "x": 1.6, "y": 0.1, "z": 2.5625, "color": "#e8590c" }
{ "type": "headset.pose",
  "head": { "pos": { "x": 2, "y": 1.6, "z": 0.3 }, "forward": { "x": 0, "y": 0, "z": 1 } },
  "hands": {
    "left":  { "indexTip": null, "pointing": false, "target": null },
    "right": { "indexTip": { "x": 2.15, "y": 1.4, "z": 0.75 }, "pointing": true, "target": { "x": 2, "y": 1.4, "z": 4 } } } }
```

```json
{ "type": "chess.start", "x": 2, "y": 0.75, "z": 1.2 }
{ "type": "chess.move", "from": { "file": 7, "rank": 2 }, "to": { "file": 4, "rank": 2 } }
{ "type": "tower.start", "x": 2, "y": 0.8, "z": 2, "levels": 12 }
{ "type": "tower.pull", "id": "tb-3-1" }
{ "type": "tower.grab", "id": "tb-4-1" }
{ "type": "tower.drag", "dx": 0.05, "dy": 0, "dz": 0 }
{ "type": "tower.release" }
{ "type": "tree.place", "x": 2.7, "y": 0, "z": 2 }
{ "type": "tree.move", "tree": "tree-3k7", "x": 2.5, "y": 0, "z": 2.2 }
{ "type": "tree.ornament.add", "tree": "tree-3k7", "kind": "ball", "color": "gold", "angle": 0.52, "t": 0.4 }
{ "type": "tree.ornament.add", "tree": "tree-3k7", "kind": "light", "color": "warm", "angle": 0.3, "t": 0.35 }
{ "type": "tree.ornaments.clear", "tree": "tree-3k7", "kind": "light" }
{ "type": "tree.lights", "tree": "tree-3k7", "mode": "twinkle" }
{ "type": "tree.star", "tree": "tree-3k7", "on": true }
{ "type": "tree.remove", "tree": "tree-3k7" }
{ "type": "browser.open" }
{ "type": "browser.navigate", "url": "https://www.google.com/search?q=%E5%8C%97%E4%BA%AC%E5%A4%A9%E6%B0%94" }
{ "type": "browser.place", "x": 3.95, "y": 1.4, "z": 2 }
{ "type": "browser.location", "url": "https://www.google.com/search?q=%E5%8C%97%E4%BA%AC%E5%A4%A9%E6%B0%94", "title": "北京天气 - Google 搜索", "seq": 2 }
{ "type": "browser.click", "u": 0.42, "v": 0.31 }
{ "type": "browser.wheel", "u": 0.5, "v": 0.5, "dx": 0, "dy": 0.85 }
{ "type": "browser.type", "text": "北京天气" }
{ "type": "browser.key", "key": "return" }
{ "type": "browser.history", "action": "back" }
{ "type": "browser.close" }
{ "type": "prop.add", "kind": "ball", "variant": "basketball", "x": 2, "y": 1, "z": 2 }
{ "type": "prop.add", "kind": "balloon", "color": "gold", "shape": "heart", "gas": "helium", "x": 1.5, "y": 1.2, "z": 2 }
{ "type": "prop.toss", "id": "prop-1a" }
{ "type": "prop.grab", "id": "dice-1.cup", "hand": "right" }
{ "type": "prop.release", "hand": "right" }
{ "type": "dice.place", "x": 2, "y": 0.75, "z": 2, "count": 5 }
{ "type": "dice.shake", "set": "dice-1" }
{ "type": "dice.lift", "set": "dice-1" }
{ "type": "dice.cover", "set": "dice-1" }
{ "type": "decor.add", "kind": "frame", "x": 1.2, "y": 1.5, "z": 3.9, "size": "large", "style": "gold", "mat": true, "image": "3f2a9c0d1e4b5a6978c0d1e2" }
{ "type": "decor.add", "kind": "bunting", "x": 2, "y": 2.2, "z": 4, "wall": "back" }
{ "type": "decor.move", "id": "decor-1a", "x": 0, "y": 1.4, "z": 2 }
{ "type": "decor.resize", "id": "decor-1a", "size": "small" }
{ "type": "decor.style", "id": "decor-1a", "style": "black", "mat": false }
{ "type": "decor.image", "id": "decor-1a", "image": null }
{ "type": "decor.remove", "id": "decor-1a" }
```

头显上报频率建议约 20 Hz；姿态没变时可以少发，但至少每秒发一次。

## 图片（画框用，HTTP）

画框里的图片走普通 HTTP，和 WebSocket 同一个端口（`server/images.ts`，有测试）。图片不进状态，状态里的画框只带图片的 `id`。

- `POST /images`：请求体就是图片文件的原始字节（不是 multipart 表单）。`Content-Type` 随便写，服务器只看文件开头的字节：只收 **PNG**（`89 50 4E 47 0D 0A 1A 0A`）和 **JPEG**（`FF D8 FF`）。最大 8 MB，每边最多 16384 像素。
  - 成功：新图片回 `201`，已经有同样字节的图片回 `200`（并把它排到列表最前），响应体都是 JSON `{ "id": "3f2a9c0d1e4b5a6978c0d1e2", "width": 4032, "height": 3024 }`。
  - `id` 是图片字节 SHA-256 的前 24 位十六进制（小写），所以同一张图传几次都是同一个 `id`。
  - `width`、`height` 是**摆正后**的像素尺寸：PNG 读 IHDR；JPEG 读第一个 SOFn 帧头，再看 APP1 里 EXIF 的方向标签（0x0112）：方向是 5–8（转了 90°）时宽高互换。文件本身原样保存、原样返回，不旋转。所以客户端解码时要按 EXIF 方向摆正（`UIImage` / `NSImage` 会自动摆正；直接用 `CGImageSourceCreateImageAtIndex` 不会，要用 `CGImageSourceCreateThumbnailAtIndex` 加 `kCGImageSourceCreateThumbnailWithTransform`），画框的宽高比按摆正后的算。
  - 失败时回纯文本原因：`400 "Empty body: send the picture's bytes"`、`413 "Picture too large: 8 MB at most"`、`415 "Only JPEG and PNG pictures can be uploaded"`、`400 "Could not read the picture's size"`、`400 "Picture too large: 16384 pixels per side at most"`。
- `GET /images/<id>`：图片字节，`Content-Type` 是 `image/png` 或 `image/jpeg`，`Cache-Control: public, max-age=31536000, immutable`（`id` 跟着内容走，永远不变）。`id` 必须正好是 24 位小写十六进制，否则（包括 `..`、`%2F` 之类想跳出目录的）和不存在的图片一样回 `404`。
- `GET /images`：已存的图片 `[{ "id", "width", "height" }, ...]`，最近上传的在前，控制台用它列"最近的图片"。
- 用法：先 `POST /images` 拿到 `id`，再发 `decor.image { id: 画框的 id, image: 图片 id }`（或 `decor.add` 带 `image` 直接挂一个装着这张图的画框）。服务器按 `width / height` 设画框的 `aspect`。RoomCore 的 `Decor.imageURL(server:id:)` 从 WebSocket 地址（`ws://mac.local:4517/ws?...`）拼出 `http://mac.local:4517/images/<id>`，`Decor.imagesURL(server:)` 拼出上传 / 列表地址。
- 存在哪：默认是仓库根目录下的 `data/images/`（不进 git），环境变量 `IMAGES_DIR` 可以换；每张图一个文件 `<id>.png` 或 `<id>.jpg`，先写临时文件再改名。服务器启动时读一遍这个目录。没有删除接口，也不限总数（要清理就删目录里的文件再重启）。测试里的 `startApp` 不给 `imagesDir`，图片只放在内存里，不碰磁盘。
- 没有鉴权，和 WebSocket 一样，局域网里谁都能传。

## 房间网格（真实房间的形状，HTTP）

头显用 ARKit 的场景重建（scene reconstruction）扫出房间真实表面的三角网格（墙、地面、沙发、柜子、床……），转到房间坐标、简化后上传给服务器；控制台取回来在 3D 视图里画成浅灰色的形状。没有颜色和贴图（app 拿不到摄像头画面）。格式和构建在 `shared/mesh.ts` 和 RoomCore 的 `RoomMesh.swift` 里各有一份，同样的输入得到同样的字节（两边测试用同一个例子，核对点数、三角形数和编码后字节的 SHA-256）。

### 二进制格式

小端，28 字节头，然后是数据：

| 偏移 | 类型 | 内容 |
| --- | --- | --- |
| 0 | 4 字节 ASCII | `RMSH` |
| 4 | u32 | 版本，`1` |
| 8 | u32 | 顶点数 `V` |
| 12 | u32 | 三角形数 `T` |
| 16、20、24 | f32 ×3 | 这份网格是按哪个房间做的：宽、高、深（米） |
| 28 | f32 × 3V | 每个顶点的 `x, y, z`，**房间坐标**（原点在前左下角，x 右、y 上、z 往里，米，和上文"坐标约定"一样） |
| 28 + 12V | u32 × 3T | 每个三角形三个顶点的下标 |

- 总长必须正好是 `28 + 12V + 12T`。
- 绕向：在房间坐标里算 `(b − a) × (c − a)`，指向这块表面被看到的那一侧（朝房间里面）。SceneKit / RealityKit 把房间的 `(x, y, z)` 画在 `(x, y, −z)`，镜像会把绕向反过来，所以画的时候每个三角形按 `(a, c, b)` 画（RoomCore 的 `RoomMesh.forRendering()`），正面还是朝房间里的那一面。控制台开背面剔除，所以从房间外面看墙是透明的，能看进房间。
- 限制（两边一样）：最多 150 000 个顶点、300 000 个三角形、8 MB；至少 3 个顶点、1 个三角形；房间每边 0.5–50 米；每个坐标都是有限数，在房间盒子往外放宽 0.5 米（`MESH_MARGIN`）以内；下标都小于 `V`。
- 不合格时的原因（服务器回 400，太大回 413，纯文本）：`Empty body: send the mesh's bytes`、`Mesh too large: 8 MB at most`、`Not a room mesh: it must start with RMSH`、`Unsupported mesh version 2: only 1`、`Mesh too large: 150000 vertices and 300000 triangles at most`、`Mesh is empty: at least 3 vertices and 1 triangle`、`Mesh length does not match its vertex and triangle counts`、`Mesh room size is not valid: each side must be 0.5–50 m`、`Mesh vertex 12 is not a finite number`、`Mesh vertex 12 is outside the room box (more than 0.5 m)`、`Mesh triangle 7 refers to a missing vertex`。

### 从原始表面构建（`buildRoomMesh` / `RoomMesh.build`）

输入是若干块原始表面（每块是 ARKit 的一个 mesh anchor），已经转到房间坐标；每块可以带每个顶点的法线、每个三角形是不是被分类为天花板。按顺序：

1. 有法线时，三角形的绕向和三个顶点法线之和相反就把它翻过来（不依赖 ARKit 的绕向约定）。
2. 有一个角在房间盒子外 0.3 米（`BUILD_MARGIN`）以外的三角形丢掉。
3. 去掉天花板：被分类为天花板的三角形，以及三个角都在房间高度往下 0.25 米（`CEILING_BAND`）以内、法线朝下（单位法线的 y < −0.7）的三角形，都丢掉。这样从上面、前面看都不会被天花板挡住。
4. 顶点聚类简化：按 6 厘米（`START_CELL`）的格子把顶点归到格子里，每个顶点挪到它所在格子里顶点的平均位置；三角形里有两个角落到同一个格子（退化）、和前面某个三角形是同样三个格子（重复，不管顺序）、或者面积为 0 的都去掉。输出的顶点按第一次被用到的顺序编号。结果超过上面的限制时格子放大 1.5 倍（`CELL_GROWTH`）从头再来，直到不超。

### HTTP 路由

和 WebSocket 同一个端口（`server/mesh.ts`，有测试）。同一时间只存一份网格。

- `POST /mesh`：请求体就是上面格式的原始字节。按上面的限制校验，还要求网格头里的房间尺寸和服务器当前的房间一样（差 1 毫米以内），否则回 `409 "Mesh is for a 6.24 x 2.70 x 9.38 m room but the room is 4.00 x 2.50 x 4.00 m: send room.set first"`。成功时新的网格回 `201`，和存着的一模一样的字节回 `200`，响应体都是 `{ "id", "vertices", "triangles" }`；新网格替换旧的，状态里的 `mesh` 跟着变并马上广播。
- `GET /mesh`：网格字节，`Content-Type: application/octet-stream`，`ETag` 是带引号的 `id`，另有 `X-Mesh-Id: <id>`，`Cache-Control: no-cache`；带 `If-None-Match` 且和 `ETag` 一样时回 `304`。没有网格时回 `404 "No room mesh: scan the room in the headset"`。
- `DELETE /mesh`：删掉网格（状态里 `mesh` 变成 `null`），回 `200 "Room mesh removed"`；本来就没有时回 `404 "No room mesh"`。
- RoomCore 的 `RoomMesh.url(server:)` 从 WebSocket 地址拼出 `http://<主机>:<端口>/mesh`。没有鉴权，局域网里谁都能传。

### 换房间（`room.set`）时

网格的坐标是相对房间原点和朝向的，重新校准（扫描或两次捏）会挪动原点，旧网格就对不上了。规则：`room.set` 的新尺寸和网格头里的尺寸差 1 毫米以上时，服务器把网格清掉（状态 `mesh` 变 `null`，文件也删掉）；尺寸一样时留着。头显每次校准完（`Scan room` 的 `Use this room`、两次捏）都会等服务器的房间变成新尺寸后重新上传网格（见 `visionos/README.md`），所以扫描后很快就有新网格。尺寸没变但原点挪了的重新校准，在新网格上传之前旧网格会短暂偏一点。

### 存盘

默认存在仓库根目录下的 `data/room-mesh.bin`（不进 git），环境变量 `ROOM_MESH_FILE` 可以换；先写临时文件再改名。服务器启动时先读房间布局，再读这个文件：文件合格、而且是按读回的房间尺寸做的，才放进状态；否则不用（留着不动，下次上传时覆盖）并在日志里写原因。测试里的 `startApp` 不给 `meshFile`，网格只放在内存里。

## 按网格校正地标（控制台的 `Fit landmarks to mesh`）

扫描出的桌子、座位盒子常常不准（顶高、位置、大小）。控制台可以拿房间网格（见上文"房间网格"）给每个地标算一个"网格说它应该是多大"的盒子，人看过以后再用 `landmark.update` 改过去。计算全在控制台（RoomCore 的 `LandmarkFit.swift`，纯函数，`swift test` 测），服务器只收 `landmark.update` / `landmark.add`，不知道有这回事。规则（数值都是 `LandmarkFit` 里的常量）：

- **平面三角形**：单位法线 `y ≥ 0.8`（和水平面夹角不到约 37°，只算朝上的面，桌子底面不算）、重心高 0.1–1.6 米。共一条边、重心高差不超过 3 厘米的平面三角形连成一块"平面片"。所以桌面、椅面这类连续的平面各成一片；高度不同的相邻家具（隔着竖直的侧面，或台阶）不会连在一起。
- **每个地标找哪一片**：门（`kind` 是 `door`）、窗（`window`）和三边有一个是 0 的扁平地标不算，写 `door — not fitted` / `window — not fitted` / `flat marker — not fitted`。地标占地四周 0.4 米内一个三角形都没有：`no mesh near it`。否则取和占地（四周放宽 0.1 米）重叠面积最大的那片；一片都不重叠时取四周 0.4 米内面积最大的那片（这时一定算 `big`，写 `the nearest flat surface is outside it`）；连这样的片都没有：`no flat surface found`。
- **顶高**：那片三角形按重心高做面积直方图（每格 2 厘米，相邻三格合计），最多的那格是顶；顶上下 4 厘米内的三角形是"顶面"（再加上同样高度、重心在地标占地里的其他平面三角形，凹凸的垫子可能断成几片），新顶高是顶面三角形重心高的面积加权平均。顶面不到 0.02 平方米：`no flat surface found`。
- **占地**：顶面三角形顶点的 x、z 范围（两头各去掉 1%，防零星尖刺），再每边加 1/4 个格子。格子取顶面三角形边长的中位数：网格是按格子聚类简化的（见上文"从原始表面构建"），边缘顶点被平均到格子里面，每边平均缩进约 1/4 格。最后夹回房间盒子内。
- **底**：保持原来的底不变（扫描出的桌子、座位底在地面 `y = 0`，手标的盒子也保持它自己的底），新的 `h` 是新顶减底，`y` 是两者中点。这样台面的顶 `y + h/2`（`isSurface` / `surfaceTop`）就是网格的顶。
- **分级**：改完和原来（按厘米取整后）一样：`none`，写 `already matches the mesh`。不是台面（没有 `kind` 的手标盒子，如 `Island`）：`big`，写 `marked by hand, not a scanned table or seat`。顶高差不超过 5 厘米、中心水平移动不超过 10 厘米、宽 `w` 和深 `d` 各自变化不超过原来的 20%：`small`（可以直接用）；否则 `big`（要人在 3D 视图里看一眼）。
- **不是长方形的顶（L 形沙发）**：顶面三角形按局部格子大小画到方格上（每个三角形盖住的格子中心都算，再加上它重心所在的格子），先膨胀一格再腐蚀一格（4 邻域），补上小洞和缺口。占用格子占它们外接矩形的比例（填充率）低于 0.75（`splitFill`）时，切成至多 3 个（`maxParts`）互不重叠的长方形：每次取"占用格子最多、且至少 90% 占用（`partFull`）、不碰已取格子"的长方形，再把边上占用不到 60%（`trimShare`）的行或列削掉（留给下一块），取走，重复；窄于 0.25 米（`minPartSide`）或小于 0.15 平方米（`minPartArea`）的不算一块，到这样的为止。有 2 块以上才拆：最大的一块是原地标的新盒子，其余每块是一个新地标，`kind`、顶高、底和原地标一样，名字是**基名**加字母（`Seat 1 B`、`Seat 1 C`，跳过已有的名字）；基名是原名去掉末尾所有单独的 B–Z 字母（`RoomScanFitter.partBaseName`：`Seat 1 B`、`Seat 1 B B` 的基名都是 `Seat 1`），所以拆 `Seat 1 B` 得到的是 `Seat 1 C`，不再是 `Seat 1 B B`。每块不和别的块相邻的边按上面的规则加 1/4 格，相邻的边不加。块的边按格子切，误差约一格。拆分总是 `big`，原因 `splits into 2 boxes (L shape)`（3 块时其余两块在最大块同一侧是 `U shape`，否则 `T shape`）。真实数据：两张矩形桌的填充率 0.84、0.69（后者切不出两块合格的，不拆），L 形沙发 0.49。
- **哪些三角形算一个地标的顶**：先让每个地标选好自己的片，再算顶；别的地标选中的片永远不并进来。其他片里同样高度、在占地内的平面三角形，只有一步步（每步不超过 1.5 个格子，`joinCells`）连到这个顶上才并进来：凹凸垫子碎成的几块挨着，会并进来；站在沙发拐角里的茶几隔得远，不会。新台面也一样：相邻、顶高差不超过 4 厘米的未用片合成一个台面，再按上面的规则拆。
- **同一件家具的几个盒子**（拆分应用之后的 `Seat 1` 和 `Seat 1 B`）：几个地标选中同一片时，片上每个三角形只归离它最近的那个盒子（按到盒子占地的距离，一样近时按到中心的距离，再一样时归排在前面的地标），各自只用自己那一份算顶、算占地、判断要不要拆。所以应用过的拆分再校正时不会再拆，也不会出新台面；和兄弟盒子相邻的那条边只会留在原处或往回退，不会往兄弟里推（不然接缝处的网格加上 1/4 格的外扩，每校正一次就往里多吃一点）。一个地标分不到够大的顶（比如和另一个地标一模一样的副本），写 `same surface as Seat 1 — nothing left to fit; remove it if it is a copy`，归 `none`。
- **新台面**：没有被哪个地标用到的平面片，顶高 0.2–1.3 米、顶面至少 0.25 平方米，而且顶面面积的一半以上不在任何有体积的地标（门窗除外）或任何建议盒子的占地里（四周放宽 5 厘米）；比某个座位的顶高 5 厘米以上、又大半在那个座位四周 0.4 米内的，当作沙发的靠背或扶手，不算。每片建议一个立在地上的盒子（算法同上），顶低于 0.55 米叫座位（`kind` `seat`），否则叫桌子（`table`），名字是扫描的命名法里最小的空号（`Table 3`、`Seat 2`）。按中心 `z` 从前往后、再按 `x` 从左往右排。
- 结果是确定的：同样的网格和地标得到同样的建议和顺序。

控制台界面见 `macos/README.md`。`Apply` 发 `landmark.update`（只带变了的字段，取到毫米），拆分时紧接着为每块发一条 `landmark.add`（带同样的 `kind`）；`Add as Table 3`（拆分的新台面是 `Add as Seat 2 and Seat 2 B`）发 `landmark.add`。每条消息一条放置记录，`Undo Last Placement` 一次撤一条：拆分先撤掉 `Seat 1 B`，再把 `Seat 1` 恢复原样。拆出来的块 `kind` 是 `seat` / `table`，所以和别的台面一样抬光标、有碰撞体、能放东西（`bun test` 验证过）。头显下次 `Scan room` 的 `Use this room` 会把自动名的地标全换掉，校正和按网格加的台面都会被覆盖（见上文 `landmarks`）；拆出的 `Seat 1 B` 这类名字（自动名加 B–Z 字母，旧版控制台留下的 `Seat 1 B B` 也算）现在也算自动名（`RoomScanFitter.isAutoLandmarkName`），会一起被换掉——这要头显装上新版本才生效，旧版本扫描时会留下它们。


## 物理

- 只在服务器上跑一份刚体模拟（`server/physics.ts`，Rapier），60 Hz 步进。客户端不做物理，只按快照画方块的位置和 `q`。
- 静态碰撞体：地面（`y = 0`）、盒子的四面墙、每个台面地标（`kind` 是 `table` / `seat`，或没有 `kind` 的 `Table N` / `Seat N`，见上文 `landmarks`；整个长方体，三边都要大于 0），有对局时还有棋盘薄板（尺寸见上文）。`room.set`、地标增删改和棋盘移动后重建，重建时叫醒方块和积木。所以方块、倒下的积木会落在桌面、椅面上，不会穿过去掉到地上。台面和棋盘薄板、积木塔底板重叠没关系（都是静态的）。
- 动态刚体：方块。`object.add` 在给的点生成方块（无旋转），然后下落。`object.remove` / `objects.clear` 删掉对应刚体。物体静止后会睡眠，睡眠后不再因物理广播。
- 手：每只手上报的 `indexTip` 处放一个半径 0.04 米的运动学球，`palm` 处放一个半径 0.06 米的球。球按上报位置以速度驱动（下一步移到新位置），所以会推开方块而不是穿过去。值为 `null` 或头显断开时去掉。
- 棋子不是物理刚体。
- 软指尖（只和积木碰）：每只手的 `indexTip` 处另有一个半径 0.012 米的动态小球（质量 0.2 千克，不受重力，不转），只和积木碰撞，不碰底板、地面、桌子、方块。它不是瞬移到手的位置，而是每步按"0.05 秒内追上手指"要一个速度（差距先减去 4 毫米死区，速度最多 1.5 m/s），再用不超过 15 牛 × 步长的冲量去达到这个速度。所以在空中它紧跟手指；顶在一块不动的积木上时，推力约是 240 N/m ×（手指"伸进"木头的深度 − 4 毫米），最多 15 牛。一块积木重约 1.3 牛，压在下面的积木要约 5–15 牛才推得动：手指靠在塔上、几毫米的跟踪抖动都推不动东西；按进 1–2 厘米只会让上面没压东西的积木挪一点；要把一块推出来得跟着它一直往里推；手快速（约 0.5 m/s 以上）穿过塔会把塔撞倒。手指离小球超过 0.1 米（被积木挡在后面、跟踪跳变）时小球松开，穿过去，等离开所有积木后才重新变实；新出现的手也是这样。人正拿着积木（`phase` 为 `held`）时和放手后 0.3 秒内，两只手的软指尖都不碰积木（服务器从消息里分不出是哪只手在捏，所以两只都关），免得捏的那只手把塔碰倒。头显里积木只接受"看着捏"（间接输入），手指直接碰到积木不再算拿起，而是由软指尖去推它。
- 积木塔（`server/towerSim.ts`，由 `server/physics.ts` 在每个物理步里驱动）：底板是静态碰撞体；每块积木是动态长方体刚体（密度 600 kg/m³，摩擦 0.6，碰撞体比名义尺寸窄 1 毫米、短 2 毫米，免得并排的积木互相蹭；每块多 8 次求解迭代，有少量线性和角阻尼，开了 CCD）。为了让 0.03 米高的积木叠起来不被压扁、不歪，整个世界的接触刚度（Rapier 的 contact natural frequency）从默认 30 调到 240，18 层的塔静止后和理想位置相差 2.5 毫米以内。手的大球（指尖 0.04、手掌 0.06）和积木不碰撞（碰撞组），方块、地面、墙和积木照常碰撞。积木只碰得到每只手另放的一个**软指尖**（见下一条）。拿着、抽出、摆到一边、松手后等它落下这些定时的动作都在物理循环里做，不在纯函数 reducer 里；reducer 只检查 `tower.pull` / `tower.grab` 并设 `phase` 和 `active`。积木的位置和塔的 `phase`、`turn`、`status` 每步读回状态，和方块一样约 30 Hz 广播。刚搭好的塔在头 10 个物理步内收到的一步会等这 10 步过完再开始（这之前接触还没建立，运动学积木会把上面的层一起带走）。

- 球、气球和骰子（`server/propsSim.ts`，由 `server/physics.ts` 每步驱动）：都是动态刚体，开了 CCD。另加一块天花板（`y = 房间高`）静态碰撞体。球按 `BALLS` 表设半径、质量、弹性、摩擦；每步加上空气阻力（½ρC<sub>d</sub>Av²）和滚动阻力（球贴着下面的面时）。气球加浮力（氦气）或净重（空气）、较大的阻力和把结扶正的力矩，最高 4 m/s。
- 碰撞组：手的大球碰世界、方块、球和骰子，每只手各有自己的位，被拿着的东西只忽略拿它的那只手（放手后 0.3 秒、而且直到手离开它为止都不碰，免得刚扔出去又被手挡住）。球和骰子也碰积木塔的积木。方块不碰下面说的腿。
- 腿：头显有头的姿态、而且头高于 1 米时，在头正下方（往后 0.08 米，眼睛在脸前）放一个从地面到 0.5 米高、半径 0.15 米的运动学胶囊，按速度驱动，只碰球和气球。所以走过去会把地上的球踢开；蹲下或坐着（头低于 1 米）时没有腿。
- 拿着：被拿着的东西仍然是动态刚体（所以不会穿过桌子和墙），每步要一个速度去追"手指 + 抓住时的偏移"（2 步内追上，最多 12 m/s，加速度最多 150 m/s²；整副骰子 40 m/s²，免得骰子被甩穿盅），转动跟着手掌方向；拿着时不受重力。
- 骰子：每颗是圆角立方体（质量 4.5 克，摩擦 0.45，弹性 0.45），盅是 16 片凸壳侧壁加顶和钮。盖着时盅的碰撞体挂在托盘刚体上（托盘质量一直按托盘加盅算，揭开时不跳）。静止 0.25 秒后才读点数；斜靠着超过 0.6 秒的骰子轻轻推一下，让它倒平。`shake`、`lift`、`cover`、`drop`、`seat` 都在物理循环里按时间驱动，结束时 `action` 变回 `null`。

## 存盘

- 服务器存两个文件：房间布局（`room`、`layerCount`、`landmarks`、`decor`，`server/persist.ts`，见这几条）和房间里放的东西（`server/scene.ts`，见下文"放的东西"）；房间网格另存在 `data/room-mesh.bin`（见上文"房间网格"）。头显扫描房间发的 `room.set`、`landmark.add` / `landmark.remove`，控制台的 `layers.set` 和 `landmark.update`，所有 `decor.*` 消息，都会改到它们。墙上挂的东西是用户布置自己真实房间的一部分，所以和房间布局存在一起；画框里的图片另存在 `data/images/`（见上文"图片"），布局文件里只有图片的 `id`。
- 文件默认是仓库根目录下的 `data/room-layout.json`（按服务器代码的位置找，不按启动时的当前目录），环境变量 `ROOM_LAYOUT_FILE` 可以换路径。格式是 `{ "version": 1, "room": {...}, "layerCount": 32, "landmarks": [...], "decor": [...] }`（`decor` 每件和状态里的一样）。
- 这几样一变就在 300 毫秒后写一次（扫描时连着来的一串 `landmark.add` 只写一次），先写临时文件再改名；服务器停下或收到 SIGTERM / SIGINT 时把还没写的立刻写掉。写失败只记日志，不影响服务器。
- 地标的 `kind` 有就存；读回时没有 `kind` 的（旧文件）照常读，`kind` 不认识的丢掉这个字段。
- `decor`：版本号还是 1。没有这个字段的旧文件照常读（没有挂饰）；不是数组时当作没有。每件单独校验（`shared/decor.ts` 的 `normalizeDecor`）：`id`、`name` 不是非空字符串，`kind`、`wall` 不认识，`u`、`y` 不是有限数字，或者 `id` 和前面的重复，就丢掉这一件，不影响别的和整个布局；`size` 缺了按 `medium`，画框的 `style` 不认识按 `wood`、`image` 不是合法 id 按 `null`、`aspect` 不是正数按 0.75；`w`、`h`、`d` 按种类和尺寸重算，再挪回读回的房间的墙内。最多读 60 件。读回时不检查重叠，也不检查图片还在不在（不在的话客户端取图得到 404，当空画框画）。挂饰和地标的放置记录存在放的东西的文件里（见下文），所以两个文件都在时重启后 `placement.undo` 照样能摘掉最近挂的；只有布局文件时没有记录。
- 启动时读回：文件不在、读不了或内容不对（版本不是 1、尺寸不是正数、缺字段等）就用默认房间，没有地标。读回的数值和消息一样过同样的限制（房间每边 0.5–50 米，层数 1–64，最多 100 个地标）。光标放在新房间的中间、第 9 层。

### 放的东西

- 存方块、圣诞树、球和气球、骰子、象棋对局、积木塔和放置记录（`server/scene.ts`）。文件默认是 `data/room-scene.json`，环境变量 `ROOM_SCENE_FILE` 可以换。和布局分开放，因为物理一直在改这些东西的位置，写得比布局勤。
- 格式：`{ "version": 1, "objects": [...], "trees": [...], "props": [...], "dice": [...], "chess": { "board": {...}, "moves": ["h2e2"] } | null, "tower": {...} | null, "placements": [...] }`。方块、树（连同球、灯、星星、`lights` 的 `on` / `twinkle`）、球和气球、骰子、积木塔每件和状态里的一样；象棋只存棋盘位置和着法，读回时按规则重放，局面、该谁走、将军、胜负都由着法得出。
- 什么时候写：这几样（引用）变了以后 1 秒（`SCENE_SAVE_DELAY_MS`）写一次，不跟物理每一步写；那时还有东西在动（方块、球、骰子、积木没睡）就再等，直到都静下来，但从第一次改动算起最多等 10 秒（`SCENE_SAVE_MAX_WAIT_MS`）。先写临时文件再改名；服务器停下或收到 SIGTERM / SIGINT 时立刻写。写失败只记日志。
- 都按静止存：没有东西被手拿着（`held` 不存），骰子没有 `action`、不 `shaking`；被拿着的球、骰子按存的那一刻的位置存，读回后是自由的，自己落下。盖着的骰子不存每颗的位置和点数（本来就不该知道），读回后模拟把它们摆在托盘上；揭开的骰子存位置和点数。积木塔有人拿着或有积木正在滑（`phase` 不是 `idle`）时，存的是最近一次没人动时的塔（`phase` `idle`，积木在那时的位置）；连这个都没有就不存塔。读回的塔一律 `phase` `idle`、`active` 为空。已经倒了或分出胜负的塔照原样存，积木在哪就在哪。
- 读回：文件不在、读不了、不是 JSON 或 `version` 不是 1，房间就是空的。否则每件单独校验，不对的只丢这一件：方块的 `id`、尺寸（0.01–2 米）、颜色（`#rrggbb`）、位置和旋转；树的 `id`、`name`、`base`、`height`、`lights`、`star`，树上每个球或灯单独校验（种类和颜色要配，`angle` 归到 0–2π，`t` 夹到 0–0.92）；球的种类、气球的颜色、形状、气体，半径按种类重算；骰子 1–6 颗，盅和每颗的 `id` 按套的 `id` 重新生成，点数只认 1–6，全有点数时重算 `total`；象棋重放不通（有一步不合法）就不要这局；积木塔每块的 `id` 要和层、位对上，层数 3–18。重复的 `id` 只留第一个；树重名时后来的换一个空名字。四类各有上限（方块 500、树 6、球和气球 60、骰子 4 套）。
- 读回后和 `room.set` 一样放回读回的房间里（`fitIntoRoom`）：方块、棋盘夹进墙内，树重新站到它脚下的桌面或地上，球、骰子挪回墙内；积木塔的底板不在房间里就不要这座塔。然后放置记录只留东西还在的（`presentPlacements`：方块、树、球、骰子、对局、塔在这个文件里，地标和挂饰在布局文件里；浏览器的不存），对局、塔各留最后一条，顺序不变。
- 物理世界在启动时就按读回的状态建好：先建地面、墙、桌面和椅面的碰撞体，再建方块、积木、球、骰子的刚体，所以放在桌上的东西不会穿下去。
- 新做的 `id` 不会和读回的东西撞上（服务器做 `id` 时跳过房间里已有的）。
- 不存：头显（姿态、手）、光标、气泡、跟随、浏览器面板（那一页是头显加载的，重启后自己弹到用户面前不好；要用再开）、提示语言（见上文 `language`）、控制台连接数。这些重启后回到初始值。没给文件时（测试里的 `startApp` 不给 `sceneFile`）什么都不读不写。

## 还没做的

- 摄像头画面回传、地标绑定智能家居动作，都还没有对应消息。
