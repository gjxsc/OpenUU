# Agent Monitor 实现与证据汇总

- 任务范围：`WIRE`、`GRANT`、`CHANNEL`、`HARNESS`、`STATE`、`SYNC`、`CODEX`、`ORCA`、`CLAUDE`、`AGY`、`HOOK`、`ENTRY`、`MACUI`、`SLICE`、`DIRECTONLY`
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`，基线树 `cbbf85537fff5a5b1607ee376ea8b24cce20801e`
- 候选提交：**r8 为当前本地候选**（2026-12-24），位于分支 `feat/agent-monitor-v0.6` 工作树，**尚未提交、未推送，也未创建/上传私有 Release**；当前 GitHub `gh` 默认 token 已失效，推送受阻。0.12.5 / build 1208，本机 arm64 ad-hoc App/DMG/ZIP 已构建、安装、启动冒烟与只读核验，待提交/推送/私有 Release 收口。历史已推送提交保留：r7 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb` 与私有预发布 Release `agent-monitor-r7`、r6 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 与 Release `agent-monitor-r6`；r6 继续作为任务投影功能基线。
- 环境：macOS 27.3 (26C62) arm64，`rustc/cargo 1.96.0`，Node 22.22.3，Apple Swift 6.4.4（Command Line Tools；以 CLT SDK 26.5 覆盖完成 arm64 App 构建）
- 证据等级：下表中的 `PASS` 限定为离线逻辑、回环、回放、独立 Swift 逻辑断言、本机真实 Codex JSONL 只读采样、本地 arm64 构建/安装/启动冒烟/打包、r8 UI harness 12 状态、r8 19/7 组入口与审批断言、collector 10 项、metadata 5 项、r8 Cargo 27/31/24 及 CLI 合成输入冒烟，并保留 r7 17 组/5 状态/collector 9 项、r6 26 项/16 组/9 项与 r5 历史现场、r4 历史点击基线；真实双机打开/关闭 Agent 后实时变化、真实双机 Coding 自动授权、真实 Codex `PermissionRequest` Hook 完整远程审批、受控四宿主、真实远程安装、真实中继/计量、完整深色/壁纸/多屏视觉与辅助功能均不因此通过，保持 `UNVERIFIED` 或 `BLOCKED`。
- r8 当前验证事实：`AgentMonitorEntryTests` **19 组**、`AgentMonitorApprovalTests` **7 组**全部通过；`AgentMonitorCodexCollectorTests` **10 passed / 0 failed**、`AgentMonitorCodexMetadataTests` **5 passed / 0 failed**；UI harness **12 状态**均保持 620×680 且焦点模态断言通过；`--agent-approval-hook` 合成输入 `exit=0/stdout=0/stderr=0`（本机 CLI 冒烟，不自动批准，无独立归档日志路径）。完整 r8 arm64 App `Build complete! (50.17秒)`（0.12.5 / build 1208，binary SHA-256 `74ecbfd50f199b9b0ba9b72adc06d54ba1e9f8fcd986cbdf884b7ee1de0fc1e0`），安装后 codesign 有效、7 个 approval FFI 符号可见，启动日志确认 `runtime_started` 与 `approval_bridge_listening`；DMG 20M `a1399abe…`（VALID）与 ZIP 17M `c0a14473…`（`unzip -t` 无错）已只读核验。r8 Cargo 原始日志已归档：`agent-monitor --lib` **27 passed / 0 failed**、`openuu-core --lib agent` **31 passed / 0 failed（182 filtered）**、`agent_channel_ffi` **24 passed / 0 failed**（含审批帧解码、审批桥单次使用/native grant 回环与 `native_action` 授权），见 `reports/agent-monitor/tests/agent-monitor-r8.log`、`openuu-core-agent-lib-r8.log`、`agent_channel_ffi-r8.log`；r6 22/21 仅作历史基线；Rust release staticlib 随 r8 App 编译链接成功。
- r7 历史验证事实：独立 Swift 入口/运行时测试 **17 组**全部通过（r6 16 组 + `bundle freshness & projection copy`，含真实文件替换探测）；`AgentMonitorCodexCollectorTests` **9 passed / 0 failed**；UI harness **5 状态**通过（新增 `observer ready empty`，均保持 620×680）；`run_golden.sh` 退出码 0；完整 r7 arm64 App 已编译链接（`Build complete! (75.66秒)`，0.12.5 / build 1207）并本地安装、重开、打包（binary `3119c58d…`、DMG `ce959a4d…`、ZIP `51c78e0a…`）。r6 定向 `agent_channel_ffi` **22 passed / 0 failed**、`openuu-core --lib agent` **21 passed / 0 failed**、Swift 16 组、collector 9 项与本机真实采样 `1.863s`、23 tasks（22 completed / 1 running）、`source_healthy=true`、JSON 12813 bytes 保留为功能基线；r7 未重跑 Rust FFI 定向测试。r4 历史全量去重 `345 passed / 0 failed / 4 ignored`（`openuu-core` lib 199 + FFI 16 + golden 7；其他新包 123）仅作历史基线保留，r5 20/13、r6 22/16 与 r7 不混算为新的全量总数。
- 脱敏声明：全部夹具与日志为合成/脱敏数据；未读取真实宿主会话、剪贴板、凭据、私钥或用户内容。

## 1. 汇总测试结果

以下数字来自仓库内对应原始日志，不重复累加筛选日志中的相同测试：

