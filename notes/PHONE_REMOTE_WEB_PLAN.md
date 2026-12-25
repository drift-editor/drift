# 手机远程访问方案：chronos WebSocket + Nim 绘制的手机专用 HTML 界面

## 定稿与实现范围说明（最新）

- **第二批已实现（本版）**：在手机对话框与既有抽屉基础上新增以下真实可用功能（全部纯 Nim `dom` 绘制、文本 `textContent` 渲染，客户端由 `nim js` 编译内嵌）：
  - **Agent 与模型选择控件**：放在底部圆角输入卡片的工具行内（顺序：图片附件图标 → Agent 胶囊 → 模型胶囊 → 右侧发送/停止圆角按钮；顶部栏不放选择器，只保留抽屉汉堡图标、状态点与标题/连接状态），点击弹出底部滑出选择面板（纯 CSS transform 动画）。Agent 列表来自 `CommonAgents`（过滤未配置命令的 `custom`），选择走桌面 `app.selectAgent`；内置 HTTP Agent 的模型列表提供 preset（auto/lightweight/heavyweight）与 `allBuiltinModels` 启用模型（走 `selectPreset`/`selectModelForPreset`），ACP Agent 的模型列表来自实时会话上报的 `acpModelOptions`（走 `aiThread.setAcpModel`），模型列表未加载时自动触发线程启动加载并在 `amkModelsChanged` 到达时实时推送到手机。`ai.user` 广播由主线程统一发出。
  - **完成提醒**：AI 回合结束（`ai.done`）且手机页面处于后台标签或聊天未滚到底部时，浏览器标题变为 `[已完成] Drift`、屏幕底部上方弹出提示浮条（点击浮条清除提醒并滚到底部），并播放纯 Nim 生成的双音 WAV 提示音（WAV 字节在 Nim 内合成后 base64 编码为 `<audio>` data URI；首次点击页面时用静音 `<audio>` 解锁 iOS 浏览器音频限制）。页面切回前台 `visibilitychange` 自动清除标题提醒。纯局域网 HTTP 非 secure context 下不使用 Web Push。
  - **图片/拍照附件**：图片按钮唤起 `<input type="file" accept="image/*">`（该 input 已 append 在 DOM 内 `display:none`），Nim 侧用 `dom.FileReader.readAsDataURL` 读为 base64 并显示缩略图（可删除、最多 3 张、单张 ≤6.5MB；WS 帧上限相应提升至 12MB）。发送时主线程将 base64 解码保存到系统临时目录 `drift_remote_uploads/`：ACP Agent 声明 `promptCapabilities.image=true` 时发送原生 `{"type":"image",...}` content block（含 steering 消息路径），否则或内置文本模型回退在 prompt 中附带本地图片文件路径供读取。桌面与手机气泡只显示干净的 `[图片 xN]` 标记与文本。
  - **`@` 文件引用补全**：输入框 `@`（位于行首或空白后）触发搜索弹层，服务端从 `buildQuickOpenFiles` 过滤返回最多 15 条相对路径候选；点击候选替换当前 `@query` 片段。桌面发送时扫描 prompt 中 `@path` 标记，读取工作区内 ≤64KB 的非二进制小文件正文（总量 ≤48KB）附在发给模型的 prompt 里，而用户气泡只保留干净的 `@path` 文本。所有列表循环内点击回调统一使用**工厂 proc** 生成独立闭包环境，规避 Nim 循环变量共享闭包环境的坑（`app_ai.nim` 已有同类注释）。
  - **跑命令能力（不在输入区放预设按钮/命令栏）**：初版曾在输入区加 `>_` 命令栏和预置 shell 命令 chip，后按反馈移除——与主流 Agent 手机端一致，手机输入区只保留**图片附件 + 输入框 + 发送**；跑测试/命令应由用户在对话里直接让 AI 执行（后续可把 AI 的工具调用/终端输出渲染成对话内的命令卡片）。底层仍保留 `remote_runner` 工作线程执行模块（并发上限 3、尾部 64KB 截断、带请求 `id` 的结果队列）及客户端 `commandOutput` 结果卡片渲染逻辑，作为后续 AI 终端工具卡片的承载层。
  - **循环闭包与 DOM 挂载修复**：修复了循环内 `let` 被多个闭包共享捕获（导致点非末行按钮拿到最后一项值）的问题（全部改为工厂 proc）；修复了隐藏文件 input 未 append 进 DOM 的问题；修复了补全弹窗初次加载 items 为空时误调 `hideMentionPopup` 导致后续服务端建议被过滤的问题。
- **历史会话列表（P1 的第四项）暂未做，刻意不做假 UI**：Drift 当前 `aiThread` 只有单会话模型（`newSession()`/`clearSession()`，无多会话句柄与历史会话索引），ACP 的 `session/load` 重放恢复逻辑尚未在 `ai_thread.nim` 实现；抽屉里现有的 `+` 新建会话是真实的新会话，但无法列出并真正恢复同项目的历史会话上下文。后续若要真会话列表，需先在 `ai_thread` 接入 ACP `loadSession` 能力检测 + `session/load`（并处理重放 `session/update` 历史消息的标记/合入），再把会话元数据索引持久化到本地。
- **客户端编译技术已定稿为 `nim js`**（不采用 BindWeb WASM）：手机端界面与 WebSocket 逻辑全部用 Nim 编写（`import dom` 构建 DOM、文本一律 `textContent`、`jsffi`/`importjs` 声明少量浏览器 `WebSocket`/`setTimeout` API），由 `scripts/build_remote_client.sh` 用 `nim js` 编译为 `resources/remote/client.js`，经 `staticRead` 内嵌进 Drift 二进制。仓库无手写 JS 源码，HTML 仅含 `<script src="/client.js?token=...">` 外链标签（浏览器 WebSocket 客户端技术上无法零 JS 执行）。
- **手机端界面结构已定稿**：主界面为全屏 `AI 对话`（聊天历史气泡、`ai.chunk` 流式追加、`ai.user` 统一广播避免重复气泡、原生输入框 + 发送/停止按钮，无底部 Tab）；**左上角放三横汉堡图标**，点击从左侧滑出**抽屉（drawer，CSS transform 滑入/淡出，遮罩点击或关闭图标收起）**展示**本地项目列表**（来自 `app.recentFiles` 中 `isFolder` 的最近项目文件夹加当前工作区，标注当前项目，**不是项目里的单个文件**）；点击项目行发送 `project.open` 在桌面执行 `app.openFolder` 并 `addRecentFolder` 切换工作区，收到 `project.opened` 后抽屉收起并弹 toast。协议对应 `projects.list` / `project.open` ↔ `projects.list` / `project.opened`（无单个文件预览协议）。 项目行右侧另有 `+` 按钮（`project.newSession`）：点击阻止冒泡（`stopPropagation`），在桌面切到该项目后调用现有 `aiPanel.onNewChat`（内部 `aiThread.newSession()` + `clearChat()`）新建 AI 会话，并向所有手机广播新的空会话快照（清空手机旧聊天），向点击端发送 `project.sessionStarted` 收起抽屉并提示已新建会话。下文中与三 Tab 或 `files.list`/`file.content` 相关的旧描述以本节为准。
- **协议补充**：`file.open` 的服务端回执为 `{"type":"opened","path":...,"name":...}`（仅向发起方 `clientId` 发送）；另有通用 `toast {message}` 提示。下文中描述三 Tab（含 Status）或 `file.content` 预览的细节以本节定稿范围为准，其余 WS 传输、线程桥接、`clientId` 设备去重计数与样式一致性规范均已按方案实现。

