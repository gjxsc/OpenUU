# COMPATQA · 兼容性、原功能与 Liquid Glass 验收

- 任务：`COMPATQA`（`depends_on`: `GOLDEN`, `WIRE`, `GRANT`, `CHANNEL`, `ENTRY`, `MACUI`, `BUILD`, `ENV`）
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 候选标识：`feat/agent-monitor-v0.6` 未提交工作树（基于固定基线，无二开提交）；最新 **r5** 本地 ad-hoc arm64 App 已构建、安装并打包为 DMG/ZIP，无正式签名分发候选包
- 环境：macOS 27.3（26C62）arm64，Rust 1.96.0；Swift 6.4.4 仅 Command Line Tools，但以 CLT SDK 26.5 覆盖完成 arm64 App 构建；已有一台用户提供的真实远端 Mac（旧 r4 Host，Iroh 直连）用于 Coding 手动批准现场观察；仍缺两端 r5 的 `mac_pair`、`wan`、`old_client`、完整 Xcode 归档/universal、正式签名与完整真实视觉验收环境
- 验收结论：**离线协议/菜单/面板逻辑回归、r5 定向 FFI/回环测试与 13 组入口/运行态测试、r5 本地 arm64 App 构建/安装、UI harness、r4 固定 620×680/去蓝色焦点框历史 7 张截图与 13 项点击断言，以及旧 Host 人工批准 Coding 订阅的真实远控现场观察（仅部分覆盖）`PASS`；UI01–UI06、GLASS01–GLASS04、NET01–NET06、REG01–REG05 的完整真实双机/原生/视觉验收仍全部 `UNVERIFIED`**。两端 r5 自动批准、未测应用/窗口中的 global monitor、深色/壁纸/多屏可读性、辅助功能、旧端互操作与原远控/剪贴板/文件完整回归均未声称通过。
- 当前 r5 测试事实：`agent_channel_ffi` **20 passed / 0 failed**（新增 4 个 coding grant 集成测试）、`openuu-core --lib agent` **21 passed / 0 failed**；独立 Swift 入口/运行时测试 **13 组**全部通过（新增 `coding mode policy`）；面板 UI harness 通过；`run_golden.sh` 退出 0（`compat_golden` 7、`protocol::tests` 5、菜单/Dock/链接/注入键）。r4 历史全量去重 `345 passed / 4 ignored`（lib 199 + FFI 16 + golden 7 + 新包 123）仅作历史全量基线，r5 未重跑全部附带包。完整 r5 arm64 App 已编译链接并从 `/Applications/OpenUU.app` 本地运行，但不替代未测场景、完整视觉/GUI 或两端 r5 自动批准验收。
- 脱敏声明：黄金样例与全部夹具均为合成数据；未读取真实会话、剪贴板、凭据或私钥。

## 1. 已执行离线验证（PASS）

基线提交 `7826422d14865a272b969886cd465189e5b8aa1e`；候选为未提交工作树；均在 macOS 27.3 arm64 + Rust 1.96.0 执行。

