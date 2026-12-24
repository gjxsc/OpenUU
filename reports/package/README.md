# PKG · 候选构建、签名与安装验收

- 任务：`PKG`（依赖 `BUILD`、`GOLDEN`、`ENTRY`、`MACUI`、`CHANNEL`、`SYNC`、`ALL`、`COMPATQA`）
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 候选提交：r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（分支 `feat/agent-monitor-v0.6`，已推送至私有仓库 `https://github.com/gjxsc/OpenUU`），并已创建私有预发布 Release `agent-monitor-r6`（tag `agent-monitor-r6`，上传 r6 DMG、ZIP、`SHA256SUMS.r6`：`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r6`）；最新 **r6** 本地 ad-hoc arm64 App 已构建、安装并打包为 DMG/ZIP，无正式签名分发候选包；本次六份文档同步改动将在后续收口提交中推送
- 环境：macOS 27.3 (26C62) arm64，Rust/Cargo 1.96.0，Apple Swift 6.4.4 仅 Command Line Tools；arm64 App 通过 CLT SDK 26.5 覆盖成功构建；仍缺完整 Xcode、`x86_64-apple-darwin`、Developer ID/公证授权与隔离升级环境
- 验收结论：**`BUILD` 对离线 Rust 与 r6 arm64 macOS App 构建/安装/打包为 `PASS`；`PKG` 仍为 `BLOCKED`：r6 本地 ad-hoc arm64 DMG/ZIP 已生成并核验供本机测试，但 universal、正式 Developer ID 签名/公证、正式安装包、r6 双机端到端（远端安装 r6 自动授权 + 真实任务进入本地面板）及隔离升级/回滚验证均未完成。**
- 脱敏声明：现有测试夹具与日志均为合成/脱敏数据；未读取或打包真实宿主会话、剪贴板、凭据、私钥或用户内容。

## 1. 已完成的本地验证（不代表可打包）