---


## 结论与目标

手机远程访问采用 **`chronos` WebSocket 长连接 + 手机专用 HTML 界面**，并满足约束：

- **界面代码 100% 用 Nim 编写**：页面 DOM/SVG 由 Nim 代码创建与更新，通信走浏览器 `WebSocket`；**仓库中不出现任何手写 JS 源码**。
- 客户端 Nim 源码通过 **`nim js`** 编译成 JS bundle，在编译 Drift 时通过 `staticRead` **内嵌进 Drift 可执行文件**。用户只需运行一个 Drift 二进制，无需额外部署静态资源或启动脚本。
- 服务端复用 `chronos`（`drift.nimble` 现有依赖），跑在独立的 chronos 事件循环线程上，与 Drift 主 UI 线程通过**线程安全命令/事件队列**桥接，不在服务线程直接操作 `App`/UI 状态。
- 保留已完成的桌面入口：状态栏手机图标 + `Remote Access` 二维码弹窗（`QRgen` 生成 QR、`Start`/`Stop`、`Copy URL`、Overlay 弹窗交互）。

顺带解决当前初版实现暴露的三个问题：
1. **连接设备数跳动（3 和 4 之间跳）**：旧实现用 `$remoteAddress()`（`IP:临时源端口`）作为客户端 key，手机浏览器每次新建 TCP 连接源端口都变，一台手机被算成多台。改为**按已建立 WebSocket 会话的稳定 `clientId` 去重计数**（页面关闭时 `finally` 立即清理）。
2. **用 HTTP 2 秒轮询代替实时通信**：手机与桌面之间改走 `/ws` WebSocket 长连接，AI 流式回复、文件内容、连接状态都由服务端主动实时推送。
3. **手机端只有占位卡片**：补齐真正的手机三页界面（**AI 对话 / 文件 / 状态**），支持发 prompt、看流式回复、浏览/打开文件查看代码、看桌面与连接状态。

---

## 关键边界说明："不要 JS 代码"与"浏览器不执行 JS"是两回事

必须先明确一个标准浏览器的技术事实：

- **HTML 标签本身没有内置的 WebSocket 客户端**。浏览器里发起 `new WebSocket(...)`、接收消息并更新页面 DOM，本质上必然由浏览器中的脚本（JS 引擎）执行。浏览器原生"零 JS 执行"的通信只有普通链接跳转、表单提交、`iframe target` 或 `<meta http-equiv="refresh">` 定时整页刷新——这些都**无法使用 WebSocket 推送**。
- 因此，**"chronos WebSocket 推送" 与 "浏览器进程完全不运行任何 JS" 是互斥的**。

本方案选择把用户的约束落实为 **"零手写 JS 源码，全部逻辑与界面由 Nim 代码生成"**：

- 手机客户端源码全部是 `.nim` 文件，用 Nim 官方 JS 后端（`nim js`）编译。
- DOM 操作使用 Nim 工具链自带模块 **`import dom`**（Nim 2.x 中位于工具链 `lib/js/dom.nim`，不是 `std/dom`），或直接用 `std/dom` 兼容别名（实现时以本机工具链 `nim check --backend:js` 验证为准）。
- 浏览器 `WebSocket` 和少量浏览器 API（如 `localStorage`）没有现成 std 封装时，用 **`jsffi` 写约 20 行纯 Nim 类型/方法声明**（例如 `type WebSocket = ref object of JsRoot`，`proc newWebSocket(url: cstring): WebSocket {.importjs: "new WebSocket(#)".}`），**仍不手写任何 JS 代码文件或内联 JS 字符串逻辑**。
- 仓库里只有 Nim 源码 `.nim`；JS bundle 是编译产物，只负责被服务端原样下发给浏览器执行。

> 若未来改为要求"浏览器端完全不执行任何 JS"：必须放弃浏览器内 WebSocket，退回"纯服务端 HTML 输出 + 表单 POST + `<meta http-equiv="refresh">` 定时刷新"。本方案不采用该路径（与选定的 WebSocket 传输冲突）。

---

## 架构与线程模型

```
手机浏览器 (iOS Safari / Android Chrome)
  │  界面由 Nim 编译的 bundle 构建 DOM（HTML 元素，textContent 渲染文本）
  │  WebSocket: ws://<桌面局域网IP>:<port>/ws?token=...
  ▼
chronos 服务线程 (独立线程，独立 chronos EventLoop)
  │  StreamServer (createStreamServer) 监听 0.0.0.0:<port>
  │  ├─ GET /            → token 校验 → 返回 HTML 外壳（仅 <div id="app"> + <script src="...">）
  │  ├─ GET /client.js   → token 校验 → 返回内嵌的 Nim JS bundle（staticRead）
  │  └─ GET /ws?token=.. → WebSocket 101 升级 → RFC6455 帧收发循环
  │
  │  入站队列 (phone → app): seq[RemoteInboundCmd]   （Lock 保护）
  │  出站队列 (app → phone): seq[string JSON 广播]    （Lock 保护）
  ▼
Drift 主 UI 线程 (run 主循环每帧调用 pollRemoteBridge)
  │  执行指令：aiPanel.onSend / openBuffer / 读取 aiPanel.messages / buildQuickOpenFiles ...
  │  转发事件：amkResponseChunk / amkResponseDone / amkError / amkFileChanged → JSON 入出站队列
  ▼
桌面原有 Drift 状态与渲染（AI Panel、Buffers、Editor）
```

### 线程安全规则