| 任务 | 命令 | 预期 | 实际 | 日志 |
| --- | --- | --- | --- | --- |
| GOLDEN / WIRE | `bash tests/compat/run_golden.sh` | 黄金协议字节、旧解析器、菜单元数据、链接展示、注入键标志全部通过 | 退出码 0；`compat_golden` `7 passed`、`protocol::tests` `5 passed`、`MenuBarAndDockTests: all assertions passed!`、`SessionLink` 通过、`PASS InjectedKeyFlagsTests` | `reports/agent-monitor/tests/run_golden.log` |
| GOLDEN / WIRE | `cargo test -p openuu-core --test compat_golden --offline --locked` | 原 Hello/HelloAck/TextCommit/Clipboard/Ping/视频音频字节固定；新增 Agent 启用 Hello/HelloAck/field 80 固定；旧解析器忽略未知字段 | `7 passed; 0 failed` | `reports/agent-monitor/tests/compat_golden.log` |
| WIRE | `cargo test -p openuu-core --lib agent_wire --offline --locked` | 能力协商、字段/长度/枚举/订阅字符集与特性位门控 | `8 passed; 0 failed` | `reports/agent-monitor/tests/agent_wire.log` |
| WIRE / CHANNEL | `cargo test -p openuu-core --lib protocol::tests --offline --locked` | 原协议编解码；field 80 原始 64 KiB 上限、严格 wire type、重复字段拒绝与 group walker 边界 | `5 passed; 0 failed` | `reports/agent-monitor/tests/protocol_tests.log` |
| WIRE / GRANT / CHANNEL | `cargo test -p openuu-core --lib agent_transport::tests --offline --locked` | 真实 `GrantEngine` 授权（scope/过期/撤销）、握手顺序/身份与 `host_generation` 绑定、待审批请求绑定、失败 envelope 校验不消耗出站 sequence | `4 passed; 0 failed` | `reports/agent-monitor/tests/agent_transport_tests.log` |
| WIRE / GRANT | `cargo test -p openuu-core --lib agent_auth::tests --offline --locked` | 授权原因码/线编码有界、持久化撤销跨重开保持 | `2 passed; 0 failed` | `reports/agent-monitor/tests/agent_auth_tests.log` |
| r5 CHANNEL / GRANT 定向 | `cargo test --offline -p openuu-core --test agent_channel_ffi`（授权回环环境）与 `cargo test --offline -p openuu-core --lib agent` | r5 Coding 自动授权仅对匹配 HostInbound Viewer 的同设备 coding 订阅生效；无 Viewer/身份不匹配/非 coding/出站 Client 返回 `-6` 且保留 pending/人工批准；原 Viewer 与 Agent 生命周期隔离无回归 | `agent_channel_ffi` **20 passed / 0 failed**（新增 4 个 coding grant 测试）；`--lib agent` **21 passed / 0 failed** | `reports/agent-monitor/tests/agent_channel_ffi.log`、`openuu-core-agent-lib.log` |
| r4 历史核心全量 | `cargo test -p openuu-core --offline --locked` | 原 openuu-core 回归 + Agent 会话/传输/FFI/真实授权门禁/发送前重核权/撤销隔离与重连重放/溢出隔离/顺序测试 | 历史 lib `199 passed, 4 ignored`；`agent_channel_ffi` `16 passed`；`compat_golden` `7 passed`；其他新包 `123 passed` | `reports/agent-monitor/tests/openuu-core-full.log`、`*.r4.log`；不混算 r5 定向计数 |
| ENTRY / MACUI | 入口/运行时测试集（r5 13 组，含 `coding mode policy`） | 入口偏好、菜单路由、徽标、布局、分组/搜索/来源、成本策略、通知核权、delta/过期、状态保持/锁屏、waiting runtime/启动门、runtime payload/action mapping、Coding 模式策略与源码接线、Liquid Glass 源码、global outside-click policy/source、圆角 clipping、固定宿主布局与指针/键盘模态 | 13 组断言全部通过；`coding mode policy` 覆盖订阅 ID/请求构造/5 类拒绝/错误/phase/pending `coding_mode`/源码接线；仅逻辑断言，不代表两端 r5 自动批准 | `reports/agent-monitor/tests/macos-agent-monitor-entry-tests.log` |
| r5 BUILD / 安装 / 打包 | 清空 `apps/macos/.build` 后执行 `MACOS_ARCH=arm64 SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r5-build-clang-cache bash scripts/build-macos.sh`；安装至 `/Applications/OpenUU.app`；只读挂载 r5 DMG 与解包 ZIP 核验 | 干净全量构建 r5 Rust release staticlib + Swift release App；thin arm64；ad-hoc 签名有效；DMG/ZIP 含同一 App | 构建退出码 0、`Build complete! (48.99秒)`；`build/OpenUU.app` 与已安装版二进制 SHA-256 均为 `337de6f0f111d7ecbbd8e3be30f4d8e0646f9fee9827b6aa80222246fb5f195c`，`codesign --verify --deep --strict` 通过，`nm -gU` 含 `_openuu_agent_approve_coding_grant`；r5 DMG（18M，SHA-256 `cc8a576e4c1a7e01817eaa6ae28a6514b6017544a22759764e3acafc0e019119`，CRC VALID）与 ZIP（17M，SHA-256 `c3807696e24fe5f16fd3538ea93ce7b62fd2f06f9168631f458254764603e951`）均含同一 App | `macos-app-build.log`、`macos-app-install.log`、`macos-app-verification.log`、`macos-dmg-r5-verify.log`、`macos-zip-r5-verify.log`、`build/dist/SHA256SUMS.r5` |
| MACUI / UI harness | `bash tests/agent_monitor_ui/run.sh`（`PanelUIHarness.swift`） | 焦点模态断言通过；初始、设置、来源详情与禁用确认时 `NSPanel` 与 hosting view 均固定 620×680 | 输出 `focus modality: all assertions passed`、四场景 `frame=(0.0, 0.0, 620.0, 680.0)` 与 `content=(0.0, 0.0, 620.0, 680.0)`、`AgentMonitorPanelUIHarness: all assertions passed`；仅为离屏/进程内布局断言 | `reports/agent-monitor/tests/macos-agent-monitor-panel-ui-harness.log` |
| ENTRY / MACUI r5 Coding 真实现场 | 本机 r5 通过 OpenUU 原生远控连接用户提供的远端 Mac（Iroh 直连）；点击设备卡“Coding 模式”；旧 r4 Host 20 秒超时后由用户在远端手动批准订阅 | 真实远控连接成功时设备卡出现 Coding 入口；点击后等待 Host 授权，失败可重试；人工批准后变绿色“Coding 监控中”，面板提示“Host 已批准订阅…”，原远控保持在线 | 观察通过：等待/超时错误“等待远端 Host 授权超时：请确认对端已更新版本且已启用 Agent 监控。”与“重试 Coding 模式”可见；用户手动批准后按钮变“Coding 监控中”，面板显示“Host 已批准订阅：观察端授权已写入本机授权库。”，设备卡仍显示“操控中 · Iroh 直连 · 231ms”。**未验证两端 r5 自动批准** | `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、`2026-12-24-r5-coding-waiting-host.png`、`2026-12-24-r5-coding-active-manual-approval.png` |
| ENTRY / MACUI r4 历史固定尺寸、去焦点框与真实点击 | 在已安装 r4 App 上执行 16 次真实点击并核对 13 项断言、窗口边界与 front app；检查 7 张截图；检查 local/global monitor 策略（r5 面板样式/布局未改，r4 为历史 UI 基线） | `AgentMonitorInputModality` 仅在键盘导航时显示焦点环；`hosting.sizingOptions = []`、`hosting.frame = 620×680`、`autoresizingMask = [.width, .height]` 防止设置层拉长面板；保留 r3 26pt continuous 圆角裁切/global outside-click monitor 及 r2 fresh-pref 默认监控/显式 false 原生菜单回落/in-family 激活 | 13 项断言通过：干净启动、设置、开关开/关、完成、禁用确认/取消、来源详情开/关全程保持 620×680 且控件可点击；按钮点击后的截图无蓝色焦点框；面板内点击保持，点击已前台 ChatGPT 外部（300,600）后面板关闭且 front 仍 ChatGPT，状态项（1237,13）重新打开时 ChatGPT 保持前台、再点关闭。仅记录该单机浅色序列，不外推未测应用/窗口/多屏或两端 r5 自动批准；r3 及更早产物仅作历史 | `reports/compatibility/glass/r4-ui-acceptance-evidence.txt`、`2026-12-24-r4-*.png` |
| ENTRY / MACUI 静态边界 | `git diff --name-only 7826422d14865a272b969886cd465189e5b8aa1e` 与源码审阅 | 不修改 `SidebarTab`、原工作区导航、Viewer、剪贴板、文件传输、更新或 Dock 策略；关闭态返回原菜单；用户要求的 Coding 入口仅允许作 `WorkspaceMainView` 设备卡最小接线例外 | `SidebarTab`/导航无改；`WorkspaceMainView` 仅在 `ManagedDeviceCardView` 已连接操作区第二行增加 Coding 模式入口并传 `AgentMonitorEntryController.shared`，未新增页面或第二状态图标（见 `docs/ai/agent-monitor-boundary.md` §12）；`MenuBarAndDockCoordinator` 关闭时恢复原 `item.menu`/点击；`AgentMonitorEntryController` 用 `waitingForRuntime`，`AgentMonitorRuntimeCoordinator` 调真实 FFI，`OpenUUAppDelegate` 传入 `state.hostBridge`；`SystemGlassBackground.swift` 在 macOS 26+ 使用真实 `glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 26))`，旧系统/降低透明度回退 `NSVisualEffectView(.behindWindow)` | 本报告、`docs/ai/agent-monitor-boundary.md` §12、`reports/compatibility/glass/README.md` |

补充说明：

- 上一轮独立审查修复后，`validate_agent_monitor_outbound` / `agent_monitor_receive_allowed` 增加按协商特性位限制 Snapshot/Delta/Ack/Revoke，并由 `agent_wire` 与 `transport` 单测覆盖。
- WebRTC 控制 DataChannel 明确丢弃 `AgentMonitor` 负载，不进入 viewer `control_rx`；`webrtc_control_path_never_forwards_agent_monitor_frames` 与 loopback str0m 测试通过（见 `openuu-core-full.log`），但真实浏览器/WebRTC 远控回归未执行。
- 修复了审查发现的 `no_trust` Iroh 重试路径基线差异：非 Agent 重试恢复基线 `no_trust=false`，仅 Agent-only 会话使用 `no_trust=true`；完整核心回归通过。
- 新增回归覆盖：runtime destroy 等待在途 observer frame/status 回调；disconnect 状态先于 reconnect connected 状态串行；600 帧发送保持 FIFO 且 outbox 有界（1024）；空 target/非法 UTF-8 不破坏原 viewer 会话；状态回调重入与原子状态快照；Agent 入站有界队列（容量 1024）溢出仅关闭 Agent 流；field 80 严格 wire type/重复字段与 group walker；失败 envelope 不消耗 sequence。
- 真实授权接线回归：`openuu-core` 已通过 `AgentGrantStore` 接入真实持久化与 `GrantEngine` 门禁（Host 批准/拒绝/撤销、Observer 收授/收撤、outbox 单 writer 发送前对整帧重核权（含 scope/过期/修订）与入站提交 sequence 前核权、手工程序化绕过拒绝、`openuu_agent_revoke_grant` 仅关闭匹配的当前 Agent 会话不中断 Viewer，撤销非活动授权不影响其他活动会话）；新增 `openuu_agent_accept_hello`、`openuu_agent_request_subscription`、`openuu_agent_pending_subscription_json`，覆盖 `HelloAck` 入队后提交、撤销重放失败返回与幂等重试、raw `send_frame` 不能绕过一次性 HelloAck/已接受授权或撤销、重复入站 HelloAck 拒绝与 pending JSON 去 nonce。未授权发送返回 `-6`、过期/非法 scope/旧 revision 拒绝、手工伪造接受授权或撤销拒绝、拒绝后可重新请求批准均有本机回环/SQLite 回归；任意一端本地持久化 revoked 在 accepted `HelloAck` 后自动重放 `SubscriptionRevoke`（`offline_observer_revoke_reconciles_after_reconnect` 证明 Observer 离线撤销重连后 Host 由 active rev1 对账为 revoked rev2 并断开；Host 撤销回归断言重连自动重放撤销并断开、跨重启仍 revoked rev2）。该授权通路离线/本机回环回归与生产 Swift 入口/运行时编译链接已 `PASS`，但真实设备身份、真实双机/旧端/中继，以及 `PeerSession.peer_device_id` 在 Iroh/PIN 等所有底层路径的密码学来源仍 `UNVERIFIED`；`DIRECTONLY` 产品开关保持 `BLOCKED`。
- 残余约束：`host_generation` 当前候选固定为 1（`AtomicU32::new(1)`），未实现持久化轮换；错误 `host_generation` 不转发 Hello 的测试只证明绑定校验路径，不能声称真实代次轮换通过。`AgentGrantStore` 单运行时缓存授权，同一配置目录多运行时共享的跨实例刷新未实现，属于残余约束/风险。
- 最新 r5 arm64 macOS App 已在清空 `apps/macos/.build` 后通过 CLT SDK 26.5 成功全量编译、链接、安装并生成 r5 DMG/ZIP；`AgentMonitorEntryController` 用 `waitingForRuntime`，运行时协调器调用真实 `openuu_agent_*` 高层 FFI，完整 App 不依赖示例数据。r5 在已连接设备卡第二行新增 Coding 模式入口，按用户明确要求仅对 `WorkspaceMainView` 作设备卡最小接线；Host 端新 `openuu_agent_approve_coding_grant` 只在同设备 HostInbound Viewer 与 coding pending 匹配时复用真实 `GrantEngine` 自动批准，否则保留人工批准。r5 继承 r4 的指针/键盘模态去蓝色焦点框、`hosting.sizingOptions = []` 固定 620×680、r3 26pt continuous 双圆角裁切/global outside-click monitor 及 r2 fresh install 默认监控/显式 false 原生菜单回落/in-family 激活行为；r4 的 13 项真实点击断言、7 张截图仅作历史 UI 基线，r5 重新通过 UI harness 与 13 组独立 Swift 断言。真实远控现场：本机 r5 连接远端旧 r4 Host，旧 Host 将 coding 订阅留在 pending，20 秒超时后用户手动批准，设备卡变“Coding 监控中”、面板显示“Host 已批准订阅…”、原远控仍在线；该证据只证明旧 Host 人工批准路径，不证明两端 r5 自动批准。仍未实现生产提供方采集流水线和 Swift/Rust Snapshot/Delta 任务投影线格式编解码，面板仅显示 runtime/授权/连接并提示投影缺口，不显示真实任务；完整 Xcode 归档/universal、深色/多屏/辅助功能与旧端互操作仍未通过。

## 2. 场景验收矩阵（真实资源项全部 UNVERIFIED）

权威定义见 `docs/ai/scenarios/mac-entry-glass.md`、`network-compat.md`、`regression.md`。离线证据不替代真机/视觉/旧端验收。

| 场景 | 标题 | 状态 | 离线证据 | 缺失资源 |
| --- | --- | --- | --- | --- |
| UI01 | 关闭功能时与固定上游一致 | `UNVERIFIED` | 菜单路由/偏好单测通过；r5 保留 fresh install 默认启用、显式保存 false 恢复上游菜单；未运行官方旧端 GUI 对照 | `old_client`, 真实 GUI 对照 |
| UI02 | 启用后左键展开/收起原图标锚定面板 | `UNVERIFIED（完整验收） / PASS（本机已测序列）` | 路由/布局单测、UI harness 与 r4 历史 13 项真实点击断言覆盖状态项打开/再次关闭、面板内保持与外部点击收起；r4 实测面板全程 620×680，设置/确认/来源详情控件可点击且无蓝色焦点框，r5 面板样式/布局未改且 UI harness 复跑通过。未覆盖其他应用、多屏锚定、右键或异常事件序列 | 未测应用/多屏/完整 GUI 对照 |
| UI03 | 面板全部区域与原 OpenUU 工作区回归 | `UNVERIFIED` | 静态检查确认 `SidebarTab`/导航未改；`WorkspaceMainView` 仅在设备卡第二行增加用户要求的 Coding 模式入口（见 `docs/ai/agent-monitor-boundary.md` §12）；r4 本机面板在 ChatGPT 前台时保持 620×680 并可覆盖其上、通过外部点击收起；未运行完整工作区交互与两端 r5 回归 | 真实窗口/双机验收, 两端 r5 `mac_pair` |
| UI04 | 徽标、未读、通知点击与重新核权 | `UNVERIFIED` | 徽标计数/通知核权逻辑单测通过；未运行系统通知与真实 GUI | 真实通知/GUI 验收, `mac_pair` |
| UI05 | 收起、关窗、远控与切换 Host 独立生命周期 | `UNVERIFIED` | 假原会话槽位隔离与关闭 monitor 不驱逐 viewer 的回环测试通过；非真实远控窗口 | 真实远控验收, `mac_pair` |
| UI06 | 启用后右键保留上游全部命令 | `UNVERIFIED` | `resolveStatusItemClick` 单测验证右键走 `.originalMenu`；未运行真实 NSMenu 或旧端对照 | `old_client`, 真实 NSMenu 验收 |
| GLASS01 | 真实 Liquid Glass / 系统玻璃与亮暗复杂背景可读性 | `UNVERIFIED（完整验收） / PASS（本机浅色与圆角部分）` | macOS 26+ 使用真实 `glassEffect(.regular.interactive())`、26pt continuous 圆角；根视图与 `NSHostingView` layer 双层裁剪；r4 7 张浅色外观截图确认圆角外无矩形 backing 且点击后无蓝色焦点框，13 项断言记录面板保持 620×680、正确开合与外部点击收起；r5 面板样式/布局未改且 UI harness 复跑通过；历史 r3 角部近景及 r1 浅色近景/独立探针保留折射与玻璃高光记录；深色/高细节壁纸、多屏与辅助功能未实测 | `reports/compatibility/glass/README.md`、r4 历史 7 张 PNG + `r4-ui-acceptance-evidence.txt`、r5 UI harness 日志；r5 Coding 现场截图在 `reports/agent-monitor/coding-mode/`；仍需深色/壁纸/多屏真实视觉验收 |
| GLASS02 | 多屏、刘海、缩放、自动隐藏、Spaces 与全屏 | `UNVERIFIED` | 面板布局数学单测覆盖屏幕矩形逻辑；无真实多屏/刘海/Spaces 显示验收 | 真实多屏/Spaces 环境 |
| GLASS03 | 降低透明度、增强对比度、减少动态效果、键盘与 VoiceOver | `UNVERIFIED` | 源码读取相应系统环境并切换 Liquid Glass / `NSVisualEffectView` / 卡片与边框对比度；独立模型与源码断言通过；未在真实辅助功能开关/VoiceOver 下截屏实测 | 真实辅助功能/VoiceOver 验收 |
| GLASS04 | 输入法、子交互、状态保留与锁屏保护 | `UNVERIFIED` | 状态保持/锁屏遮蔽逻辑单测通过；未运行真实输入法与锁屏 | 真实输入法/锁屏验收 |
| NET01 | 局域网发现、设备码、端口与手动地址 | `UNVERIFIED` | 原 openuu-core 局域网/发现回归通过；未双机对照官方旧端 | `mac_pair`, `wan`, `old_client` |
| NET02 | 默认模式经 OpenUU 中继同步 | `UNVERIFIED` | `FakeNetwork` 仅证明 `follow_openuu` 可经中继语义；无真实中继计量 | `mac_pair`, `wan` |
| NET03 | 公网直连、WebRTC 升级、回退与切网 | `UNVERIFIED` | 原 WebRTC/传输回环测试通过；未双机切网/真实路径证据 | `mac_pair`, `wan`, `old_client` |
| NET04 | 上游网络设置语义保持 | `UNVERIFIED` | 原 openuu-core 设置相关单测通过；未 GUI/双机验证 | `mac_pair`, `wan`, `old_client` |
| NET05 | 原远控、剪贴板、文件与监控并发及独立开关 | `UNVERIFIED` | 单 runtime viewer+agent 会话隔离回环测试通过；r5 现场观察到原生远控连接期间点击 Coding、人工批准后原远控仍在线，但未验证真实剪贴板/文件/输入回归与独立开关矩阵 | 两端 r5 `mac_pair`, `wan` |
| NET06 | 新版与官方旧端双向互操作 | `UNVERIFIED` | 旧解析器模拟与 golden 字段 80 忽略通过；未使用未修改 v0.12.5 二进制 | `mac_pair`, `old_client` |
| REG01 | 远程查看与输入回归 | `UNVERIFIED` | 原 Viewer/输入代码未改；原核心/注入键标志测试通过；现场观察到一次真实远控连接与 Coding 共存，但无完整真实远控画面/输入回归验收 | `mac_pair`, `wan` |
| REG02 | 剪贴板格式、广播、回环与隐私回归 | `UNVERIFIED` | 原剪贴板黄金字节与协议单测通过；无真实剪贴板广播/回环 | `mac_pair` |
| REG03 | 其他上游实际功能回归 | `UNVERIFIED` | 原核心单元测试通过；无真实文件/通知/音频/诊断 GUI 双机回归 | `mac_pair` |
| REG04 | 身份、配对、设置、登录启动与更新 | `UNVERIFIED` | 身份默认值与更新端点黄金断言通过；未做真实配对/更新/GUI 验收 | `mac_pair`, `old_client` |
| REG05 | 性能、资源与权限增量 | `UNVERIFIED` | 未测真实 CPU/内存/延迟/权限增量 | `mac_pair` |

## 3. 合并判定

按 `COMPATQA` 验收标准，任何原功能回归或不可读 Liquid Glass 均阻止合并；当前已具备 r5 本地 arm64 App/DMG/ZIP、离线逻辑/黄金回归、生产 FFI 接线、r5 UI harness 与 13 组 Swift 逻辑断言、r4 历史固定 620×680/去蓝色焦点框截图与 13 项单机点击断言，以及旧 Host 人工批准 Coding 订阅的真实远控现场观察；但仍缺少两端 r5 自动批准、远程安装/升级、旧端、未测应用/多屏交互、深色/高细节壁纸/多屏视觉/辅助功能及完整任务投影链路，因此本任务不能标记 `PASS`，只能保持 `UNVERIFIED`。深色/多屏 Liquid Glass 观感、完整真实远控/剪贴板/文件/设置/更新、旧端互操作、正式 Xcode archive/universal 与签名发布须在具备资源后逐项补证。