| 范围 | 命令/方式 | 结果 | 证据与限制 |
| --- | --- | --- | --- |
| r6 Rust 核心定向回归 | `cargo test --offline -p openuu-core --test agent_channel_ffi`；`cargo test --offline -p openuu-core --lib agent` | `agent_channel_ffi` **22 passed / 0 failed**（r5 20 + Snapshot/Delta 严格编解码 2 项）；`--lib agent` **21 passed / 0 failed** | `reports/agent-monitor/tests/agent_channel_ffi.log`、`openuu-core-agent-lib.log`；只证明离线/本机回环逻辑，不等于 r6 双机端到端 |
| r6 Swift/Collector 逻辑 | 独立 `AgentMonitorEntryTests`、`AgentMonitorCodexCollectorTests`、本机真实 Codex JSONL 只读采样 | 入口/运行态 **16 组**全通过；collector **9 passed**；本机采样 `1.863s`、23 tasks（22 completed / 1 running）、`source_healthy=true`、JSON 12813 bytes；覆盖 Snapshot/Delta 严格解析、通知过滤去重、observer 授权精确匹配/禁止回退 Host、`revoked` 不可重试态、终态单调、超长 lifecycle 降级、64 条上限与隐私假名 | `swift-agent-monitor-entry.r6.log`、`codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`；本机采样未验证双机传输/通知/等待与失败状态，不伪造 waiting/failed |
| r5 远端自动授权现场（历史） | 用户远端只读报告：远端 arm64 macOS 27.0（26A428）r5；核对版本/SHA/签名/符号与连接/授权时间线 | **PASS（仅 r5 自动授权链路现场）**：首连 `10:39:43.077` `agent_monitor/connect` → `10:39:43.601` 写入 active grant（约 `0.524s`）；断线重连 `10:50:32.058` → `10:50:32.117` 自动更新 revision=3/active（约 `0.059s`）；未人工批准、无待审批/超时/失败；grant `purpose=status_projection`/`direction=host_to_observer`/`status=active`；同时 `10:43:25` 出现一次 `EXC_BREAKPOINT/SIGTRAP` 诊断短暂断开（根因未查清）；任务投影 `tasks=0` 等缺口确认 | 脱敏用户只读报告摘要（不含密码/设备代码/PIN/会话正文）；仅 r5 授权链路，不外推 r6 双机 PASS |
| r4 历史 Rust 全量基线 | `cargo test -p openuu-core --offline --locked` 与各新 workspace 包测试（r4 轮次） | 历史去重 `345 passed / 0 failed / 4 ignored`：核心 lib `199` + FFI `16` + golden `7`，其他新包 `123` | `reports/agent-monitor/tests/openuu-core-full.log`、`*.r4.log` 等仅为历史全量基线；r6 未重跑全部附带包，不与 r6 定向计数混算成全量总数 |
| 黄金兼容 | `bash tests/compat/run_golden.sh` | `7 golden + 5 protocol + MenuBarAndDockTests + session-link + injected-key` 全部通过，退出码 0 | `reports/agent-monitor/tests/run_golden-r6.log`（r6 复跑）；非完整 macOS GUI 构建 |
| 面板 UI 回归 harness | `bash tests/agent_monitor_ui/run.sh`（`PanelUIHarness.swift`） | 焦点模态断言通过；初始、设置弹层、来源详情弹层、禁用确认弹层时 `NSPanel` 与 hosting view 均保持 `620×680`；输出 `AgentMonitorPanelUIHarness: all assertions passed` | `tests/agent_monitor_ui/PanelUIHarness.swift`、`run.sh`、`reports/agent-monitor/tests/agent-monitor-ui-harness-r6.log`；离屏/进程内布局断言，不替代真实点击与远程双机验收 |
| arm64 App 构建 | 清空 `apps/macos/.build` 后执行 `MACOS_ARCH=arm64 SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r6-build-clang-cache-final bash scripts/build-macos.sh` | 退出码 0；干净全量重建 Rust release staticlib 与 Swift release App，`Build complete! (75.22秒)`，ad-hoc 签名；版本 `0.12.5` / build `1206` | `reports/agent-monitor/tests/macos-app-build.r6.log`；未使用完整 Xcode，不能作为正式归档/公证产物 |
| 本地安装与签名 | 将 `build/OpenUU.app` 覆盖安装至 `/Applications/OpenUU.app` 并核对 SHA-256、签名、架构与符号 | 两处均为 thin arm64；二进制 SHA-256 均为 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`；`codesign --verify --deep --strict` 通过；`nm -gU` 含 `_openuu_agent_approve_coding_grant`、`_openuu_agent_send_projection_snapshot_json`、`_openuu_agent_decode_projection_frame_json` | `reports/agent-monitor/tests/macos-app-install.r6.log`、`macos-app-verification.r6.log`；`Info.plist` 版本 `0.12.5` / build `1206` |
| 本机 ad-hoc 分发副本（非正式发布） | `hdiutil create` / `ditto` 打包 `build/dist/`；只读挂载 DMG 与解包 ZIP，核对包内 App 签名、二进制 SHA-256、符号与 DMG CRC | 当前 **r6**：`OpenUU-AgentMonitor-LiquidGlass-arm64-r6.dmg`（19M，SHA-256 `df8c26c0c9adc62021f4f2cd22f9b9f50778601bfed3f657ea225d9949e474c1`；CRC VALID）与 `OpenUU-AgentMonitor-LiquidGlass-arm64-r6.zip`（17M，SHA-256 `b4a5ee9c2b38faf87e9ed9a75ce92505c43f671d0f1ff1a21f1f6faedeaccf0b`）；包内 App 二进制均为 `1bd681ae…`、codesign 通过、arm64、含三个 Agent 导出符号 | `macos-dmg-r6-verify.log`、`macos-zip-r6-verify.log`、`build/dist/SHA256SUMS`、`SHA256SUMS.r6`；仅 arm64 ad-hoc、未公证，不是正式发布包。r5（二进制 `337de6f0…`、DMG `cc8a576e…`、ZIP `c3807696…`）、r4（`72e7eaaa…`）及更早均为历史候选 |
| r5 Coding 模式真实远控观察（历史） | 本机 r5 通过 OpenUU 原生远控连接用户提供的远端 Mac（Iroh 直连），点击设备卡“Coding 模式”；远端旧 r4 Host 20 秒超时后由用户手动批准 | 等待/超时后人工批准，设备卡变绿色“Coding 监控中”、面板“Host 已批准订阅…”，原远控仍在线 | `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` 与两张 r5 截图；仅证明旧 Host 人工批准路径 |
| r4 历史真实窗口/点击验收 | 在已安装 r4 App 上以真实鼠标事件执行 16 步操作，核对窗口列表与 front app | 13 项断言通过：干净启动 620×680；设置/开关/完成/确认/取消/来源详情全程 620×680 且可点击；按钮后无蓝色焦点框；面板内点击保持；外部点击关闭；状态项可重新打开并再次关闭 | `reports/compatibility/glass/r4-ui-acceptance-evidence.txt`、`2026-12-24-r4-*.png`；仅记录实测单机浅色序列，保留为历史 UI 基线；r5/r6 面板布局/样式未改动且 UI harness 复跑通过 |
| 功能提交与文档收口状态 | `git diff --check` 与状态审阅 | r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 已提交并推送至 `feat/agent-monitor-v0.6`，私有预发布 Release `agent-monitor-r6` 已创建；本地 `build/`、`target/` 属构建产物；本次六份文档同步改动将在后续收口提交中推送 | 无正式发布候选包或 Developer ID 签名产物；`openuu-web` 被 workspace 排除，未编译其新增字段兼容修改；用户明确要求的最小 Coding 入口例外见 `docs/ai/agent-monitor-boundary.md` §12 |

## 2. 阻断项

1. **正式归档与 universal 构建 `BLOCKED`**：本地 arm64 App 已通过 CLT SDK 覆盖编译链接；缺完整 Xcode 的归档/导出路径、`x86_64-apple-darwin` target 与双架构验证环境，不能产出正式 universal 候选包。
2. **x86_64 Rust 目标 `BLOCKED`**：仍缺 `x86_64-apple-darwin` target。
3. **签名/公证 `BLOCKED`**：当前仅为本地 ad-hoc 签名；未查询或使用 Keychain，未获 Developer ID/notarization 授权，不伪造发布签名或公证结果。
4. **隔离升级与回滚 `BLOCKED`**：本地 `/Applications/OpenUU.app` 安装、签名与启动实测已执行，但未在隔离测试账户验证与官方 v0.12.5 并存、跨版本升级/回滚、配置保留及撤销状态不复活。
5. **r6 双机端到端 `UNVERIFIED`**：r5 远端只读报告已验证自动授权链路（首连约 `0.524s`、重连约 `0.059s`），但当时任务投影 `tasks=0` 等且 `10:43:25` 出现未定位的 `EXC_BREAKPOINT/SIGTRAP`；r6 新增只读 Codex JSONL collector、Snapshot/Delta FFI 与 Swift 投影/通知/revoked 逻辑，但尚未在远端安装 r6 复测双机自动授权与真实任务进入本地面板。r5 旧 Host 人工批准现场仅作历史证据。
6. **真实验收前置缺失**：`COMPATQA`、`E2EQA`、`COST`、真实双机/远程安装/旧端/中继计量、深色/壁纸/多屏/辅助功能/完整 Liquid Glass 视觉与原功能回归均未验证；r6 本机只读采样、UI harness 与 16 组逻辑断言不替代真实双机/原远控/剪贴板/文件回归。`DIRECTONLY` 产品开关仍 `BLOCKED`；Codex 之外的 Orca/Claude/Antigravity 生产采集器与 waiting/failed 的稳定来源仍缺。
7. **候选发布边界**：r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU`，并已创建私有预发布 Release `agent-monitor-r6`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r6`，含 r6 DMG、ZIP、`SHA256SUMS.r6`）；本次文档同步改动将在后续收口提交中推送。当前未公开签名/公证、未替换原应用身份/更新源；`REL01`/`REL02` 不标记通过，正式 `PKG` 仍 `BLOCKED`。

## 3. 解除阻塞所需资源与步骤

1. 安装完整 Xcode 并补齐 `x86_64-apple-darwin` Rust target，生成并验证 universal 正式候选；保留当前 arm64 本地构建与安装证据。
2. 在隔离账户验证与官方 `v0.12.5` 并存、卸载、登录启动、配置保留、升级/回滚及原更新检查入口；撤销状态跨升级/回滚不复活。
3. 获取 Developer ID/notarization 授权并完成正式签名、公证与票据装订；在此之前相应发布断言保持 `UNVERIFIED`/`BLOCKED`。
4. 对正式候选包做敏感值扫描（密钥、私钥、测试凭据、任务/剪贴板正文）；当前本地 ad-hoc bundle 不能替代正式包扫描。
5. 在远端安装 r6 DMG 并复测两端 r6 自动授权与真实 Codex 会话投影进入本地面板；随后补远程安装/升级、原远控/剪贴板/文件、真实旧端、视觉/辅助功能与完整 E2E/COMPATQA 验收；同时排查 r5 远端 `EXC_BREAKPOINT` 根因。
6. 补上 Orca/Claude Code/Antigravity 生产只读采集器与 Codex app-server 只读协议（补足 waiting/failed 状态），在双机复测 Snapshot/Delta 任务展示与系统通知；验证 `revoked` 状态跨重连/重启及审批持久化/install 后入队失败原子性。
7. 只有补齐 universal、正式签名、隔离安装/升级/回滚、生产任务投影与真实 E2E/COMPATQA 证据后，才可重新评估 `PKG` 与 `MAC1`。

## 4. r6 当前变更与历史 r5/r4/r3/r2 基线

- **r6 任务投影闭环**：新增只读 `AgentMonitorCodexCollector`（扫描最近 Codex JSONL，64 KiB 增量、不完整行缓冲、超长 lifecycle 降级、只映射 `task_started/task_complete/turn_aborted` 为 `running/completed/cancelled`、running 停滞转 `stopped_unconfirmed`、64 条上限、SHA-256 假名、不上行正文/路径/提示词）；`openuu_agent_send_projection_snapshot_json` 严格白名单解析（枚举/数量/安全标签/64 KiB）、复用真实授权与有序 outbox；`openuu_agent_decode_projection_frame_json` 只接受 tag15/16 并严格 protobuf 解码；Swift `AgentMonitorProjectionWire` 严格解析并保留 Delta notifications，preferred 授权按 `id+revision` 精确命中且必须为有效 observer/未撤销/未过期，禁止回退 Host 授权；面板按任务有效性/授权/revision/可行动性过滤去重通知；撤销后进入不可重试 `revoked` 态（文案说明撤销记录保留、不自动恢复、原远控不受影响），当前无“解除撤销/重置授权”入口。Coding 自动授权 TOCTOU 修复为单一临界区锁内完成持久化/install/入队。
- **r6 验证证据**：`agent_channel_ffi` 22 passed、`openuu-core --lib agent` 21 passed、Swift 16 组、collector 9 passed、本机真实会话只读采样 23 tasks（22 completed / 1 running、`source_healthy=true`、`1.863s`、12813 bytes）、UI harness 通过、`run_golden.sh` 退出 0；r6 arm64 App `Build complete! (75.22秒)`（版本 0.12.5 / build 1206，binary `1bd681ae…`）已安装并打包 DMG（19M，`df8c26c0…`）/ZIP（17M，`b4a5ee9c…`），均含三个 Agent 导出符号，`codesign --verify --deep --strict` 通过。
- **r5 远端只读现场（历史）**：自动授权链路 `PASS`（首连约 0.524s、断线重连约 0.059s 自动更新 revision=3/active，未人工批准）；任务投影缺口确认（真实 Codex 会话退出后 `tasks=0` 等）；`10:43:25` 出现 `EXC_BREAKPOINT/SIGTRAP` 短暂断开，根因未查清；无访问密码/设备代码/PIN/会话正文入库。
- **Coding 模式**：用户要求在 OpenUU 原生远控连接成功后，在设备列表设备卡增加 Coding 模式按钮，点击后自动完成监控授权并启动监控。r5 在已连接设备卡操作区第二行增加 `Coding 模式`：校验已连接 `RemotePeerSession`、远端身份与 PIN，必要时自动启用监控；使用独立 Observer 发起 `coding-mode:<uuid>` 订阅；Host 收到订阅时调用新 FFI `openuu_agent_approve_coding_grant`，仅在 Host 本机、pending 存在、订阅 ID 为 coding 前缀、pending 设备 ID 与 Agent 逻辑对端一致且 `rt.active_session` 为 `HostInbound` 且 peer id 一致时，复用真实 `GrantEngine` 批准/持久化/install_grant/发送流程；不满足返回 `-6` 并保留 pending 人工批准入口。成功 tag13 后按钮变绿色“Coding 监控中”，点击打开监控面板；失败/20 秒超时显示错误与重试；断开原远控、删除设备、全部断开或关闭监控时停止对应 Observer。`SessionOrigin` 防止出站 Client 连接误触发 Host 自动批准；pending JSON 新增 `coding_mode` 字段。
- **最小边界例外**：原边界禁止修改 `WorkspaceMainView`；因用户明确要求设备卡入口，仅最小修改 `ManagedDeviceCardView`/`DeviceBookListView` 接入共享 `AgentMonitorEntryController` 的 Coding 状态与动作，不改 `SidebarTab`、导航、原页面结构或第二状态图标。详见 `docs/ai/agent-monitor-boundary.md` §12。
- **面板与历史 UI 修复**：r5/r6 未改变 Liquid Glass 样式；r4 的去蓝色焦点框、固定 620×680 设置面板、26pt 圆角裁切、global outside-click monitor、fresh-pref 默认监控，以及 r3/r2 的菜单/激活行为全部保留。r4 的 13 项真实点击断言仅作为历史 UI 基线；r6 重新通过 UI harness 与 16 组独立 Swift 逻辑测试，但未重跑 r4 的整套真实鼠标点击流程。
- **历史 r3/r2/r1**：r3 修复圆角外直角与面板外点击关闭；r2 修复 fresh install 默认启用与 in-family 激活；r1 为初始 Liquid Glass 与 FFI 接线基线。相关旧包、截图与日志保留为历史，不再作为最新候选。
- **验收边界**：r5 远端自动授权现场只证明 r5 自动授权链路；r5 旧 Host 人工批准现场只证明旧 Host 手动批准后 Coding 订阅被接受且原远控仍存活；r6 证据只覆盖本机只读采样、逻辑/回环/UI harness 与本地构建安装打包；不证明 r6 双机端到端、真实任务面板、完整视觉/辅助功能或正式发布。`MAC1` 仍未通过。