- 所有 `App`、`AIPanel`、`SynEdit`、AIThread 调用**只发生在 Drift 主线程**。
- `RemoteSharedObj` 内含 `lock: Lock`，队列和会话计数均在 `withLock` 块内读写（沿用现有 `remote_server.nim` 的 `Lock` 模式，避免 `std/atomics` 在非 `{.gcsafe.}` 声明上的告警）。
- 服务线程持有全部已连接的 WS 会话表（只在服务线程自己的 chronos 事件循环内访问，天然单线程无锁；从主线程来的广播通过出站队列进入，由服务线程在 `sleepAsync` 循环里取出并逐会话 `await write`）。
- 因为 chronos 协程都在服务线程单线程内协作调度，只要保证**每个 WS 帧组装成一个完整 `string` 后单次 `transp.write(frameStr)` 调用**，帧字节就不会在 `await` 切换点交错。

---

## WebSocket 传输层选型

`chronos` 4.6.0 本身**不带**完整 WebSocket 模块（源码树中无 `websocket` 模块，只有 HTTP server/client）。

| 方案 | 依赖与兼容性 | 工作量 | 结论 |
|---|---|---|---|
| **chronos `StreamServer` + 自写精简 RFC 6455 服务端**（`sha1`+`base64` 来自 stdlib，帧读写约 180–220 行） | 零新增依赖；`chronos` 与 stdlib 均已有 | 中（帧协议边界需单测覆盖） | **选用**。局域网 `ws://` 明文即可，无 TLS 需求 |
| `websock` 包（Status 的 `nim-websock`） | 本地虽有 0.5.0 缓存，但它要求 `nim >= 2.2.14`（当前 nimble 工具链为 `2.2.10`），并额外拉入 `nimcrypto`、`bearssl`、`chronicles`、`zlib` | 小（但依赖冲突排查重） | 不选，依赖负担与 Nim 版本约束不匹配 |
| 复用现有 `HttpServerRef` 挂 `Upgrade` | `HttpServerRef` 内部拥有连接读取循环和 keep-alive 状态机，升级后接管裸 `StreamTransport` 易与内部 HTTP 解析冲突 | 高且脆弱 | 不选 |

### 为什么用 `StreamServer` 而不是 `HttpServerRef`

使用 `chronos/transports/stream` 的 `createStreamServer`（源码确认 `StreamTransport` 提供 `readLine`、`readExactly`、`readOnce`、`write`、`closeWait`）：

1. 连接进来后，用 `readLine(transp, limit = 8192)` 逐行读取请求行和 HTTP 头直到空行（限制最大头数与总字节数，例如 32 行 / 32 KB，防慢速攻击占用，握手读取可包 `withTimeout`）。
2. 解析请求行 `GET <path> HTTP/1.1` 和请求头为小写 `Table[string, string]`：
   - 若 `path == "/ws"` 且请求头含 `Upgrade: websocket`、`Sec-WebSocket-Key`、token 正确 → 计算握手 `Sec-WebSocket-Accept = base64(sha1(key & GUID))`，回写 `101 Switching Protocols` 响应头，然后**把该 `transp` 的所有权完全交给 WS 会话协程**，不再当 HTTP 处理。
   - 其余 HTTP 路径（`/`、`/client.js`、其他）→ 校验 token，回标准 `HTTP/1.1 200/403/404` 带准确 `Content-Length` 与 `Connection: close` 头，`await transp.write(...)` 后关闭连接。无需 keep-alive，逻辑简单可靠。

### 服务端 RFC 6455 帧处理要点

- **握手**：GUID 常量 `258EAFA5-E914-47DA-95CA-C5AB0DC85B11`；SHA1 摘要后用 `std/base64` 编码为字符串。用 RFC 6455 官方测试向量验证（`dGhlIHNhbXBsZSBub25jZQ==` → `s3pPLMBiTxaQ9kYGzzhZRbK+xOo=`）。
- **收帧（client → server）**：用 `transp.readExactly` 精确读 2 字节头；解析 `FIN`/`opcode`/`MASK`/`payloadLen`；支持 7 位、`126`（16 位大端）、`127`（64 位大端，取前 53 位安全值并拒绝超过上限的值）长度编码。
  - **安全硬规则**：RFC 6455 要求客户端发往服务端的帧必须 `MASK = 1`；服务端收到的未掩码帧直接发送 Close 并断开。
  - **消息大小上限**：单帧/单消息最大 `256 KB`，超限立即关闭连接，防内存耗尽。
  - `opcode` 处理：
    - `0x1`（text）：解析为 JSON 字符串交给业务处理。
    - `0x9`（ping）：回 `0xA`（pong）携带相同 payload（pong 写帧用独立帧构造）。
    - `0xA`（pong）：忽略。
    - `0x8`（close）：回发 close 帧并结束会话协程、关闭 transport（触发 `finally` 清理会话表）。
    - 浏览器对单次 `ws.send(string)` 总是发单个 `FIN=1` 的 text 帧，初版可拒绝非 `FIN` 的分片帧（收到分片帧按协议错误关闭）并写明注释，降低状态机复杂度。
- **发帧（server → client）**：**不掩码**，组帧头（opcode `0x1` text 或 `0xA` pong / `0x8` close + 长度编码）后拼接 payload 成一个 `string` 一次性 `await transp.write(...)`。

---

## 连接计数规则（修掉 3/4 跳动）

- 手机端 Nim 客户端在首次加载时生成一个随机 `clientId`（例如 16 字节随机 hex），存入 `localStorage`（键如 `driftRemoteClientId`）；刷新页面或 WS 断线重连时读回同一个 `clientId`。
- WS 升级成功后，服务端先等客户端发送 `hello` 消息携带 `clientId`（握手超时如 5 秒未完成 `hello` 则关闭连接，防止裸 TCP 连接占名额）。
- **桌面弹窗和手机状态页显示的 `Devices connected` = 当前已完成 `hello` 握手、处于活跃状态的 WS 会话中，按 `clientId` 去重后的数量。**
  - 一台手机开一个页面 → 1 个 `clientId` → 计数恒为 `1`。
  - 手机网络切换导致新旧两条 WS 短暂并存 → 同一个 `clientId` 去重后仍为 `1`；旧协程在 `finally` 中从会话表移除自己的实例时不误删同 `clientId` 的新会话（按会话实例 ID 移除，计数再按当前存活会话的 `clientId` 集合去重）。
  - 一台手机同时开两个标签页各自一个 WS、不同或相同 `clientId`：默认按 `clientId` 计为同一台设备（符合"几台手机"语义）。
- 手机页面里显示的活跃连接数与桌面弹窗使用同一个字段，口径一致。

---