| 范围 | 命令 | 实际结果 | 日志 |
| --- | --- | --- | --- |
| r8 Swift / approval / collector / metadata / UI harness | 独立 `AgentMonitorEntryTests`、`AgentMonitorApprovalTests`、`AgentMonitorCodexCollectorTests`、`AgentMonitorCodexMetadataTests`；`bash tests/agent_monitor_ui/run.sh`；`--agent-approval-hook` 合成输入 | 入口 **19 组**（含真实 `com.stablyai.orca` `is_installed_only` classifier nil、app-list push token/phase gate/controller map gate 源码断言）、审批 **7 组**（含 Basic 凭据、JSON password、postgres URL、相对文件名反例）、collector **10 passed / 0 failed**、metadata **5 passed / 0 failed** 全通过；UI harness **12 状态**均为 620×680 且 `focus modality: all assertions passed`；CLI 合成输入 `exit=0/stdout=0/stderr=0`，仅为不崩溃/不自动批准的本机冒烟（无独立归档日志路径） | `reports/agent-monitor/tests/swift-agent-monitor-entry.r8.log`、`swift-agent-monitor-approval.r8.log`、`codex-collector-r8.log`、`codex-metadata-r8.log`、`agent-monitor-ui-harness-r8.log` |
| r8 BUILD / 安装 / 启动 / 打包 | 干净构建 r8 arm64 App；安装至 `/Applications/OpenUU.app` 后核对 SHA-256、codesign、架构、符号并启动；只读挂载 DMG 与解包 ZIP 核验 | `Build complete! (50.17秒)`，0.12.5 / build 1208；build 与安装版 binary SHA-256 均为 `74ecbfd50f199b9b0ba9b72adc06d54ba1e9f8fcd986cbdf884b7ee1de0fc1e0`；codesign `valid on disk`/Designated Requirement 通过，`nm` 含 `_openuu_agent_approve_approval_grant`、`_openuu_agent_approve_coding_grant`、`_openuu_agent_decode_approval_frame_json`、`_openuu_agent_pending_approval_grant_json`、`_openuu_agent_reject_approval_grant`、`_openuu_agent_resolve_approval_decision_json`、`_openuu_agent_send_approval_decision_json`；启动日志确认 `launched version=v0.12.5 build=1208`、`runtime_started`、`approval_bridge_listening`；DMG 20M `a1399abe15e7206f59f63fb51a2fe76031edef6fc042d9f36133a9f0b2e96ca8`（VALID）、ZIP 17M `c0a14473c41f5cdf89b6300ed11f7a3ae048175648752a5d3220d0cb91883d9d`（`unzip -t` 无错），包内 binary/签名/版本/符号与安装版一致 | `macos-app-build.r8.log`、`macos-app-install.r8.log`、`macos-app-launch.r8.log`、`macos-package-r8-verify.log`、`build/dist/SHA256SUMS.r8` |
| r8 Cargo 定向原始日志 | `cargo test --offline -p agent-monitor --lib`；`cargo test --offline -p openuu-core --lib agent`；`cargo test --offline -p openuu-core --test agent_channel_ffi` | `agent-monitor --lib` **27 passed / 0 failed**、`openuu-core --lib agent` **31 passed / 0 failed / 182 filtered**、`agent_channel_ffi` **24 passed / 0 failed**（含审批帧解码、审批桥单次使用/native grant 回环与 `native_action` 授权）；Rust release staticlib 随 r8 App 编译链接成功 | `reports/agent-monitor/tests/agent-monitor-r8.log`、`openuu-core-agent-lib-r8.log`、`agent_channel_ffi-r8.log` |
| r6 核心定向回归 | `cargo test --offline -p openuu-core --test agent_channel_ffi`；`cargo test --offline -p openuu-core --lib agent` | `agent_channel_ffi` **22 passed / 0 failed**（r5 20 + Snapshot/Delta 严格白名单/拒绝/隐私 2 项）；`--lib agent` **21 passed / 0 failed** | `reports/agent-monitor/tests/agent_channel_ffi.log`、`openuu-core-agent-lib.log` |
| r6 Codex JSONL collector 与本机采样 | 独立 `AgentMonitorCodexCollectorTests`；最近 Codex JSONL 只读采样 | collector **9 passed / 0 failed**；本机采样 `1.863s`、23 tasks（22 completed / 1 running）、`source_healthy=true`、JSON 12813 bytes；仅数量/阶段计数，无正文/路径/提示词 | `reports/agent-monitor/tests/codex-collector-r6.log`、`codex-collector-real-sessions-r6.log` |
| r7 旧进程根因与投影链诊断 | 本机时间线比对、SQLite 状态核对、临时真实链路 21 条 collector records 往返验证 | 根因定位：r6 安装后旧进程 PID `40722`（启于 `02:17:51 GMT`）未退出；r6 binary mtime `04:14:40 GMT`、安装约 `04:15:03 GMT`，旧进程处理 `05:47` 连接/自动授权但无 r6 解码器与 collector；SQLite `tasks=0` 不代表未收投影（任务态在 `AgentMonitorPanelModel` 内存）。21 条真实链路记录经 Rust FFI Host/Observer 往返 → tag15 解码 → Swift `ProjectionWireCodec/ProjectionWireMapper` → `PanelModel.apply`，未发现确定性投影缺陷 | 脱敏诊断摘要；不含会话正文、路径、提示词、设备/授权 ID 或凭据 |
| r7 Swift / collector / UI harness | 独立 `AgentMonitorEntryTests`；`AgentMonitorCodexCollectorTests`；`bash tests/agent_monitor_ui/run.sh` | Swift **17 组**全通过（含 `bundle freshness & projection copy` 真实文件替换探测）；collector **9 passed**；UI harness **5 状态**（含 `observer ready empty`）均保持 620×680，焦点模态断言通过 | `reports/agent-monitor/tests/swift-agent-monitor-entry.r7.log`、`codex-collector-r7.log`、`agent-monitor-ui-harness-r7.log`；逻辑/源码/离屏断言不代表真实双机验收 |
| r7 BUILD / 安装、重开与打包 | 干净构建 r7 arm64 App；安装后核对哈希、签名、架构与符号并重开；只读挂载 DMG 与解包 ZIP 核验 | `Build complete! (75.66秒)`，0.12.5 / build 1207；binary SHA-256 `3119c58debc4a9c80b0cdbfe41f18033a445ef63bd4e92400198a40d14447782`；codesign 严格校验通过、thin arm64、3 个 Agent 导出符号；DMG 19M `ce959a4d1a2bee71716574d65c95b42552765e3d7c20a6cf4cc41ce80bc1fa78`（CRC VALID）、ZIP 17M `51c78e0a1891b52fead9e31f955e0f3fa9ebc92126daa21fa3ed4beb31cb669a`；启动日志确认 `build=1207` 与 `runtime_started` | `reports/agent-monitor/tests/macos-app-build.r7.log`、`macos-app-install.r7.log`、`macos-app-verification.r7.log`、`macos-app-launch.r7.log`、`macos-dmg-r7-verify.log`、`macos-zip-r7-verify.log`、`SHA256SUMS.r7` |
| r5 远端只读现场（历史） | 用户远端只读报告：r5 自动授权时间线、真实 Codex 会话后 OpenUU 计数、诊断报告 | 自动授权链路 **PASS（仅 r5）**：首连约 `0.524s`、重连约 `0.059s` 写入 active grant/revision=3，无人工批准/待审批/超时；任务投影缺口确认：真实 Codex exit 0（约 `15.122s`）后 `tasks=0/events=0/streams=0/source_health=0/notifications=0/pending_outbox=0`；`10:43:25` 出现 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 诊断，根因未查清 | 脱敏用户只读报告摘要（不含访问密码/设备代码/PIN/会话正文）；仅 r5，不外推 r6/r7 双机 |
| r4 历史全量核心回归 + Agent 增量 | `cargo test -p openuu-core --offline --locked`（r4 轮次） | 历史 lib `199 passed; 4 ignored`；`agent_channel_ffi` `16 passed`；`compat_golden` `7 passed`；其他新包 `123 passed` | `reports/agent-monitor/tests/openuu-core-full.log`、`*.r4.log`；仅作全量历史基线，不混算 r6 定向计数 |
| 监控核心 | `cargo test -p agent-monitor --offline --locked` | `25 passed; 0 failed` | `reports/agent-monitor/tests/agent-monitor.log` |
| 四来源回放与隐私 | `cargo test -p agent-providers --offline --locked` | `55 unit + 10 integration passed; 0 failed` | `reports/agent-monitor/tests/agent-providers.log` |
| Hook 库 | `cargo test -p agent-hook --offline --locked` | `11 unit + 15 integration passed; 0 failed` | `reports/agent-monitor/tests/agent-hook.log` |
| 独立 Harness | `cargo test -p agent-harness-tests --offline --locked` | `5 passed; 0 failed` | `reports/agent-monitor/tests/agent-harness-tests.log` |
| 模拟首片 | `cargo test -p agent-slice-tests --offline --locked` | `2 passed; 0 failed` | `reports/agent-monitor/tests/agent-slice-tests.log` |
| r6 历史独立 Swift 入口/运行时逻辑 | 运行入口/运行时测试集（含 `coding mode policy transitions`、`projection wire decoding & mapping`、`projection authorization & notifications` 与既有 `waiting runtime & launch gate`、`runtime payload mapping & actions`、Liquid Glass 源码、global outside-click policy/source、圆角 layer/root clipping、固定宿主布局与指针/键盘模态 assertions） | r6 **16 组**断言全部通过（r5 13 组 + 3 组 r6）；覆盖 Snapshot/Delta 严格解析、notifications 保留与过滤去重、preferred observer 授权精确匹配/禁止回退 Host、撤销后不可重试 `revoked` 文案与 `-6` 对账 | `reports/agent-monitor/tests/swift-agent-monitor-entry.r6.log`；逻辑/源码断言不代替未测场景交互、r7 双机真实任务面板或远程验收 |
| r6 历史面板 UI 回归 harness | `bash tests/agent_monitor_ui/run.sh`（`PanelUIHarness.swift`） | 焦点模态断言通过；初始、设置、来源详情与禁用确认时 `NSPanel` 与 hosting view 均固定 620×680 | `reports/agent-monitor/tests/agent-monitor-ui-harness-r6.log`；离屏/进程内布局断言，不替代真实点击与远程双机验收 |
| r6 历史本地 arm64 App 构建 | 清空 `apps/macos/.build` 后执行 `MACOS_ARCH=arm64 SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r6-build-clang-cache-final bash scripts/build-macos.sh` | 退出码 0；干净全量重建 r6 Rust release staticlib 与 Swift release App，`Build complete! (75.22秒)`，ad-hoc 签名；版本 0.12.5 / build 1206 | `reports/agent-monitor/tests/macos-app-build.r6.log` |
| r6 历史本地安装与签名 | 将 `build/OpenUU.app` 覆盖安装至 `/Applications/OpenUU.app`，核对 SHA-256、codesign、架构与符号 | 两处均为 thin arm64；二进制 SHA-256 均为 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`；`codesign --verify --deep --strict` 通过；`nm -gU` 含 `_openuu_agent_approve_coding_grant`、`_openuu_agent_send_projection_snapshot_json`、`_openuu_agent_decode_projection_frame_json` | `reports/agent-monitor/tests/macos-app-install.r6.log`、`macos-app-verification.r6.log`；r5/r4 安装/符号日志按历史保留 |
| r6 历史 DMG/ZIP 打包核验 | 只读挂载 DMG 与解包 ZIP，核对包内 App 签名/二进制 SHA-256/符号，并校验 DMG CRC | r6 DMG `OpenUU-AgentMonitor-LiquidGlass-arm64-r6.dmg`（19M，SHA-256 `df8c26c0c9adc62021f4f2cd22f9b9f50778601bfed3f657ea225d9949e474c1`，CRC VALID）与 ZIP `OpenUU-AgentMonitor-LiquidGlass-arm64-r6.zip`（17M，SHA-256 `b4a5ee9c2b38faf87e9ed9a75ce92505c43f671d0f1ff1a21f1f6faedeaccf0b`）均含同一 App，unzip -t 无错 | `reports/agent-monitor/tests/macos-dmg-r6-verify.log`、`macos-zip-r6-verify.log`、`build/dist/SHA256SUMS`、`SHA256SUMS.r6`；r5 及更早包仅为历史 |
| r5 Coding 模式真实远控观察（历史） | 本机 r5 通过 OpenUU 原生远控连接用户提供的远端 Mac，点击设备卡“Coding 模式”；旧 r4 Host 20 秒超时后由用户手动批准 | 真实远控/连接成功；超时/重试可见；人工批准后设备卡变绿色“Coding 监控中”、面板“Host 已批准订阅…”、原远控保持 Iroh 直连在线 | `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` 与两张 r5 截图；仅证明旧 Host 人工批准路径 |
| r4 历史固定尺寸、去焦点框与真实点击 | 在已安装 r4 App 执行 16 次真实点击，核对 13 项断言、窗口边界与 front app，并检查 7 张截图（r5/r6/r7 面板样式/布局未改，r4 为历史 UI 基线） | `AgentMonitorInputModality` 仅在键盘导航时显示焦点环，指针点击无蓝色焦点框；`hosting.sizingOptions = []` 固定面板 620×680，设置/开关/确认/取消/来源详情全程可点击且不拉长；保留 r3 圆角裁切/global outside-click monitor 与 r2 fresh-pref 行为 | `reports/compatibility/glass/r4-ui-acceptance-evidence.txt`、`2026-12-24-r4-*.png`；仅证明已记录单机浅色序列，r6/r7 未重跑整套真实点击 |

## 2. 协议、授权、连接与同步

### WIRE

- 实现：`proto/openuu.proto` 新增 `AgentMonitorEnvelope`、顶层 control envelope field 80 与可选握手能力字段；`crates/openuu-core/src/agent_wire.rs` 实现版本/能力协商、帧族特性位、64 KiB 边界与订阅 ID 校验；`crates/openuu-core/src/protocol.rs` 在解码前做原始 protobuf 线格式预检，拒绝 field 80 的非法/不严格 wire type、重复字段和超限原始长度，并带深度/匹配校验遍历未知 group 字段。
- 传输门：`crates/openuu-core/src/transport.rs` 按协商结果和特性位限制 Agent 出站/入站；`crates/openuu-core/src/webrtc_p2p.rs` 明确禁止通过 WebRTC 控制 DataChannel 转发 Agent 帧。
- 离线证据：`agent_wire` `8 passed`；`protocol::tests` `5 passed`；`compat_golden` `7 passed`，覆盖旧解析器忽略未知握手字段与 field 80、严格 field 80 预检及 group walker。
- 日志：`agent_wire.log`、`protocol_tests.log`、`compat_golden.log`、`openuu-core-full.log`。
- 边界：真实旧端二进制互操作 `NET06` 未执行，保持 `UNVERIFIED`。

### GRANT

- 实现：`crates/agent-monitor/src/auth.rs` 校验设备身份、方向、用途、作用域、单调修订、TTL、确定性 `grant_id`（接收侧同时限制 24 小时 TTL）与终止性撤销；`crates/agent-monitor/src/store.rs` 将授权与撤销修订持久化并在重启后拒绝旧修订。`crates/openuu-core/src/agent_auth.rs` 通过 `AgentGrantStore` 懒加载 runtime 身份目录下的 `agent-monitor.sqlite3`，供 FFI/逻辑会话执行真实批准、接收、撤销与核权。
- 接线：新增 `openuu_agent_accept_hello`、`openuu_agent_request_subscription`、`openuu_agent_pending_subscription_json`、`openuu_agent_approve_grant`、`openuu_agent_reject_grant`、`openuu_agent_revoke_grant`、`openuu_agent_grants_json`；`openuu_agent_send_frame` 拒绝手工接受授权/撤销（`-6`），且不能绕过一次性 `HelloAck`（同 payload 返回 `0`，冲突 payload 返回 `-4`）或已接受授权/撤销。所有数据帧在发送入队、writer 实际发送前与入站提交 sequence 前都按真实 `GrantEngine` 对整帧核权（Host issuer / Observer subject，含来源/status scope、过期与修订）；续期降 scope 后仅跳过不再被授权的单帧，不再永久停写。`AgentLogicalSession` 绑定真实 `device_id`、期望 `host_generation` 与接受的 `HelloAck` 顺序；增量中无来源字段的解决项/通知要求 `status.read`。
- r5/r6 Coding 自动授权 FFI：`openuu_agent_approve_coding_grant`（头文件 `openuu_core.h` 同步声明）。Host 收到 tag12 SubscribeRequest 时，仅当本机为 Host、pending 存在、订阅 ID 以 `coding-mode:` 开头、pending 设备 ID 与 Agent 逻辑对端一致、且 `rt.active_session` 的 origin 为 `HostInbound` 且其 `peer_device_id` 一致时，才通过共享 `approve_host_pending_grant` 走与人工 `openuu_agent_approve_grant` 完全一致的 `GrantEngine` 校验、持久化、`install_grant`、发 Grant 与清 pending；任一条件不满足返回 `-6` 且保留 pending 人工批准入口。`SessionOrigin` 记录在 `SessionSlot` 中（入站 LAN/WAN Viewer 为 `HostInbound`，出站连接为 `ClientOutbound`）并在断开时清除，避免出站 Client 连接被误认作原远控 Viewer。r6 修复该自动授权的 TOCTOU：在单一临界区持续持有 Agent session、逻辑会话、Viewer 与 `SessionOrigin` 锁，直到持久化、install 与入队完成。`openuu_agent_pending_subscription_json` 新增 `"coding_mode": bool` 字段。
- r6 Snapshot/Delta FFI：新增 `openuu_agent_send_projection_snapshot_json`（严格 JSON 白名单解析、枚举/数量/安全标签校验、64 KiB 编码上限、复用真实授权与有序 outbox，拒绝未知字段/非法枚举/不安全别名）与 `openuu_agent_decode_projection_frame_json`（仅接受 tag15/16，严格 protobuf 解码并输出 snake_case JSON）；头文件契约同步。
- r8 审批与运行态授权扩展：新增审批帧 tag21 `ApprovalRequest` / tag22 `ApprovalDecision` / tag23 `ApprovalResult` / tag24 `ApprovalWithdraw`；审批读写使用独立 `native_action` 授权及方向/TTL/scope 校验，FFI 新增 approval pending/approve/reject/resolve/send/decode 入口，解析/发送仅在授权有效、显式单次确认且 `applied` 回执时放行，过期、冲突、重复、非 `applied` 或无授权均 fail-closed。Codex 安全标签经独立 `metadata.read` scope，未知/非法字段拒绝，不做正文回退。
- 状态与撤销：`HelloAck` 状态只在入队成功后提交；accepted `HelloAck` 后的撤销重放失败会把错误返回，幂等重试会再次重放；重复入站 `HelloAck` 被拒绝；待审批订阅 JSON 去除 nonce。先持久化撤销修订；仅当撤销授权匹配当前活动 Agent 会话时才清空该会话 outbox/终止 writer 并关闭 Agent-only 会话，撤销非活动授权只更新持久化记录、不影响其他活动会话。任意一端本地持久化 revoked 记录在 accepted `HelloAck` 后重放 `SubscriptionRevoke`，离线 Observer 撤销后重连可对账为双方 revoked rev2 并断开；跨 Host 重启保留 revoked 状态并自动重放撤销。原 Viewer `active_session`、控制通路、信任与 Host 服务不受影响。
- 离线证据：r6 定向 `agent_channel_ffi` **22 passed**（r5 20 + Snapshot 往返/隐私/拒绝与 Delta 全枚举/畸形输入 2 项）、`openuu-core --lib agent` **21 passed**；r4 历史全量 `agent-monitor` 25、`agent_auth` 2、`agent_transport` 4、`agent_channel_ffi` 16 保留为基线。覆盖未授权 `-6`、过期/非法 scope/旧 revision、scope 仅 `orca` 时源拒绝/通过、手工作弊拒绝、拒绝后可重试、撤销不驱逐 Viewer、撤销非活动授权不破坏另一活动会话、离线撤销重连对账、发送前整帧重核权、跨重启撤销持久化、高层 Hello/订阅往返与续期、HelloAck 原子提交/重放重试/raw 绕过/重复 HelloAck/nonce 脱敏，以及错误 `host_generation` 拒绝（`host_generation` 当前固定为 1，未实现轮换）。r5 覆盖：同设备 HostInbound Viewer 存在时自动批准 coding 订阅且 Agent 断开/撤销不影响 Viewer、无 Viewer 或身份不匹配返回 `-6` 且保留 pending 后续可人工/同身份批准、非 coding 订阅返回 `-6` 且人工批准仍可用、出站 Client 即使 peer id 相同也因 origin 被拒绝。
- 日志：`reports/agent-monitor/tests/agent-monitor.log`、`agent_transport_tests.log`、`agent_channel_ffi.log`、`openuu-core-agent-lib.log`、`openuu-core-full.log`（r4 历史）。
- 边界：以上均为离线/SQLite/本机回环与本地 App 编译链接证据；生产 Swift 入口/运行时已调用真实高层 FFI；r5 远端只读报告确认自动授权链路 PASS（首连约 0.524s、重连约 0.059s）但任务投影 `tasks=0` 等且 `10:43:25` 出现未定位 `EXC_BREAKPOINT`；旧 Host 人工批准现场保留为历史；r7 双机端到端、真实设备身份、真实双机/旧端/中继及底层各路径密码学设备 ID 绑定仍 `UNVERIFIED`；审批持久化/install 后入队失败原子性仍是残余风险。

### CHANNEL

- 实现：`crates/openuu-core/src/agent_transport.rs` 定义 Host/Observer 独立逻辑会话、角色方向白名单、共同版本/特性校验、订阅 ID 绑定、严格递增入站 sequence、真实 `GrantEngine` 授权检查与拒绝前不提交 sequence；失败 envelope 校验不消耗出站 sequence。`crates/openuu-core/src/transport.rs` 增加 Agent 可选握手、出站/接收门与容量 1024 的有界 Agent 入站队列；`crates/openuu-core/src/ffi.rs` 与 `include/openuu_core.h` 提供独立 Host/Client 配置、连接、批准/拒绝/撤销/授权查询、发送、断开与状态查询；r5 增加 `SessionOrigin`（HostInbound/ClientOutbound）与 `openuu_agent_approve_coding_grant`；r6 增加严格 Snapshot 发送与 tag15/16 Delta 解码 FFI；r8 增加审批 pending/decide/result/withdraw 帧与 FFI、`native_action` 授权及安全元数据 scope。
- 生命周期与并发：Host 禁用后断开观察者并停止回调；回调在释放内部锁后触发并支持状态查询重入；runtime destroy 等待在途 observer frame/status 回调；disconnect 状态先于 reconnect connected 状态串行；自动 Hello 后 600 帧按 FIFO 顺序发送，`MAX_AGENT_OUTBOX_PENDING=1024` 限制 outbox；空 target/非法 UTF-8 target 被拒绝且不破坏原 viewer 会话；Agent 入站队列满时关闭 Agent 入站流而不阻塞共享控制流；状态读取使用锁外原子快照。
- 离线证据：r6 `agent_channel_ffi` **22 passed**（在本机 loopback runtime 上覆盖既有 16 项 + 4 项 coding grant + 2 项 Snapshot/Delta 编解码与严格校验）；`openuu-core --lib agent` **21 passed**；r4 历史 `agent_transport` 4、`transport::tests::agent_monitor` 3 保留为基线。
- 日志：`agent_transport_tests.log`、`transport_agent_handshake.log`、`agent_channel_ffi.log`、`openuu-core-agent-lib.log`、`openuu-core-full.log`（r4 历史）。
- 边界：未运行真实中继、WAN、切网或 r7 双机端到端；保持 `UNVERIFIED`。
- 残余绑定：逻辑会话已强制核对 `Hello`/`HelloAck.device_id`、`host_generation` 与 `PeerSession.peer_device_id`/期望代次并测试本机回环；但当前 `host_generation` 固定为 1，未实现持久化轮换，`AgentGrantStore` 也仅单运行时缓存授权（同配置目录多运行时跨实例刷新未实现）。底层传输（尤其 Iroh/PIN 证书路径）是否在所有真实路径密码学绑定该 peer 标识、以及真机双端验证仍 `UNVERIFIED`。

### HARNESS

- 实现：`crates/agent-monitor/src/harness.rs` 提供虚拟时钟、`FakeNetwork` 重复/乱序投递、路径状态模拟、重连对账和 observer/host 状态编排；`tests/agent_harness/tests/contracts.rs` 为独立契约测试。
- 离线证据：库内 `harness` 5 项单测通过；独立 `agent-harness-tests` `5 passed`。
- 日志：`agent-monitor.log`、`agent-harness-tests.log`。
- 边界：仅证明模拟逻辑，不证明真实 OpenUU 选路、真实中继计量或双机网络切换。

### STATE

- 实现：`crates/agent-monitor/src/model.rs` 校验安全标签、等待语义、快照/增量尺寸与重复记录；`crates/agent-monitor/src/store.rs` 使用独立 SQLite WAL 数据库，限制 schema 不含正文列，实现快照/增量幂等、缺口检测、outbox、通知去重、旧轮次历史保护与会话当前游标。
- 离线证据：`model` 2 项、`store` 7 项单测通过，包含在 `agent-monitor` `25 passed` 中；`agent-slice-tests` 覆盖端到端入库、晚到旧轮次与隐私扫描。
- 日志：`agent-monitor.log`、`agent-slice-tests.log`。
- 边界：真实宿主数据接入与真实持久化故障注入未验证。

### SYNC

- 实现：`crates/agent-monitor/src/sync.rs` 实现快照水位、增量范围、ACK、15 秒心跳、45 秒离线闩锁、20 分钟仅复查提醒、重连对账与终端通知抑制。
- 离线证据：`sync` 5 项单测及 Harness/Slice 场景通过。
- 日志：`agent-monitor.log`、`agent-harness-tests.log`、`agent-slice-tests.log`。
- 边界：真实传输路径切换、真实时钟与真实通知延迟未验证。

## 3. 四来源只读适配器

四个来源共享 `crates/agent-providers/src/model.rs`、`redact.rs`、`registry.rs` 与 `replay.rs`；夹具全部位于 `crates/agent-providers/fixtures/`，共 25 个 JSON，并在 `fixtures/README.md` 声明为手写合成数据。

| 任务 | 实现目录 / 夹具 | 单测 | 覆盖重点 | 真实边界 |
| --- | --- | --- | --- | --- |
| CODEX | `crates/agent-providers/src/codex/`；7 个夹具；r6 `AgentMonitorCodexCollector` | 15（离线适配器）+ 9（r6 collector） | 加载/运行区分、审批、后台、失败、未知版本、无可信来源、Hook 终态；r6 只读 JSONL 映射 `running/completed/cancelled` 与 `stopped_unconfirmed`，终态单调、超长 lifecycle 降级、64 条上限、SHA-256 假名，不伪造 waiting/failed；本机真实只读采样 23 tasks（22 completed / 1 running，healthy）；r8 collector 10 项/安全元数据 5 项通过 | 未接受控真实 Codex 账户/app-server；r8 双机端到端与真实 Hook 远程审批未实测；`UNVERIFIED` |
| ORCA | `crates/agent-providers/src/orca/`；6 个夹具 | 11 | chat/terminal、截断、映射合并规则、未确认终态、不可见宿主 | 未调用真实 Orca；`UNVERIFIED` |
| CLAUDE | `crates/agent-providers/src/claude/`；7 个夹具 | 11 | idle/后台、审批、取消/限额、Hook、未知版本、旧轮次保护 | 未调用真实 Claude Code；`UNVERIFIED` |
| AGY | `crates/agent-providers/src/antigravity/`；5 个夹具 | 14 | 根会话/子会话合并、后台、终止原因、不可见项、Hook 去重 | 未调用真实 Antigravity；`UNVERIFIED` |

补充：`redact` 2 项与 `registry` 2 项单测，以及 `tests/privacy_and_registry.rs` 10 项集成测试通过；隐私断言确认夹具中的 `SECRET_*`、原始路径与原始 ID 不进入序列化投影和事件。日志：`reports/agent-monitor/tests/agent-providers.log`。

## 4. Hook、入口、面板与首片模拟

### HOOK

- 实现：`crates/agent-hook/src/` 包含封闭字段白名单模型、去标识引用、相对路径根限制、unified diff 预览、哈希绑定原子应用、全文件备份、幂等卸载、Unix socket 短超时投递与故障 JSONL spool 恢复。r8 在 macOS `--agent-approval-hook` 与本地 Unix socket 审批桥中接入 `PermissionRequest` 输入：严格限制 64 KiB；命令类不传命令文本、参数、URL、文件名或路径，仅传固定安全摘要；权限类仅传固定摘要，其他工具仅传长度上限和字符集校验后的工具名；文件修改类只传目标数量与固定说明；审批内容不写库/日志/面板历史。`~/.codex/hooks.json` 安装保留第三方条目，授权 FFI 失败时回滚本次新增条目；桥仅将 `applied` 决定回传，无决定时保留 Codex 原审批流程。
- 离线证据：`agent-hook` `11 unit + 15 integration passed`；r8 `AgentMonitorApprovalTests` **7 组**通过（含 Basic 凭据、JSON password、postgres URL、相对文件名反例及显式单次确认、授权失败/回滚与 fail-closed），`--agent-approval-hook` 合成输入 `exit=0/stdout=0/stderr=0`（仅本机 CLI 冒烟，无独立归档日志路径）；测试未改真实宿主账户或真实 Codex Hook 配置。
- 日志：`reports/agent-monitor/tests/agent-hook.log`、`swift-agent-monitor-approval.r8.log`。
- 边界：真实 Codex `PermissionRequest` Hook 的完整远程审批链路、真实宿主配置写入/回滚及并发/断电故障恢复仍 `UNVERIFIED`；r8 CLI 冒烟不自动批准，也不替代真实双机 Hook 验收。

### ENTRY

- 实现：`MenuBarAndDockCoordinator.swift` 增加可选 Agent 入口钩子、单手点击路由、原菜单保留与徽标策略；`AgentMonitorEntryController.swift` 以 `waitingForRuntime` 初始化，管理偏好、懒加载面板、徽标、通知动作及 Coding 模式状态机（`startCodingMode`、`codingModePhase(for:)`、`remoteSessionDidDisconnect`、`presentMonitoringPanel`）；`AgentMonitorRuntimeCoordinator` 调用真实 `openuu_agent_*` 高层 FFI 与 r6 Snapshot/Delta FFI，r5 增加 `startCodingObserver`/`stopCodingObserverIfNeeded`/`openObserverConnection`、Coding 阶段与 20 秒握手超时，tag12 时调用 `approveAgentCodingGrant`，tag11/13/14 同步 Coding 状态；r6 仅在真实 active Host grant 时启动 `AgentMonitorCodexCollector` 并后台轮询发送 Snapshot，每次重建使用唯一 `codex-jsonl-<uuid>` streamID，断开/撤销/发送失败时停止 collector；Observer 解码 tag15/16 并注入模型，撤销/断开/超时对账；`AgentMonitorCodingModePhase` 增加 `revoked(String)`，订阅请求 `-6` 且存在已撤销 observer projection grant 时进入不可重试 revoked 态。r7 新增 `AgentMonitorBundleFreshness`（记录启动时可执行文件路径、mtime、size、inode；运行中发现安装包被替换时显示持久重启提示并仅记录一次 `bundle_replaced_requires_restart`），修复运行中旧进程缺少新解码器/collector 时的诊断与文案；`AGENT` 日志仅输出固定阶段码、frame tag、任务数、字节数，无设备/授权 ID、路径、正文或提示词，并对重复错误日志限频。r8 新增 `AgentMonitorRunningAppClassifier`，Host 监听 `NSWorkspace` 启动/终止通知并推送运行应用列表，运行中即展示、`is_installed_only=true` 忽略、关闭后移除；以精确 bundle ID/限定前缀和收窄子串匹配区分 Codex、Claude、Claude Magpie、Orca、Antigravity，窄变体仅限 `claudecode`/`claude.code`/`claude-code` 等 Claude 形态；Host 单调推送 token 防旧异步结果覆盖新列表，Observer 按 `sessionID→remoteDeviceID` 校验并忽略迟到/旧会话结果，断线/切换清理映射与选择。r8 新增审批帧编解码/Swift 审批桥与固定安全摘要/显式确认/`applied` 门禁，以及安全元数据读取；运行列表 `is_installed_only` 以 proto 可选字段兼容旧端缺省 false。`RemotePeerSession` 记录 `remoteDeviceID`，`OpenUUApp` 在断开/删除/全部断开时通知停止 Observer；`OpenUUAppDelegate` 传入 `state.hostBridge`。r5 新增 `AgentMonitorCodingMode.swift`，r6 新增 `AgentMonitorProjectionWire.swift` 与 `AgentMonitorCodexCollector.swift`，r8 新增 `AgentMonitorApprovalCore.swift`、`AgentMonitorApprovalHookBridge.swift`、`AgentMonitorCodexMetadata.swift` 与 `AgentMonitorTaskHierarchy.swift`；`MenuBarAndDockCoordinator` 入口外，`WorkspaceMainView` 的 `ManagedDeviceCardView` 仅接最小 Coding 入口（见 `docs/ai/agent-monitor-boundary.md` §12、§13）；r4/r3/r2 模态、圆角、外部点击与 fresh-pref 行为保留。
- 证据：r8 独立入口 **19 组**、审批 **7 组**、collector **10 passed**、metadata **5 passed**、UI harness **12 状态**均通过；CLI 合成输入 `exit=0/stdout=0/stderr=0`（仅本机冒烟，无归档日志路径）；完整 r8 arm64 App `Build complete! (50.17秒)`（0.12.5 / build 1208，binary `74ecbfd5…`、DMG `a1399abe…`、ZIP `c0a14473…`），启动日志确认 `runtime_started`、`approval_bridge_listening`。r7 历史 17 组、collector 9 项、5 状态 UI harness 与本地 arm64 构建/安装/重开/打包保留；r6 历史 16 组、collector 9 项、本机采样 23 tasks（healthy）；r5/r4 现场与点击基线仅作历史。
- 真实远控现场（历史）：本机 r5 + 远端旧 r4 Host 人工批准现场；r5 远端只读报告确认自动授权链路 PASS 与任务投影缺口（`progress.md` §1.4）。本机 r6 安装后旧进程未退出已定位为“远端有任务、本地面板为空”的直接原因。**r8 真实双机打开/关闭 Agent 后实时变化、真实双机 Coding 自动授权、真实 Codex Hook 完整远程审批与真实任务面板仍未实测**。
- 日志/证据：`swift-agent-monitor-entry.r8.log`、`swift-agent-monitor-approval.r8.log`、`codex-collector-r8.log`、`codex-metadata-r8.log`、`agent-monitor-ui-harness-r8.log`、`macos-app-build.r8.log`、`macos-app-install.r8.log`、`macos-app-launch.r8.log`、`macos-package-r8-verify.log`；r7/r6/r5/r4 历史日志与截图保留。
- 边界：r8 19/7/10/5 逻辑断言、12 状态 UI harness、CLI 合成输入与本地构建/打包不替代真实双机、真实 Codex `PermissionRequest` Hook 远程审批、受控四来源、完整视觉/辅助功能或正式发布；真实运行应用列表端到端竞态、四来源生产采集器、JSONL 稳定 waiting/failed（不伪造）与 Codex app-server 只读协议仍 `UNVERIFIED`。

### MACUI

- 实现：`apps/macos/Sources/OpenUUApp/Views/AgentMonitorPanel/` 包含任务/来源/授权/连接视图、面板控制器、布局数学、键盘/Esc、VoiceOver 标签与减少动态效果处理；`SystemGlassBackground.swift` 在 macOS 26+ 使用真实 SwiftUI Liquid Glass `glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 26, style: .continuous))`；`AgentMonitorPanelRootView` 以同参数连续圆角裁剪并禁用指针模态焦点效果，增加仅键盘导航显示的焦点环。r4 在 `AgentMonitorPanelController` 设置 `hosting.sizingOptions = []`、`hosting.frame = 620×680`、`autoresizingMask = [.width, .height]`，防止设置层内容拟合撑高窗口。`NSHostingView` layer 仍设置 clear background、`cornerRadius=26`、continuous `cornerCurve` 与 `masksToBounds=true`，清除圆角外矩形 backing/tint；降低透明度与 macOS 26 以下回退 `NSVisualEffectView`，锁屏使用不透明隐私遮蔽。`AgentMonitorEntryPreferences` 的验收 flag 不自行改变监控偏好；r2/r3 的 fresh-pref 默认与显示行为继续保留。r6 `AgentMonitorProjectionWire.swift` 严格解析 Snapshot/Delta 并把 Delta notifications 映射为 `AgentMonitorNotificationReference`；模型只在任务有效、授权有效、revision 匹配且可行动时显示通知，撤销/过期/解决后清理；Coding 撤销进入不可重试 `revoked` 态且无重置入口。r7 删除过期投影缺口文案，改为按断开、就绪、等待首帧与已收快照显示准确空态。r8 实现“被控主机 → Agent → 任务”层级：运行中无任务 Agent 仍显示、来源页只列已运行 Agent、`is_installed_only=true` 不进入列表，关闭/断线后清理宿主映射与过期选择；任务摘要显示待处理（黄）、进行中（绿）、已结束（红）亮点，查看已结束任务后红点消除、待处理任务处理完成后黄点消除。r8 审批界面只呈现固定安全摘要或校验后的工具名并要求显式单次确认，桥接状态仅本地显示，不把审批内容写入历史；原有 Liquid Glass 样式与布局参数未改。
- 证据：r8 入口 **19 组**、审批 **7 组**、collector **10 passed**、metadata **5 passed**；UI harness **12 状态**（initial、settings、source detail、confirmation、observer ready empty、approval pending、approval confirming、hierarchy hosts、hierarchy agents、hierarchy tasks、hierarchy ended viewed、controlled hosts sources）均保持 620×680，焦点模态断言通过；`--agent-approval-hook` 合成输入 `exit=0/stdout=0/stderr=0`（仅本机 CLI 冒烟，无归档日志路径）；完整 r8 App `Build complete! (50.17秒)`（0.12.5 / build 1208，binary `74ecbfd5…`、DMG `a1399abe…`、ZIP `c0a14473…`）已安装并启动。r7 17 组、5 状态 UI harness、r6 16 组/本机采样与 r4 历史点击/截图保留。
- 边界：r8 12 状态离屏 harness、逻辑断言、CLI 冒烟与本地打包不证明真实双机打开/关闭各 Agent 后本地面板实时变化、真实双机 Coding 自动授权、真实 Codex `PermissionRequest` Hook 完整远程审批、真实任务投影或完整视觉/GUI；r4 截图/点击与 r7/r6 历史证据也不替代完整视觉、未测应用/窗口、多屏、深色/高细节壁纸、辅助功能、VoiceOver、输入法或正式发布验收，均保持 `UNVERIFIED`。`SidebarTab` 未改；`WorkspaceMainView` 仅在设备卡接入用户要求的最小 Coding 入口（见 `docs/ai/agent-monitor-boundary.md` §12），审批隐私最小例外见 §13。

### SLICE

- 实现：`tests/agent_slice/tests/slice.rs` 与合成夹具 `run_wait_complete.json` 串联 Codex 回放、脱敏投影、protobuf 编解码、`FakeNetwork` 中继语义、SQLite observer 入库、缺口/重复处理与通知去重；第二项测试验证同一原生会话的多个轮次隔离和最新游标。该切片仍是 r4 两项历史基线，r8 未把它扩写为双机或受控四来源证据。
- 离线证据：`agent-slice-tests` `2 passed`。
- 日志：`reports/agent-monitor/tests/agent-slice-tests.log`。
- 边界：切片与 r8 本地测试仍是模拟/离屏链路，不代表真实任务 UI 可用。r8 的真实双机打开/关闭各 Agent 后实时变化、Coding 自动授权、Codex Hook 完整远程审批与任务注入仍未验收；仅覆盖 Codex JSONL 可恢复的 `running/completed/cancelled` 与 stale/`stopped_unconfirmed`，无稳定 waiting/failed 来源（不伪造）；Orca/Claude/Antigravity 生产采集器、Codex app-server 只读协议与真实系统通知仍 `UNVERIFIED`。r6/r7 历史本机采样与 21 条链路诊断保持原边界。

### DIRECTONLY

- 实现与判断：`reports/directonly/feasibility.md` 记录上游控制发送路径没有“发送时原子证明直连”的原语，也没有按业务标签计数；`sync.rs` 的 `SendPolicy::DirectOnly` 与 Harness 仅作为离线策略状态机。
- 产品边界：仅开放默认 `follow_openuu`；面板将严格直连显示为不可用/禁用并说明原因，不提供假开关，不声称中继业务字节为零。
- 状态：产品级 `direct_only` 开关 `BLOCKED`（不会开放假开关）；`COST01–COST05` 真实计量 `UNVERIFIED`。

## 5. 统一未验证边界

- r8 本地候选仅完成本机 arm64 ad-hoc 构建、安装、启动冒烟与 DMG/ZIP 校验（`Build complete! (50.17秒)`，0.12.5 / build 1208，binary `74ecbfd5…`、DMG `a1399abe…`、ZIP `c0a14473…`），且工作树**未提交、未推送、未创建/上传私有 Release**（GitHub `gh` 默认 token 已失效）；r7 历史正式构建证据仍保留。正式 Xcode 归档/导出、x86_64/universal、Developer ID 签名/公证、隔离升级/回滚与正式发布仍 `BLOCKED`。
- **r8 真实验收边界**：真实双机打开/关闭 Codex、Claude、Claude Magpie、Orca、Antigravity 后本地面板实时变化，真实双机 Coding 自动授权，真实 Codex `PermissionRequest` Hook 完整远程审批，真实任务进入本地面板、真实远程安装/升级、真实旧端 v0.12.5、真实中继/带标签计量、真实原远控/剪贴板/文件回归均 `UNVERIFIED`；r8 本地逻辑断言、12 状态离屏 harness、CLI 合成输入与打包校验不替代这些验收。19/7/10/5 项与 r8 包内符号只证明本机实现/构建边界。
- r6 安装后旧进程未退出已定位为本地“远端有任务、面板为空”的直接原因，r7 加入安装包替换探测与持久重启提示；r5 远端只读报告确认自动授权链路 PASS（首连约 0.524s、重连约 0.059s）但任务投影 `tasks=0` 等且 `10:43:25` 出现未定位 `EXC_BREAKPOINT`；旧 Host 人工批准现场仅作历史。**r7/r8 双机端到端**与真实远程安装/升级等仍 `UNVERIFIED`；`remote-focus`、r4 历史点击、r6/r7 本机采样与各轮逻辑/UI harness 不替代双机完整验收。
- r8 仅做本机运行应用分类、元数据只读查询、审批框架与本地 Hook 桥测试；受控真实 Codex/Orca/Claude Code/Antigravity 会话与真实 Hook 触发未采集；Orca/Claude/Antigravity 无生产采集器，Codex app-server 只读协议未接入；全部来源、审批与 Hook 真实链路仍 `UNVERIFIED`。
- r8 Cargo 原始日志已归档：`agent-monitor --lib` **27 passed / 0 failed**、`openuu-core --lib agent` **31 passed / 0 failed（182 filtered）**、`agent_channel_ffi` **24 passed / 0 failed**（含审批帧解码、审批桥单次使用/native grant 回环与 `native_action` 授权），见 `reports/agent-monitor/tests/agent-monitor-r8.log`、`openuu-core-agent-lib-r8.log`、`agent_channel_ffi-r8.log`；r6 22/21 仅作历史基线。Rust release staticlib 随 r8 App 编译链接成功；这些本地/回环结果仍不替代真实双机、真实设备身份或真实 Hook 远程审批验收。
- 未测应用/窗口/多屏中的状态项与 global monitor 行为、深色/高细节壁纸与多屏 Liquid Glass 视觉、辅助功能开关/VoiceOver、系统通知权限与键盘输入法未验收；r4 已测单机点击断言、固定尺寸 UI harness 与截图仅部分覆盖 UI02/GLASS01/生命周期，不构成完整视觉、交互或远程验收；r3/r2/r1 记录只作历史。
- 以上缺项不能由本报告的离线 `PASS` 替代。