## WebSocket 消息协议（文本帧，JSON）

统一 UTF-8 JSON 对象，含 `type` 字段。使用 `std/json` 的 `%*` 与 `parseJson` 生成/解析，不要手工拼 JSON 字符串。

### 客户端 → 服务端

| `type` | 字段 | 说明 |
|---|---|---|
| `hello` | `clientId: string` | 首条消息，声明稳定设备 ID；服务端随后下发初始快照 |
| `ping` | — | 应用层保活（配合 WS 帧层 ping/pong 皆可，HTTP 层不再需要） |
| `ai.prompt` | `text: string` | 发送给 Drift 当前 AI 会话的 prompt（主线程调用与桌面发送框一致的逻辑） |
| `ai.stop` | — | 请求停止当前 AI 生成（主线程调用现有 `aiPanel.onStop` 回调，非空时调用） |
| `files.list` | `query: string`, `reqId: int` | 请求文件列表（`query` 支持文件名过滤） |
| `file.open` | `path: string`, `reqId: int` | 请求打开指定文件并获取内容（`path` 必须在服务端允许的文件列表/工作区范围内，见安全节） |
| `status.get` | — | 主动请求一次状态快照 |
| `theme.get`（可选，常规由 `welcome`/`theme` 自动下发） | — | 请求当前主题 token 表 |

### 服务端 → 客户端

| `type` | 字段 | 触发时机 |
|---|---|---|
| `welcome` | `clientId`, `devices`, `activeFile`, `branch`, `lspLabel`, `streaming` | 完成 `hello` 后 |
| `status` | `devices`, `activeFile`, `branch`, `lspLabel`, `streaming` | `status.get` 响应，或状态变化时广播 |
| `theme` | `colors: {tokenName: "#rrggbb", ...}` | 首次 `welcome` 附带或单独下发；桌面切换主题时主动广播，手机据此更新 CSS 变量 |
| `ai.history` | `items: [{role, text}]` | `hello` 后或重连后下发，用 `app.aiPanel.messages` 构建 |
| `ai.user` | `text` | 手机或桌面发送新用户消息时广播（去重由桌面统一广播为准，见下） |
| `ai.chunk` | `text` | 主线程收到 `amkResponseChunk` 时实时转发 |
| `ai.thinking` | `text` | 可选：主线程收到 `amkThinking` 时转发（手机可折叠显示或忽略） |
| `ai.done` | — | 主线程收到 `amkResponseDone` / `amkCancel` / `amkError` / `amkTurnError` 收尾时 |
| `ai.error` | `message` | `amkError` / `amkTurnError` 时附带可读错误文本 |
| `files.list` | `reqId`, `items: [{name, path}]` | 对应 `files.list` 请求的响应（含 `reqId` 让客户端忽略过期响应） |
| `file.content` | `reqId`, `path`, `name`, `content`, `truncated` | 对应 `file.open` 请求的响应 |

### AI 消息同步注意（避免桌面与手机重复气泡）

- 手机发送 `ai.prompt` 时，**不要**让手机端先本地插入一条 user 气泡然后桌面又推一次 `ai.user`（会产生两条用户消息）。
- 统一策略：手机发送后只清空输入框并置"等待中"视觉状态；`ai.user` 和后续 `ai.chunk`/`ai.done` 全部由主线程广播回来。
- 在 `app.nim` 的 `aiPanel.onSend` 里加广播（用户消息与桌面手动输入走同一个入口，天然同步所有客户端与桌面面板）：
  - 发 `ai.user {text: 原始输入 text}`；
  - 手机收到 `ai.user` 即追加 user 气泡。
- `ai.history` 只在 `hello` 握手和重连时下发；重连替换整个聊天列表容器内容，避免重复追加。

---

## 手机界面设计（Nim 绘制 DOM，无手写 JS）

### 技术形式

- 客户端源码：`src/remote_client/main.nim`（按需拆 `ui_dom.nim`、`ws_client.nim`、`state.nim` 等纯 Nim 子模块，放同目录）。
- DOM 构建全部用 `dom` API：`createElement` / `createTextNode`、`setAttribute`、`textContent = ...`、`appendChild`、事件监听 `addEventListener`（Nim `dom` 内置事件转换）。
  - **安全要求**：所有 AI 回复、用户输入、文件路径和代码内容**一律通过 `textContent` 渲染，绝不用 `innerHTML` 拼接**（防 XSS）。若以后要 Markdown 富文本渲染，也用纯 Nim 写轻量解析器生成 `dom` 节点，不在浏览器里跑第三方 Markdown JS 库。
- 样式：纯 CSS 字符串写在 Nim 常量里（`<style>...</style>` 标签文本），走暗色主题与圆角卡片风格，配色可参考现有 Catppuccin 暗色基调。CSS 只是样式声明，不含任何脚本。
- 字体与代码显示：代码视图用等宽字体 `<pre>`（`white-space: pre; overflow: auto`），首版纯文本代码 + 行号列，后续可加基于服务端/客户端 Nim 的简单 token 着色（生成 `<span>` DOM 节点）。首版不引入任何第三方 JS/CSS 包（不依赖外网 CDN，局域网离线可用）。

### 页面布局与三 Tab（竖屏优先）

```
┌─────────────────────────────────────┐
│ ● Connected    Drift Remote         │  顶部状态栏（圆点绿=WS已连，灰/红=断开重连中）
├─────────────────────────────────────┤
│  Chat Tab                           │
│  ┌───────────────────────────────┐  │
│  │ User: 帮我看下 auth 逻辑       │  │
│  └───────────────────────────────┘  │
│  ┌───────────────────────────────┐  │
│  │ Assistant: 目前登录在…(流式) ▌ │  │  流式追加 textContent / 末节点更新，自动滚到底部
│  └───────────────────────────────┘  │
│  ┌───────────────────────────────┐  │
│  │ [多行输入框 textarea]  [发送] │  │  调起手机原生键盘；streaming 时显示 [停止]
│  └───────────────────────────────┘  │
├─────────────────────────────────────┤
│   💬 Chat      │   📁 Files   │ ⚙ Status │  底部三 Tab 栏（固定底部，emoji 或 CSS 小图标）
└─────────────────────────────────────┘
```

**Tab 1：AI 对话（Chat）**
- 消息列表容器（flex 纵向布局，独立滚动区 `flex: 1; overflow-y: auto`），用户消息右对齐气泡，AI 消息左对齐卡片，whitespace pre-wrap 保留换行和缩进。
- 流式输出更新：当前正在 streaming 的 assistant DOM 节点引用由 Nim 侧变量持有，`ai.chunk` 到达时直接修改该节点的 `textContent = 累计文本` 并滚动到底部（不必每条 chunk 重建整个列表，O(1) 更新，长回复也不卡）。
- 底部输入区：`<textarea>`（自适应行高 1–4 行）+ `发送` 按钮；AI streaming 期间按钮切换为 `停止`（发 `ai.stop`）。键盘回车默认换行，点按钮发送（手机端最稳，避免虚拟键盘回车行为差异）。

**Tab 2：文件浏览与代码查看（Files）**
- 未选文件时：顶部 `<input>` 搜索框（`input` 事件触发 Nim 侧过滤本地已拉取的列表，或发 `files.list {query}` 带防抖）；下方文件列表（显示文件名 + 相对路径或所在目录名，点击行发 `file.open`）。
- 选中文件后：切到代码子视图，顶部返回按钮（`← Files`）+ 当前文件名 + 行数信息；主体为横向可滚动的 `<pre>` 代码区，Nim 代码把 `file.content` 按行拆成带行号文本或直接文本节点渲染。
- 大文件保护：桌面返回内容上限（如最多前 200 KB 或 3000 行），超出时 `truncated: true`，手机顶部显示"文件过大，仅显示前 N 行"。

**Tab 3：状态（Status）**
- 卡片式键值对：WebSocket 连接状态（已连接/重连中）、当前桌面活动文件名、Git 分支、桌面 LSP 状态标签、当前在线手机设备数、AI 是否正在生成。
- 重连逻辑（纯 Nim 代码）：WS `onclose` 后更新状态文本与状态灯，用 `setTimeout`（通过 `jsffi` 声明的 Nim proc）按 1s → 2s → 4s → 5s 上限退避自动重连；重连成功后自动重发 `hello` 并刷新 `ai.history` 与状态快照，不需要用户手动刷新页面。

---

## 桌面与手机端 UI 风格一致性规范

核心原则：**颜色来自同一运行时主题源，结构令牌与语义映射用同一个纯 Nim 模块共享，组件视觉按映射表对齐；只在触屏点击热区与密度上做有节制的适配。** 禁止两端各自硬编码一套颜色。

### 1. 颜色令牌：单一运行时源（`currentTheme` → CSS 变量）

- 手机 CSS **一律只引用 CSS 自定义属性**（如 `var(--surface)`、`var(--bg)`、`var(--text)`、`var(--accent)`），**不允许写死任何 hex 颜色**（例如不写 `#252536`、`#1d2021`）。
- 语义 token 直接对应 `src/ui/theme.nim` 的 `ThemeColor` 枚举白名单（`tcBackground`、`tcSurface`、`tcSurfaceHover`、`tcBorder`、`tcText`、`tcTextSecondary`、`tcTextDisabled`、`tcAccent`、`tcAccentHover`、`tcSuccess`、`tcWarning`、`tcError` 等）。CSS 变量命名统一小写连字符映射：`tcSurfaceHover → --surface-hover`、`tcTextSecondary → --text-secondary`、`tcAccentHover → --accent-hover`，映射函数在共享模块里只有一份。
- 服务端生成 HTML 外壳时读取当前 `currentTheme.getColor(...)`，内联生成纯 CSS `<style>:root{--bg:...;--surface:...;}</style>`（带 alpha 时用 `rgba(...)`），手机首帧就是桌面当前主题，无白屏/错色闪烁，且这段内联内容只是 CSS 不含 JS。
- **桌面切主题 → 手机实时跟随**：主线程在 `pollRemoteBridge` 里比较上次推送的主题指纹（主题名 + 关键色值拼接），变化时通过 WebSocket 广播 `theme` 消息（`colors` 字典）；手机端 Nim 代码调用 `document.documentElement.style.setProperty("--surface", val)` 批量更新变量即可，不需要刷新页面。桌面 `RemoteDialog` 本身每帧读 `currentTheme`，因此桌面弹窗与手机始终同色。

### 2. 结构与角色令牌：C 端和 JS 端共享同一个纯 Nim 文件

新增 **`src/remote_shared/ui_tokens.nim`**——纯 Nim、不 `import` 任何 uirelays/系统专用类型（只用 `string`、`int`、`float` 和普通枚举/object），因此：

- 服务端（Nim C 后端）`import` 它，用于 `RemoteDialog` 与生成主题 CSS 变量；
- 手机客户端（`nim js` 后端）`import` **同一个文件**，用于设置 DOM 尺寸、字号、圆角、间距与图标 SVG 路径。

共享内容分两类：
- **硬结构常量（两端字面一致）**：间距刻度 `SpaceXs=4`、`SpaceSm=8`（对齐桌面 `MessagePadding = 8`）、`SpaceMd=12`、`SpaceLg=16`；消息气泡垂直间距 `BubbleGap`（对齐桌面 `MessageGap = 4` 的节奏或统一取 8，选定后在共享常量里一处定义）；圆角 `RadiusSm=4`、`RadiusMd=6`、`RadiusLg=8`；字号刻度 `FontCaption=12`、`FontBody=14`、`FontTitle=16`、`FontCode=13` 及对应行高倍数；字体角色栈常量 `FontStackUi`（手机系统 UI 字体栈）、`FontStackMono`（`ui-monospace, SFMono-Regular, Menlo, Consolas, monospace`）。
- **语义角色 → 颜色 token 的纯函数映射（不写死 hex）**：例如
  - `userBubbleBgToken()` 返回 `tcSurfaceHover`，`assistantBubbleBgToken()` 返回 `tcBackground`；
  - `statusDotToken(state)`：已连接/运行中 → `tcSuccess`，生成中/警告 → `tcWarning`（或 `tcAccent` 按选定规范），错误/连接失败 → `tcError`，停止/断开中 → `tcTextDisabled`。
  - 桌面 `RemoteDialog` 画状态圆点时调用**同一个 `statusDotToken` 函数**把结果映射到 `ThemeColor`，手机端 Nim 也把同一个枚举映射为 CSS 变量名 `var(--...)`——状态色语义两端绝不错位（不会出现手机绿、桌面蓝）。

### 3. 组件级视觉映射表（严格对到桌面现有实现）

桌面基准（源码核实值）：AI 面板容器底色 `tcSurface`、边框 `tcBorder`（`ai_panel.nim:1748-1749`）；用户气泡底 `tcSurfaceHover`、助手气泡底 `tcBackground`（`ai_panel.nim:1633`），气泡正文 `tcText`，thinking/辅助文字 `tcTextSecondary`，1px 边框 `tcBorder`，内边距 `MessagePadding = 8`、间距 `MessageGap`；用户气泡右侧有一条距右缘 1px、宽 3px、上下内缩 4px 的 `tcAccent` 强调条（`ai_panel.nim:1873-1874`）。

| 组件 | 桌面实现来源 | 手机 HTML（Nim `dom` 构建）对应样式 |
|---|---|---|
| 聊天页面底色 / 卡片 | AI 面板 `tcSurface`，边框 `tcBorder` | 聊天容器 `background: var(--surface)`，卡片 1px `var(--border)` 边框 |
| 助手消息气泡 | `tcBackground` 底、`tcText` 字、1px `tcBorder` 边 | `background: var(--bg); color: var(--text); border: 1px solid var(--border)`，圆角 `RadiusLg`，内边距 `SpaceSm`（8px），左侧对齐 |
| 用户消息气泡 | `tcSurfaceHover` 底 + 右侧 `tcAccent` 强调条 | `background: var(--surface-hover); color: var(--text)` + 右侧 3px `var(--accent)` 竖条（CSS `border-right: 3px solid var(--accent)` 或绝对定位小条），右侧对齐 |
| Thinking / 次级信息 | `tcTextSecondary` | `color: var(--text-secondary)`，字号 `FontCaption` |
| 主按钮（发送 / Start） | `remote_dialog.drawButton(primary = true)`：`tcAccent` 底、悬停 `tcAccentHover`、白字 | `background: var(--accent)`（active/hover 态用 `var(--accent-hover)`）、白字、`RadiusMd` 圆角；无 border |
| 次按钮（Copy / Close / 文件行） | `tcSurface` 底、`1px tcBorder` 边、`tcText` 字、悬停 `tcSurfaceHover` | 同一组 CSS 变量公式；文件列表行底色 `var(--surface)`，active 态 `var(--surface-hover)` |
| 顶栏 / 底部 Tab 栏 | 面板 header：`headerBg`（桌面 `tcSurface` 系）、底/顶 1px `tcBorder`、选中态 `tcAccent` | 背景 `var(--surface)`，分隔线 `var(--border)`；当前选中 Tab 文字与上边框用 `var(--accent)`，未选中 Tab 用 `var(--text-secondary)` |
| 状态圆点 | `statusDotToken(state)` 映射的 `ThemeColor` | 同一个函数映射出的 `var(--success/--error/--text-disabled...)` 圆点 |
| 代码视图 / 行号 | `tcBackground` 编辑区底、`tcLineNumber` 行号色（可选） | 代码区 `var(--bg)`，行号 `color: var(--line-number, var(--text-secondary))`，等宽 `FontStackMono`、字号 `FontCode` |

**图标一致性**：手机端需要的少量小图标（发送、关闭、返回、Tab 图标）直接从 `resources/icons/codicons/*.svg` 提取 `<path d="...">` 数据放进共享的 `ui_tokens.nim` 常量字符串，手机端 Nim 代码用 `document.createElementNS("http://www.w3.org/2000/svg", "svg")` + `path` 节点画出 SVG，设 `fill = "currentColor"`。这样图标几何形状与桌面完全同源，且颜色自动继承 `var(--text)` / `var(--accent)` 等当前主题色，不引外部图标库或 JS。

### 4. 触屏适配边界（允许不同的地方）

"风格一致"不等于把手机按钮也缩成桌面 32px 高。允许调整且**只在**以下维度调整：
- 最小点击热区：按钮高度 ≥ 40px（建议 40–44px），列表行高 ≥ 44px；通过增大内边距实现，不改变背景/边框/字号层级。
- 横向留白：手机两侧边距 12–16px（桌面面板边距按窗口宽适配），气泡最大宽度约 88–92%（桌面按面板比例）。
- 字号下限：正文不小于 14px（防 iOS 输入框聚焦自动放大，手机输入框 `font-size` 设 ≥16px 或用 `maximum-scale` 之外的常规字号——输入框字号建议 16px，避免 iOS 自动缩放页面破坏布局；其余正文 14px 层级仍从共享刻度来，输入框字号作为共享常量 `FontInputMobile = 16` 显式定义）。

### 5. 自动化防走偏检查

- 纯函数测试：遍历 `ui_tokens` 用到的所有颜色 token 名，确认都能映射到合法 `ThemeColor` 且服务端 `themeColor → CSS 变量名` 双向映射唯一。
- 主题生成测试：用 `catppuccin-mocha.yml`（深色）和 `light.yml`（浅色）加载为 `currentTheme`，断言生成的 `:root` CSS 变量值与 `currentTheme.getColor(tcXxx)` 一致；模拟切主题后生成的 `theme` JSON 字典同步变化。
- 手动视觉对照清单：深/浅两套主题下，桌面 `Remote Access` 弹窗与手机网页（真机或浏览器移动模拟宽度）并排截图对照：首屏背景、主按钮、用户/助手气泡、状态圆点四处是否同色系同风格。

---

## 主线程桥接与桌面事件挂钩

在 `src/app/app_remote.nim`（被 `app.nim` include）中实现并挂到 `app.nim` 主循环：

### 桥接数据结构（放在 `src/services/remote_server.nim` 或独立 `remote_bridge.nim`）

```nim
type RemoteInboundCmd* = object
  kind*: string   # "ai.prompt", "ai.stop", "files.list", "file.open", "status.get", "hello"
  text*: string   # prompt 文本、query 或 path
  clientId*: string
  reqId*: int

# 主线程消费：inbox（服务线程 push，主线程 pop）
# 主线程广播：outbox（主线程 push JSON string，服务线程 pop 并广播到所有已 hello 的 WS 会话）
```

### 主线程每帧 `pollRemoteBridge(app: App)`（仅 `remoteServer.isRunning()` 时工作）

1. 从 `inbox` 批量取出（每帧设上限如 50 条防卡顿）并处理：
   - `ai.prompt`：调用桌面同一发送入口（把 `app.aiPanel.onSend` 的逻辑整理为可调用的 `proc sendAiPromptToThread(app: App, text: string)` 供 `onSend` 与手机共用，复用上下文 chips 与 `app.aiThread.sendMessage`）。非空 text 才发。
   - `ai.stop`：`if app.aiPanel.onStop != nil: app.aiPanel.onStop()`。
   - `files.list`：调用现有 `app.buildQuickOpenFiles()` 获取路径列表，过滤非法路径并按 `query` 小写包含过滤（限制返回最多 200 条），把 `files.list` JSON 放入 `outbox`（含 `reqId`）。
   - `file.open`：先校验 `path` 在允许范围内（与 `buildQuickOpenFiles` 列表匹配或位于工作区目录内且 `fileExists` 且非目录），然后 `app.openBuffer(path)`（桌面同步切到该文件），再读取内容生成 `file.content` JSON 入 `outbox`。
   - `status.get`：生成并广播或定向状态 JSON。
2. **AI 流式事件挂钩**：在 `app.nim` 主循环 `case resp.kind` 的现有分支中（保持原有桌面逻辑不动，追加一行转发调用）：
   - `amkResponseChunk` → 追加广播 `ai.chunk`（为省包量与主线程开销，可在 `pollRemoteBridge` 每帧把本帧多个 chunk 合并为一条 `ai.chunk` 再入 `outbox`，WS 帧合并后 60fps 下发非常流畅且减少小包）。
   - `amkThinking` → 可选广播 `ai.thinking`（或并入缓冲合并）。
   - `amkResponseDone`、`amkCancel` → 广播 `ai.done`。
   - `amkError`、`amkTurnError` → 广播 `ai.error` 后再广播 `ai.done`。
   - 另外桌面发送用户消息时在 `aiPanel.onSend` 中广播 `ai.user`（注意手机自己发的 prompt 也走 `aiPanel.onSend` 统一入口，只广播这一次）。

---

## 安全与边界

- 服务默认关闭，仅由用户点击弹窗 `Start` 或运行 `remote.toggle` 启动；应用退出 `app.cleanup` 关闭所有 WS 会话并停止服务线程。
- HTTP `/`、`/client.js` 和 WS 升级路径 `/ws` **全部校验同一个会话随机 token**（手机页面 URL 为 `/?token=...`，HTML 页面由服务端把 token 注入到 Nim bundle 读取的位置——例如渲染一个 `window.__DRIFT_TOKEN`? **不**，为避免手写 JS 字符串，改由**服务端在 HTML `<script>` 标签引用 bundle 时附带 query** `<script src="/client.js?token=..."></script>`，客户端 Nim 代码通过 `window.location.href` 用 `std/uri` 解析出 `token`，bundle 自身是完全静态的文本！）。
  - 同理客户端连接 WS 的 URL 由 Nim 客户端用 `window.location.host` + 解析出的 `token` 拼成 `ws://<host>/ws?token=...`，支持非默认端口和局域网 IP 变化。
  - HTML 里只有 `<script src="/client.js?token=..."></script>` 资源引用标签，没有任何内联 JS 代码。
- `file.open` 严格限制在 `app.buildQuickOpenFiles()` 可枚举的文件或工作区根目录内已存在的普通文件，拒绝目录遍历（规范化路径后用工作区根前缀或文件白名单校验），防止手机端读取任意系统敏感文件（如 `~/.ssh`）。文件大小与内容长度上限保护。
- token 只出现在局域网 URL 和 WS 握手 query 中，提示用户只在可信 Wi-Fi 使用；明文 `ws://` 不在不可信公网直接暴露。

---

## 构建与内嵌产物策略

现状 Drift 开发构建使用 `config.nims` + `nimble.paths`（`--noNimblePath`），CI/nimble 打包另有流程，不能依赖每次 `nim c` 前自动跑外部脚本。因此推荐：

1. 客户端源码放 `src/remote_client/*.nim`。
2. 提供一个脚本 `scripts/build_remote_client.sh`（或 `drift.nimble` 的 `task buildRemoteClient`），调用：
   `nim js -d:release --hints:off -o:resources/remote/client.js src/remote_client/main.nim`
   （`nim js` 后端不使用 `--mm:arc/orc` 这类 C 后端选项，避免无效 flag。）
3. **生成的 `resources/remote/client.js` 纳入 git 提交**（代码里在文件头注释和 note 中标注"此文件由 `scripts/build_remote_client.sh` 从 `src/remote_client/` 生成，修改手机 UI 后需重新生成"）。
4. 服务端代码用 `const RemoteClientJs = staticRead("../../resources/remote/client.js")`（路径相对声明所在 `.nim` 文件）编译期内嵌到二进制中；普通开发 `nim c`、打包 `.app`/Windows/Linux 发布都直接内嵌单文件，不会漏拷静态文件。
5. CI 可选加一步检查：`scripts/build_remote_client.sh` 后 `git diff --exit-code resources/remote/client.js`，防止改 `.nim` 忘重编译导致仓库内 bundle 过期。

---

## 代码文件规划

| 文件 | 动作 | 内容 |
|---|---|---|
| `src/utils/ws_frames.nim` | 新增（纯逻辑无 socket 依赖） | SHA1/base64 握手 accept key、`encodeServerFrame(opcode, payload)`、`decodeClientFrame` 增量/缓冲解析器（可单测） |
| `src/services/remote_server.nim` | 重构 | 改为 chronos `StreamServer` 同端口 HTTP + `/ws` WebSocket；会话表与 `clientId` 去重计数；`inbox`/`outbox` 桥接队列与 WS 读写协程 |
| `src/remote_shared/ui_tokens.nim` | 新增（纯 Nim 双目标共享） | 颜色 CSS 变量映射、间距/圆角/字号/字体栈常量、`statusDotToken`/气泡颜色角色映射函数、内嵌 codicon SVG path 常量；服务端与手机客户端 `import` 同一文件 |
| `src/remote_client/*.nim` | 新增（Nim JS 后端） | 手机三 Tab UI（`dom` 构建）、WebSocket 连接与退避重连（`jsffi` 声明 `WebSocket`/`localStorage`/`setTimeout`）、JSON 消息处理与聊天/代码 DOM 更新 |
| `scripts/build_remote_client.sh` | 新增 | `nim js` 编译脚本，输出 `resources/remote/client.js` |
| `resources/remote/client.js` | 生成并提交 | 内嵌进二进制的静态 bundle |
| `src/app/app_remote.nim` | 扩展 | `pollRemoteBridge`、状态快照、`files.list`/`file.open` 处理、与 `aiPanel.onSend`/`onStop` 对接 |
| `src/app/app.nim` | 小改 | 主循环调用 `pollRemoteBridge`；AI 轮询各响应分支追加转发钩子；初始化客户端静态资源常量引用 |
| `src/ui/remote_dialog.nim` | 小改（按需） | 弹窗文案补充 WebSocket 实时通道状态；`updateState` 的设备数来源已切到真实 WS 计数，显示无需大改 |
| `tests/test_ws_frames.nim` | 新增 | 纯协议单测：RFC 握手向量、掩码/非掩码拒绝、长度编码、超限保护、close/ping/pong 帧 |
| `tests/test_remote_style.nim` | 新增 | 风格一致性单测：共享 token 映射到合法 `ThemeColor` 且 CSS 变量名映射唯一；深/浅两套主题下 `:root` CSS 变量值与 `currentTheme` 一致；`theme` 广播字典与桌面主题一致 |
| `tests/test_remote_server.nim` | 更新扩展 | HTTP 页面与 bundle 200/403；真实 WebSocket 客户端握手 + 发 `hello`/`ping`/`files.list` 收到 JSON 响应；两个客户端连接/断开后 `connectedClients` 按 `clientId` 为 1→2→1，同 `clientId` 重连仍为 1 |

---

## 实施步骤

1. **M1：协议与传输层**
   - 实现 `ws_frames.nim` 与纯函数测试（握手 RFC 向量、掩码与扩展长度解析、非法帧拒绝）。
   - 重构 `remote_server.nim` 为 chronos `StreamServer`：HTTP `/`（HTML 壳）与 `/client.js` 正常服务、`/ws` 升级与帧收发协程、会话生命周期清理与 `clientId` 去重计数、线程安全 `inbox`/`outbox` 队列。
2. **M2：桥接与主线程接入**
   - 在 `app_remote.nim` 实现 `pollRemoteBridge`，对接 `ai.prompt`/`ai.stop`/`files.list`/`file.open`/`status.get`。
   - 在 `app.nim` 接入主循环轮询与 AI chunk/done/error 事件广播；统一 `aiPanel.onSend` 广播 `ai.user`。
3. **M3：Nim 手机客户端**
   - 用 `dom` + `jsffi` 写三 Tab UI 与 WebSocket 状态机，`nim js` 编译通过并生成 `resources/remote/client.js`。
   - 更新 `test_remote_server.nim`（测试里可用最小 WS 客户端握手/帧函数连真实服务验证 `hello` 去重和 `ping`/`pong`/`files.list` 响应）。全量跑相关桌面测试（`test_statusbar`、`test_app_interaction`、`test_outline_panel`）与 `nim check`/`nim c`。
4. **M4：实机验收**
   - 重启 Drift，打开 `Remote Access` 弹窗启动服务。
   - 桌面端和手机端同时观察 `Devices connected`：一台手机连接应稳定为 `1`，手机切后台再回来自动重连仍保持正确，关闭手机页面后迅速归 `0`。
   - 手机上发一条 AI prompt：手机端实时看到 user 气泡、`ai.chunk` 流式增长与 `ai.done` 完成态，桌面 AI 面板同步显示同一段对话；文件 Tab 能搜索、打开代码文件查看内容。

## 已确认与待确认事项

- **已确认方向**：chronos WebSocket；手机专用 HTML 界面；界面与客户端逻辑用 Nim 代码编写（`nim js` 编译），不写任何手写 JS。
- **默认采用的取舍（如有异议实现前可调整）**：
  - "不要 JS 代码"落实为**仓库无手写 JS、界面逻辑纯 Nim**，浏览器内运行的是 `nim js` 编译产物（浏览器 WebSocket 客户端在技术上无法零 JS 执行）。
  - 生成的 `client.js` 提交到 `resources/remote/` 并内嵌二进制，保证日常 `nim c` / `nimble build` 单步完成；改手机 UI 时重跑生成脚本。
  - 文件查看首版为只读纯文本（含行号与截断保护），不在手机上做完整代码编辑器；核心交互放在 AI 对话与文件查阅。

---

## Agent 响应渲染与权限审批（补充实现）

- **Markdown 渲染**：`src/remote_client/md_render.nim` 用纯 Nim DOM 构造（`textContent` 赋值，不用 `innerHTML`）解析代码块（等宽 + 横向滚动 + 语言标签）、标题、粗体/斜体/行内代码、HTTP(S) 链接、无序/有序/任务列表、引用、分隔线与 GFM 表格。流式 `ai.chunk` 重绘当前 assistant 气泡。
- **思考过程**：`amkThinking` 同时转发为 `ai.thought`，手机端渲染为 `<details>` 思考卡片，回合结束 `ai.done` 后自动折叠；重连快照按 `role: "thinking"` 还原历史思考块。
- **工具调用与计划**：`ai_thread` 解析标准 ACP `tool_call`、`tool_call_update`（并兼容旧 `tool_call_start`/`tool_call_progress`）与 `plan` 通知，映射为 `amkToolCall` / `amkPlan`。手机端按 `toolCallId` 原地更新工具卡片状态与输出，并在工具卡片后另起新的文本气泡，保持时间顺序；计划渲染为勾选状态卡片。
- **权限审批**：`AIThread` 增加独立 `permChan`（SPS 回复队列，避免抢占 `reqChan`）与 `cancelFlag`。开启手机远程服务时 `setRemoteApproval(true)`，`session/request_permission` 通过 `amkPermissionRequest` 同时推送手机卡片（`ai.permission`，含命令 `rawInput`、路径、location、diff 预览的 `detail` 字段）并弹出桌面 `ModelSelectDialog` 权限弹窗（详情区 + 选项列表，Esc/点外部即回 `cancelled`）。手机点击选项发 `permission.reply` 回桌面，经 `replyPermission` 传回 AI 线程回复 agent 的 JSON-RPC；任一端处理后其他端弹窗/按钮自动关闭（`ai.permissionDone`）。超时（90 秒）或无人应答回退默认策略（非执行自动允许、执行用真实 reject optionId 拒绝或返回 `cancelled` outcome），不硬编码 `"optionId": "deny"`，也不发 `amkError` 误销毁 AI 线程。
- **ACP v1 协议补齐**：`initialize` 发送 `clientCapabilities.fs`（read/write）与 `clientCapabilities.terminal: true`；图片能力读取标准 `agentCapabilities`（兼容旧 `capabilities`）；`fs/read_text_file` 返回规范 `content` 字段并支持 1-based `line`/`limit`（10MB 读取上限）；实现 `terminal/create|output|wait_for_exit|kill|release`（合并 stdout/stderr、无 stdin 时立即关 stdin 送 EOF、UTF-8 边界从头部截断 `outputByteLimit`、`session/cancel` 与关闭线程时清理终端）；支持会话模式 `modes`/`session/set_mode`/`current_mode_update`（桌面 Agent 菜单 Mode 项、手机 Agent sheet 模式区）；支持 `available_commands_update`（手机输入框 `/` 触发 agent 原生命令补全，非预置假命令）与 `usage_update`（手机输入框上方显示上下文 token/费用标签）。
- **会话同步**：桌面新建会话/清空聊天时广播 `ai.cleared`，已连接手机同步清空界面。
