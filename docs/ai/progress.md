# Agent Monitor · OpenUU v0.6 进展

- 最近更新：2026-12-24（UTC）
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 本地二开分支：`feat/agent-monitor-v0.6`
- 固定基线 / 历史与最新候选：固定基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 投影功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（私有 Release `agent-monitor-r6`）、r7 修复提交 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb`（Release `agent-monitor-r7`）、r8 提交 `67f94d298cc085f96f30f5e58c82a69c5fa59ba9`（Release `agent-monitor-r8`）、r9 提交 `879775bede96c26103daa9aef39316a5b98326e2`（Release `agent-monitor-r9`）与 r10 提交 `853f55e98041994ef31f92b9ac371db37bfcc370`（Release `agent-monitor-r10`）保留为历史证据；**r11 为当前候选**（2026-12-24）：功能提交 `86b2afbc1787a80adb80b320169ae09fc598d105` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，并创建私有预发布 Release `agent-monitor-r11`（tag `agent-monitor-r11`，`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r11`，target commit `86b2afbc1787a80adb80b320169ae09fc598d105`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`，publishedAt `2026-12-24T15:18:40Z`）。版本 `0.12.5` / build `1211`，本机 arm64 ad-hoc；本批 r11 文档同步随收口提交推送，不覆盖 `main`。
- 最新可测候选：**r11（私有预发布候选，Release `agent-monitor-r11`）** `build/dist/OpenUU-AgentMonitor-LiquidGlass-arm64-r11.dmg`（App 版本 `0.12.5` / build `1211`；binary SHA-256 `04f2df172ca7f9086296db466b07d2bea064f6f31ae33ec9bcdbbea8ce7a1c92`；DMG SHA-256 `dd633e6bc3c9f2863767aa66c7efdf67654a047981d6a2702a1622afa4854ab7`；配套 ZIP SHA-256 `03a9caea491d90ce9daaa7a37418c4ff127416e3443101d1fa8bdc718ac62fa6`；本机 arm64 ad-hoc 构建/安装/启动冒烟/打包校验；GitHub 已上传并验证 DMG size `21245729` / digest `sha256:dd633e6bc3c9f2863767aa66c7efdf67654a047981d6a2702a1622afa4854ab7` / state `uploaded`、ZIP size `18483589` / digest `sha256:03a9caea491d90ce9daaa7a37418c4ff127416e3443101d1fa8bdc718ac62fa6` / state `uploaded`、`SHA256SUMS.r11` size `224` / digest `sha256:a0374e429cc6af576d30e23bc2e5377067fbad85746713aad097d1a1519c6688` / state `uploaded`）。**r10（历史）** `OpenUU-AgentMonitor-LiquidGlass-arm64-r10.dmg`（0.12.5 / build 1210，binary `67840185…`、DMG `5aa0659a…`、ZIP `a7d99702…`）与 r9 及更早包均已作废，仅保留为历史证据与 r5/r6 远端现场基线。
- 当前环境：macOS 27.3（26C62）arm64；Rust/Cargo 1.96.0；Apple Swift 6.4.4（仅 Command Line Tools，用 `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` 可完成 arm64 App 构建）；无完整 Xcode、无 `x86_64-apple-darwin` target、无 Developer ID/公证资源；本机 r11 arm64 ad-hoc App 已构建（`Build complete! (68.29秒)`）、安装并以 build 1211 启动冒烟通过；`cargo fmt --check` 因 rustfmt 未安装未执行。
- 资源边界：无两端 r11 的隔离双机、无未修改 v0.12.5 旧端、无带标签中继计量环境、无 .NET 8/Windows/WSL；用户远端只读报告提供 r5 双机现场：自动授权链路已观察通过，但真实 Codex 会话没有上行到本地（r5 任务投影缺口），这是 r6 增加只读 Codex JSONL 采集与 Snapshot/Delta FFI/投影解码的直接原因。r7 现场定位到“r6 安装后本机进程仍是旧二进制”的部署/运行态问题；r9 修复 Codex 项目/会话名、任务层级与四类远控快捷入口；r10 增加任务“全部”选项与安全元数据就绪提示；r11 全量接入 9 个新只读工具与 6 个 Hook 来源及标题授权，但仍未完成真实双机/真实工具运行态验收。未读取真实宿主、会话、剪贴板、凭据或私钥；报告与日志不含访问密码、设备代码、token、完整路径、提示词或会话正文。
- 证据口径：`PASS` 表示离线逻辑、回放、本机回环、独立 Swift 断言、r11 最新 Rust 定向测试、本机 arm64 App 构建/安装/打包/启动冒烟、明确标注的 r5 现场路径，或 r6/r7 本机真实 Codex JSONL 只读采样；真实双机 13 来源、真实九个工具/六个 Hook 运行态触发与厂商版本/schema、真实远程审批、真实中继/计量、完整 Liquid Glass/深色与高细节壁纸/多屏/辅助功能人工视觉与正式签名发布不由此通过，继续标 `UNVERIFIED` 或 `BLOCKED`。r4 的本机浅色实窗口真实点击证据（固定 620x680、设置/确认/来源详情可点击、无蓝色焦点框、圆角裁切、外部点击/状态图标开关）保留为历史 UI 基线；r5/r6/r7/r8/r9/r10 的历史本地验证、采样与发布保留为历史证据。**r11 本地验证为 Entry 21 组、Approval 7 组、LocalAdapters 1391/0、ExtendedAdapters 9/0、MultiSourceCollector 2/0、Hook 13/0、collector 10/0、metadata 6/0、UI harness 16 状态（均 620×680 且焦点模态通过）、arm64 构建/安装/启动冒烟与 DMG/ZIP 校验；真实双机 13 来源与真实标题、真实 9 工具/6 Hook 触发、真实远程审批、正式 Developer ID 签名/公证、完整视觉/辅助功能/旧端/中继计量仍 `UNVERIFIED`**。
- 计数口径：r11 当前候选 `AgentMonitorEntryTests` **21 组**（含 `r11 13-source wire & CLI active sessions`）、`AgentMonitorApprovalTests` **7 组**、`AgentMonitorLocalAdaptersTests` **1391 passed / 0 failed**、`AgentMonitorExtendedAdaptersTests` **9 passed / 0 failed**、`AgentMonitorMultiSourceCollectorTests` **2 passed / 0 failed（116 assertions）**、`AgentMonitorHookTests` **13 passed / 0 failed**、`AgentMonitorCodexCollectorTests` **10 passed / 0 failed**、`AgentMonitorCodexMetadataTests` **6 passed / 0 failed**；面板 UI harness **16 状态**（均 `620×680` 且焦点模态断言通过，新增 `hook config`、`hook confirmation`、`hierarchy ended viewed`、`controlled hosts sources` 等）；完整 arm64 App 构建 `Build complete! (68.29秒)`（0.12.5 / build 1211，binary size `49218256` bytes，binary SHA-256 `04f2df172ca7f9086296db466b07d2bea064f6f31ae33ec9bcdbbea8ce7a1c92`）并完成本机安装、签名校验、24 个 Agent 导出符号核对、启动冒烟（pid `22839`）与 DMG/ZIP 校验。Rust 本轮最新：`agent-monitor --lib` **28 passed / 0 failed**、`agent-providers` **57 unit + 10 integration = 67 passed / 0 failed**、`openuu-core --lib agent` **35 passed / 0 failed（182 filtered）**、`agent_channel_ffi` **24 passed / 0 failed**；r8/r6/r5/r4 计数仅作历史基线，不混算为 r11 增量。`reports/implementation/README.md`、`reports/agent-monitor/status/README.md`、`reports/compatibility/README.md`、`reports/package/README.md`、`reports/acceptance/e2e/README.md`、`reports/M1.md` 等汇总与本文件口径一致，如有差异以原始日志为准。
- 报告说明：`reports/acceptance/e2e/README.md`、`reports/package/README.md`、`reports/M1.md` 均已存在；本文件仅引用这些并行维护的报告，不自行改写它们

## 0. r11 多 Agent 元数据与只读采集（2026-12-24 UTC；用户五项已确认并全量实施）

- **用户需求**：调研 ZCode、MiniMax Code、Kimi Code、Cursor、DSH（DeepSeek Harness）、WorkBuddy、CodeBuddy、TRAE、T3 Code 如何获取项目名、会话名、任务状态，并做进项目；先出方案，随后明确要求全量做。
- **方案与调研**：`docs/ai/agent-monitor-multi-agent-plan.md` 保留完整九工具字段/状态映射/实时方案/置信度/风险；调研方式为本机只读检查（仅目录/文件名/SQLite schema/字段名/枚举/计数）+ 官方仓库与文档静态核查，未读取或输出提示词、会话正文、工具参数/输出、凭证。本机证据：ZCode 4.2.1、MiniMax Code 3.1.27、WorkBuddy 5.13.2、Cursor 3.35.19（实际路径 `/Applications/Grok Build.app`）、TRAE CN 残留（IDE 1.0.33 元数据）；CodeBuddy CLI/Kimi/DSH/T3 本机未安装，仅官方源码/文档证据。
- **用户确认口径（已按此实施）**：1）原生优先 + 内部只读降级；2）由用户在 OpenUU 内显式确认后自动备份、合并写入或卸载还原只读 Hook 配置；3）9 个新增工具全量做；4）CLI-only 工具接受“最近 15 分钟存在活跃会话 → 显示为已启动（活跃会话）”，仅安装不算；5）由用户在 OpenUU 内显式授权读取各工具 UI 显示标题字段（可能由首条 prompt 自动生成，但只读标题字段，不读正文/提示词/工具输入输出/凭证/完整路径），并提供“隐藏会话标题”开关；未授权或隐藏时降级为仅显示用户显式命名标题。
- **实现结果**：13 来源固定顺序 `codex, orca, claude, antigravity, zcode, minimax_code, kimi_code, cursor, deepseek_harness, workbuddy, codebuddy, trae, t3_code`，source mask `0x1FFF`、scope 上限 32；新增 9 个只读 Adapter 与每 2 秒聚合、单源失败隔离的 `AgentMonitorMultiSourceCollector`；6 个来源的只读 Hook 安装器/卸载还原/备份与 `--agent-monitor-hook <source>` 静默桥接；安全标题授权/隐藏与隐私边界。详见 §1.0-r11。
- **未验证**：真实双机 13 来源、真实 9 工具与 6 Hook 运行态触发、真实厂商版本/schema、真实远程审批、真实标题显示与完整视觉/辅助功能仍 `UNVERIFIED`；本机夹具/只读实库/隐私哨兵/离屏 UI 与 arm64 构建冒烟不替代真实双机验收。

## 1. 最新验证结果与合并结论

### 1.0-r11 r11 候选交付（2026-12-24 UTC；已推送并创建私有预发布 Release）

- **发布状态**：r11 功能提交 `86b2afbc1787a80adb80b320169ae09fc598d105` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，tag `agent-monitor-r11` 指向该提交，并创建私有预发布 Release `agent-monitor-r11`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r11`，target commit `86b2afbc1787a80adb80b320169ae09fc598d105`；仓库 `isPrivate=true`、Release `isPrerelease=true`、`isDraft=false`、publishedAt `2026-12-24T15:18:40Z`）。GitHub 已验证三资产为 `uploaded`：DMG size `21245729` / digest `sha256:dd633e6bc3c9f2863767aa66c7efdf67654a047981d6a2702a1622afa4854ab7`、ZIP size `18483589` / digest `sha256:03a9caea491d90ce9daaa7a37418c4ff127416e3443101d1fa8bdc718ac62fa6`、`SHA256SUMS.r11` size `224` / digest `sha256:a0374e429cc6af576d30e23bc2e5377067fbad85746713aad097d1a1519c6688`；`build/dist/SHA256SUMS.r11` 自身 SHA-256 为 `a0374e429cc6af576d30e23bc2e5377067fbad85746713aad097d1a1519c6688`。r10 提交 `853f55e98041994ef31f92b9ac371db37bfcc370` 与 Release `agent-monitor-r10`、r9/r8/r7/r6 及更早提交与 Release 保留为历史证据；本批 r11 文档同步随收口提交推送，不覆盖 `main`。
- **用户确认的五项口径（已全量实现）**：1）原生优先 + 内部只读降级；2）在 OpenUU 内由用户明确确认后自动备份、原子合并写入、幂等安装与卸载还原只读 Hook 配置；3）9 个新增工具全量做；4）CLI-only 工具接受“最近 15 分钟存在活跃会话 → 显示为已启动（活跃会话）”，仅安装 CLI 不算；5）在 OpenUU 内由用户显式授权读取各工具 UI 显示标题字段（可能由首条 prompt 自动生成，但只读标题字段，不读正文/提示词/工具输入输出/凭证/完整路径），并提供“隐藏会话标题”开关；未授权或隐藏时不打开/不求值标题列，仅显示用户显式命名标题。
- **13 来源 wire / Rust / UI**：固定顺序 `codex, orca, claude, antigravity, zcode, minimax_code, kimi_code, cursor, deepseek_harness, workbuddy, codebuddy, trae, t3_code`；Source mask `0x1FFF`、scope 上限 32；proto、FFI、transport、provider registry、Swift 模型与来源 UI 全量扩展。新增 9 个只读 Adapter：ZCode、MiniMax Code、Kimi Code、Cursor、DeepSeek Harness、WorkBuddy、CodeBuddy、TRAE、T3 Code；`AgentMonitorMultiSourceCollector` 每 2 秒聚合，单源失败隔离，健康/覆盖/置信度如实上报；未授权或隐藏时 SQLite/UI 标题列不读取、Cursor 不打开 `conversation-search.db`，已补 SQLite authorizer 与隐私哨兵测试。
- **原生优先 + 只读降级**：各工具优先读取其原生事件/Hook/投影；不可用时使用 SQLite/JSON/投影缓存白名单列与固定查询降级，并保留 schema/版本门禁、Top-N 与最近更新时间排序、陈旧活动校正（不虚报运行/完成/失败）；DSH 不支持 schema 即降级，不借 `record != nil` 绕过；Kimi/CodeBuddy/T3 按最近更新时间取 Top-N；T3 合并最新 run 时间并避免 SQL 提前截断漏掉活跃线程；辅助 SQLite 查询均带 `LIMIT`。
- **CLI-only 活跃会话**：Kimi Code、DeepSeek Harness、CodeBuddy、T3 Code 在最近 15 分钟存在活跃会话时显示“已启动（活跃会话）”，仅安装不算；GUI 工具仍按被控端 OpenUU 运行应用列表判定。
- **只读 Hook 配置与桥接**：支持 6 个来源并在 UI 明确确认后备份/原子合并/幂等安装/卸载还原、保留第三方配置，不修改 Claude/Codex 配置：ZCode `~/.zcode/cli/config.json`（`SessionStart, UserPromptSubmit, PermissionRequest, Stop`）、MiniMax `~/.minimax/hooks.json`（`SessionStart, SessionEnd, UserPromptSubmit, Stop, SubagentStart, SubagentStop`）、Kimi `~/.kimi-code/config.toml`、Cursor `~/.cursor/hooks.json`、TRAE CN `~/.trae-cn/hooks.json`、CodeBuddy `~/.codebuddy/settings.json`（`SessionStart, UserPromptSubmit, PermissionRequest, Stop, StopFailure, SessionEnd`）。`--agent-monitor-hook <source>` 固定静默退出 0；桥接改为顶层字节级 JSON 白名单扫描（未知嵌套字段只跳过、不物化整行），来源感知状态映射；CodeBuddy `Notification` 不驱动状态，CodeBuddy 默认/未确认 `Stop` 与 Cursor 未知 `stop.status` 降级为 `stopped_unconfirmed`；`taskID/turnID/projectAlias/sessionAlias` 在本地→Hook→过期回退中保持稳定。
- **独立复核**：最终只读复核确认未发现仍存在的问题；已修复 Hook metadata hint 缺失导致身份抖动、未授权/隐藏仍读取标题列、CodeBuddy 整行 JSON 物化、CodeBuddy 使用首事件时间导致活跃会话提前过期、Kimi/CodeBuddy/T3 Top-N 排序、T3 最新 run 时间与 SQL 截断、DSH schema 门禁绕过、Hook 桥接整条 stdin 反序列化、CodeBuddy/Cursor 状态语义过宽、ZCode/CodeBuddy Hook 事件不完整与若干 SQLite 查询无 `LIMIT`。
- **r11 最新测试与构建**：Swift debug 全量 `Build complete! (4.91秒)`；`AgentMonitorEntryTests` **21 组**（含 `r11 13-source wire & CLI active sessions`）、`AgentMonitorApprovalTests` **7 组**（Unix socket 用例在沙箱外执行）、`AgentMonitorLocalAdaptersTests` **1391 passed / 0 failed**、`AgentMonitorExtendedAdaptersTests` **9 passed / 0 failed**、`AgentMonitorMultiSourceCollectorTests` **2 passed / 0 failed（116 assertions）**、`AgentMonitorHookTests` **13 passed / 0 failed**、`AgentMonitorCodexCollectorTests` **10 passed / 0 failed**、`AgentMonitorCodexMetadataTests` **6 passed / 0 failed**；UI harness **16 状态**均 `620×680` 且 `focus modality: all assertions passed`（含 `hook config`、`hook confirmation`、`hierarchy ended viewed`、`controlled hosts sources` 等）；`git diff --check` 通过。Rust 最新：`agent-monitor --lib` **28 passed / 0 failed**、`agent-providers` **57 unit + 10 integration = 67 passed / 0 failed**、`openuu-core --lib agent` **35 passed / 0 failed（182 filtered）**、`agent_channel_ffi` **24 passed / 0 failed**；`cargo fmt --check` 因 rustfmt 未安装未执行。完整 arm64 App 构建 `Build complete! (68.29秒)`、版本 `0.12.5` / build `1211`，binary size `49218256` bytes、SHA-256 `04f2df172ca7f9086296db466b07d2bea064f6f31ae33ec9bcdbbea8ce7a1c92`；`/Applications/OpenUU.app` 与 `build/OpenUU.app` binary SHA 一致，`codesign --verify --deep --strict` 通过、arm64、`nm -gU` 24 个 Agent 符号；启动冒烟 pid `22839`，日志 `launched version=v0.12.5 build=1211 multiHost=true scheme=main fps=45`、`runtime_started`、`approval_bridge_listening`；DMG `hdiutil verify` VALID、ZIP `unzip -t` 无错，包内版本/签名/符号/二进制与安装版一致；Hook CLI 合成输入冒烟 `hook_cli_exit=0 stdout_bytes=0 stderr_bytes=0 spool_exists=true privacy_check=PASS`。
- **仍为 UNVERIFIED**：真实隔离双机端到端；真实 9 个新增工具与 6 个 Hook 运行态触发及真实厂商版本/schema；真实远程审批与真实任务投影；真实双机 13 来源、标题授权/隐藏与 CLI 活跃会话判定；真实中继计量、正式 Developer ID 签名/公证、universal、完整视觉/辅助功能、旧端互操作、远程安装/升级/回滚。逻辑断言、SQLite 夹具、隐私哨兵、16 状态离屏 UI harness、本机 arm64 构建/安装/启动冒烟与私有 Release 均不得写成真实双机或真实工具验收。
- **证据日志**：`reports/agent-monitor/tests/local-adapters-r11.log`、`extended-adapters-r11.log`、`multisource-collector-r11.log`、`hook-bridge-r11.log`、`hook-cli-smoke-r11.log`、`swift-agent-monitor-entry.r11.log`、`swift-agent-monitor-approval.r11.log`、`codex-collector-r11.log`、`codex-metadata-r11.log`、`agent-monitor-ui-harness.r11.log`、`macos-app-build.r11.log`、`macos-app-install.r11.log`、`macos-app-launch.r11.log`、`macos-app-verification.r11.log`、`macos-package-r11-verify.log`、`github-release-r11-verify.log`、`agent-monitor-r11.log`、`agent-providers-r11.log`、`openuu-core-agent-lib-r11.log`、`agent-channel-ffi-r11.log`、`build/dist/SHA256SUMS.r11`。

### 1.0-r10 r10 历史候选交付（2026-12-24 UTC；已推送并创建私有预发布 Release；保留为历史证据）

- **发布状态**：r10 功能提交 `853f55e98041994ef31f92b9ac371db37bfcc370` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，并创建私有预发布 Release `agent-monitor-r10`（tag `agent-monitor-r10`，`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r10`，target commit `853f55e98041994ef31f92b9ac371db37bfcc370`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`，publishedAt `2026-12-24T10:36:15Z`）。GitHub 已验证 assets 为 `uploaded`：DMG size `20852430` / digest `sha256:5aa0659a55e764f1bdec7bbc036f8faa878a41e67a28682b8dfe233b563d709b`、ZIP size `18150219` / digest `sha256:a7d9970293e19203c5009b43f66053c2cd70d5d8a3eb873f18cb4ec889a80963`、`SHA256SUMS.r10` size `224` / digest `sha256:0e46e6b171a9bf19c2b1dc1b28af39d423984f16af31bee3c44a1d9d6c9f7aa6`。r9 提交 `879775bede96c26103daa9aef39316a5b98326e2` 与 Release `agent-monitor-r9`、r8 提交 `67f94d298cc085f96f30f5e58c82a69c5fa59ba9` 与 Release `agent-monitor-r8`、r7 提交 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb` 与 Release `agent-monitor-r7`、r6 提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 与 Release `agent-monitor-r6` 保留为历史证据；本批 r10 文档同步随收口提交推送。
- **用户最新需求**：1）coding agent 任务列表增加“全部”选项；2）排查为什么项目名和会话名仍未正确获取。用户给出的本机当前现场为项目名 `yc`、会话名 `推进 Agent Monitor 实现与验收`。
- **本机 Codex 名称获取分析**：
  - 只读数据库：`~/.codex/state_5.sqlite`。当前会话所在 thread 的显式 `name=推进 Agent Monitor 实现与验收`、`cwd=/Volumes/wjyp/yc`、`project_id=NULL`、`thread_source=user`；项目名通过 `projects` 与 `project_roots` 的最长根路径匹配 `/Volumes/wjyp/yc` 解析为 `yc`。
  - 本机只读脚本输出：`recent=24 projectLabels=24 taskLabels=24`，以及 `current-project=yc current-task=推进 Agent Monitor 实现与验收`（见 `reports/agent-monitor/tests/codex-metadata-local-r10.log`）。说明 r9/r10 的 SQLite 解析逻辑在当前库上可用，名称为空并非解析失败。
  - 旧 UI 仍显示匿名别名的直接原因是本机旧 observer 授权 grant revision 8 为 active，但 scopes 仅为 `["antigravity","claude","codex","orca","status.read"]`，缺少 `metadata.read`，且来自旧握手/旧对端能力协商。r10 检测到该状态后会明确提示缺 scope 或缺安全元数据能力，不再静默显示匿名结果；两端都升级并彻底退出旧进程、重新连接/重建订阅后才会重新协商 `metadata.read`。
- **r10 实现**：
  - `AgentMonitorTaskGroup` 新增 `.all`（“全部”），顺序为 `全部、待处理、异常、运行中、已结束`；`groupCounts` 在任务层级页按当前选中的 Host + Coding Agent 范围统计，根列表仍统计全局；`visibleTasks`、`hierarchyTasks`、选择保持与自动补选支持 `.all`；`.all` 排序将等待审批任务置顶，其余按更新时间降序；发送/处理/查看后的亮点消除与既有分组规则保留。
  - 元数据就绪诊断：`AgentMonitorPanelModel.observerNegotiatedSafeMetadata` 与 `observerAllowsSafeMetadata` 分别判断是否协商安全元数据能力及授权是否包含 `metadata.read`；`AgentMonitorRuntimeCoordinator` 在 Host 批准订阅后，缺能力时提示将远端 Host 升级并彻底重启重连，已协商但缺 scope 时提示授权缺少 `metadata.read` 并核对 Host 授权范围。
  - 构建号提升至 build `1210`；保持 Liquid Glass、固定 620×680、无蓝色焦点框、外部点击关闭与既有交互行为。
- **r10 验证证据**：独立 `AgentMonitorEntryTests` **20 组**（新增 `.all` 为第一项、全局/按 Host+Agent 计数、搜索/来源/未读过滤、等待审批置顶、选择保持与自动补选断言）、`AgentMonitorApprovalTests` **7 组**、`AgentMonitorCodexCollectorTests` **10 passed / 0 failed**、`AgentMonitorCodexMetadataTests` **6 passed / 0 failed**、`AgentMonitorCodexMetadata` 本机只读核对日志通过；UI harness **14 状态**（新增 `hierarchy tasks all`）全部通过，均 `620×680` 且 `focus modality: all assertions passed`。完整 arm64 App `Build complete! (48.80秒)`、版本 `0.12.5` / build `1210`；安装版与 `build/OpenUU.app` binary SHA-256 均为 `678401851370457b73b8db0ec919cc7232c0262137f715c16d07f59ff8cf8abc`，`codesign --verify --deep --strict` 通过、arm64、Agent 导出符号核对通过（含审批/授权与投影解码入口）；启动日志确认 `launched version=v0.12.5 build=1210`、`runtime_started`、`approval_bridge_listening`；DMG 20852430 bytes SHA-256 `5aa0659a55e764f1bdec7bbc036f8faa878a41e67a28682b8dfe233b563d709b`（`hdiutil verify` VALID）、ZIP 18150219 bytes SHA-256 `a7d9970293e19203c5009b43f66053c2cd70d5d8a3eb873f18cb4ec889a80963`（`unzip -t` 无错），`SHA256SUMS.r10` 校验 OK。本轮未取得独立 adversarial review 结论，不作为审查通过声明。Rust 本轮未改：r8 Cargo 基线 `agent-monitor --lib` 27、`openuu-core --lib agent` 31（182 filtered）、`agent_channel_ffi` 24 仅作历史基线，r10 release staticlib 已重新编译链接。
- **仍为 UNVERIFIED**：两端 r10 真实双机中“全部”选项与真实任务；两端重新连接/重建订阅后 `metadata.read` 重协商及真实项目/会话名显示；真实打开/关闭各 Agent 后本地面板与来源页实时变化；四类快捷按钮真实打开远端整台桌面/单应用；未保存密码提示；真实双机 Coding 自动授权；真实 Codex `PermissionRequest` Hook 完整远程审批；真实任务投影进入面板；正式 Developer ID 签名/公证、universal、远程安装/升级/回滚、旧端互操作、真实四来源与真实中继计量、完整视觉/辅助功能。逻辑断言、14 状态离屏 UI harness 与本地打包均不得写成真实双机验收。
- **证据日志**：`reports/agent-monitor/tests/swift-agent-monitor-entry.r10.log`、`swift-agent-monitor-approval.r10.log`、`codex-collector-r10.log`、`codex-metadata-r10.log`、`codex-metadata-local-r10.log`、`agent-monitor-ui-harness.r10.log`、`macos-app-build.r10.log`、`macos-app-install.r10.log`、`macos-app-launch.r10.log`、`macos-app-verification.r10.log`、`macos-package-r10-verify.log`、`github-release-r10-verify.log`、`build/dist/SHA256SUMS.r10`。

### 1.0-r9 r9 历史候选交付（2026-12-24 UTC；已推送并创建私有预发布 Release；保留为历史证据）

- **发布状态**：r9 功能提交 `879775bede96c26103daa9aef39316a5b98326e2` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，并创建私有预发布 Release `agent-monitor-r9`（tag `agent-monitor-r9`，`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r9`，target commit `879775bede96c26103daa9aef39316a5b98326e2`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`，publishedAt `2026-12-24T09:43:03Z`）。GitHub 已验证 assets 为 `uploaded`：DMG size `20851603` / digest `sha256:6d07f792db41f61fc3c96551d580ec9cc3944b01ab54760fede00cd5a2ac37a4`、ZIP size `18148463` / digest `sha256:2d9c66776f7e27495dcf5f16513941fb7552d371ee4dd25094832f681c8eb6c3`、`SHA256SUMS.r9` size `222` / digest `sha256:49f4d81a0757ab9f7d5318860e7930951da207468a0ef3eb9b8a94ac07320d66`。r8 提交 `67f94d298cc085f96f30f5e58c82a69c5fa59ba9` 与 Release `agent-monitor-r8`、r7 提交 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb` 与 Release `agent-monitor-r7`、r6 提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 与 Release `agent-monitor-r6` 保留为历史证据；r9 历史记录随本批 r10 文档同步提交。
- **用户最新需求**：1）任务列表按“项目 → 会话 → 任务”层级展示 Codex 项目名/会话名，不再只显示会话 ID 或裸任务；2）被控端层级每个被控端下方增加“连接整台桌面”按钮；3）coding agent 列表右侧被控端名字右方增加“连接整台电脑”按钮，已启动的 coding agent 每行右侧增加“打开此应用”按钮；4）coding agent 任务列表顶部增加“打开此应用”按钮；四类按钮对应 OpenUU 原生打开整台电脑桌面及单独获取远程应用功能，点击后直接触发。
- **r9 实现**：
  - 项目/会话名：`AgentMonitorCodexMetadata` 显式 `threads.name` 优先；`project_id → projects.name` 优先，否则最长 project root → cwd basename；仅 `thread_source=subagent` 且无显式名时回退 `agent_nickname → agent_role`；标签清洗与校验对齐；不再回退 `threads.title` 或提示词内容；只读 SQLite 并兼容旧 schema。本机只读核对 `recent=24 projectLabels=24 taskLabels=19`；当前 Codex 库无独立 worktree 字段，不伪造 worktree ID。
  - 层级：任务列表改为可折叠“项目 → 会话 → 任务”层级，保留待处理黄点/进行中绿点/已结束红点与查看/处理消除规则。
  - 远控快捷按钮：复用 `AppState/RemotePeerSession` 原生 `openFullDesktop()`、`openApp()`、`openAppByBundleID()`、`connectDevice(autoOpenDesktop: true)`；被控端卡“连接整台桌面”、Agent 列表主机名右侧“连接整台电脑”、已启动 Agent 行右侧及任务页顶部“打开此应用”；成功触发后关闭监控面板，失败保留面板并显示 error banner；未保存密码时唤起主窗口处理密码提示；保持 Liquid Glass、固定 620×680、无蓝色焦点框、外部点击关闭与既有辅助功能行为。
- **r9 验证证据**：独立 `AgentMonitorEntryTests` **20 组**（新增 `remote open actions for desktop and running app`，覆盖 hostDeviceID、preferred running app、installed-only 过滤、桌面/应用 handler 成功/失败/缺失、断线清理与源码接线）；`AgentMonitorApprovalTests` **7 组**（Unix socket 测试需在沙箱外运行）；`AgentMonitorCodexCollectorTests` **10 passed / 0 failed**；`AgentMonitorCodexMetadataTests` **6 passed / 0 failed**（新增显式 project 关联、subagent nickname/role 回退）；UI harness **13 状态**（新增 `hierarchy tasks running`）全部通过，均 `620×680` 且 `focus modality: all assertions passed`。完整 arm64 App `Build complete! (64.62秒)`、版本 `0.12.5` / build `1209`；安装版与 `build/OpenUU.app` binary SHA-256 均为 `944843336a609b6d46c4eb91a44afa2a82d681a51855dd1c2c5da3c90dca48f7`，`codesign --verify --deep --strict` 通过、arm64、`nm` 匹配 14 个 Agent 相关符号（含审批/授权与投影解码入口）；启动日志确认 `launched version=v0.12.5 build=1209`、`runtime_started`、`approval_bridge_listening`；DMG 20M `6d07f792db41f61fc3c96551d580ec9cc3944b01ab54760fede00cd5a2ac37a4`（`hdiutil verify` VALID）、ZIP 17M `2d9c66776f7e27495dcf5f16513941fb7552d371ee4dd25094832f681c8eb6c3`（`unzip -t` 无错），包内版本/签名/符号与安装版一致，`SHA256SUMS.r9` 校验 OK。独立代码审查无阻断/高严重度问题（低风险边界：真实 `AppState/RemotePeerSession` 状态逻辑需双机实测；同名项目按安全显示名归并）。Rust 本轮未改：r8 Cargo 原始日志 `agent-monitor --lib` 27、`openuu-core --lib agent` 31（182 filtered）、`agent_channel_ffi` 24 仅作历史基线，r9 release staticlib 已重新编译链接，不宣称新的 Rust 测试计数。
- **仍为 UNVERIFIED**：两端 r9 真实打开/关闭各 Agent 后本地面板实时变化；四类快捷按钮真实打开远端整台桌面/单应用；未保存密码提示；两端重新连接/重建订阅后 `metadata.read` 重协商（当前本机旧授权 grant 曾缺 `metadata.read`，属旧握手/旧对端协商）与真实项目/会话名显示；真实双机 Coding 自动授权；真实 Codex `PermissionRequest` Hook 完整远程审批；真实任务投影进入面板；正式 Developer ID 签名/公证、universal、远程安装/升级/回滚、旧端互操作、真实四来源与真实中继计量、完整视觉/辅助功能。逻辑断言、离屏 UI harness 与本地打包均不得写成真实双机验收。
- **证据日志**：`reports/agent-monitor/tests/swift-agent-monitor-entry.r9.log`、`swift-agent-monitor-approval.r9.log`、`codex-collector-r9.log`、`codex-metadata-r9.log`、`agent-monitor-ui-harness.r9.log`、`macos-app-build.r9.log`、`macos-app-install.r9.log`、`macos-app-launch.r9.log`、`macos-app-verification.r9.log`、`macos-package-r9-verify.log`、`github-release-r9-verify.log`、`build/dist/SHA256SUMS.r9`。

### 1.0-r8 r8 历史候选交付（2026-12-24 UTC；已推送并创建私有预发布 Release；保留为历史证据）

- **发布状态**：r8 功能提交 `67f94d298cc085f96f30f5e58c82a69c5fa59ba9` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，并已创建私有预发布 Release `agent-monitor-r8`（tag `agent-monitor-r8`，链接 `https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r8`，目标分支 `feat/agent-monitor-v0.6`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`）。GitHub 已验证 assets 为 `uploaded`：DMG size `20686993` / digest `sha256:a1399abe15e7206f59f63fb51a2fe76031edef6fc042d9f36133a9f0b2e96ca8`、ZIP size `18073430` / digest `sha256:c0a14473c41f5cdf89b6300ed11f7a3ae048175648752a5d3220d0cb91883d9d`、`SHA256SUMS.r8` size `222`。此前 r7 六份文档同步提交 `3fdf81ca018a52257cc4254d23065dfd1c3154ee` 亦已一并推送。r7 提交 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb` 与 Release `agent-monitor-r7`、r6 提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 与 Release `agent-monitor-r6` 保留为历史证据，不覆盖、不重写；本批 r8 文档同步随收口提交推送。
- **用户最新需求**：被控端打开应用即视为该 Coding Agent 已启动，依据 OpenUU 运行应用列表识别；已安装未运行（`is_installed_only=true`）忽略；关闭应用后从 Agent 列表消失。
- **r8 实现**：
  - `AgentMonitorRunningAppClassifier` 按真实 bundle 分类：Codex `com.openai.codex`、Claude `com.anthropic.claudefordesktop`、Claude Magpie `ai.usemagpie.claude-desktop`、Orca `com.stablyai.orca`、Antigravity `com.google.antigravity`；使用精确 ID/限定前缀并收窄子串匹配（仅 Claude 保留 `claudecode`/`claude.code`/`claude-code` 等窄变体，避免泛化子串误识别），`isInstalledOnly=true` 一律忽略。
  - 运行应用列表新增 `AppSummary.is_installed_only`（proto field 6，旧端缺省 false 兼容）；Host 在 `NSWorkspace` 应用启动/终止通知后推送最新运行列表；`list_apps_resp` 仅在连接相且 `remoteDeviceID` 非空时接收；Host 侧 `nextAppListPushToken` 递增并以每会话最新 token 校验异步构建结果，防止迟到的旧列表覆盖新列表；Observer 以 `sessionID→remoteDeviceID` 绑定校验并忽略旧会话/不匹配设备的迟到列表，断线或换设备时清理对应运行来源与宿主映射。
  - `runningHostSources` 驱动“被控主机 → Coding Agent → 任务”三级层级；运行中无任务 Agent 也显示，来源页只列已运行 Agent（已安装未运行/未启动不显示），断线后清理对应宿主并校正选择；`AgentMonitorTaskHierarchy` 增加主机/Agent 摘要与待处理（黄）、进行中（绿）、已结束（红）亮点计数/排序；已结束任务查看后红点消除、待处理任务处理完成后黄点消除，授权过期/来源消失时清理过期导航。
  - 审批扩展：新增审批帧 tag21 `ApprovalRequest` / tag22 `ApprovalDecision` / tag23 `ApprovalResult` / tag24 `ApprovalWithdraw`、独立 `native_action` 授权（`approval.read`/`approval.decide` scope、方向与 TTL 校验）及 FFI/Swift 审批桥接；`PermissionRequest` Hook 输入严格限制 64 KiB，命令类不传命令文本、参数、URL、文件名或路径，仅传固定安全摘要；权限类仅传固定摘要，其他工具仅传经长度上限和字符集校验的工具名；文件修改类只传目标数量与固定说明。审批内容不写库/日志/面板历史，无有效授权、未显式单次确认、过期、冲突、重复或非 `applied` 回执全部 fail-closed；Host Unix socket 桥仅把 `applied` 决定回传，无决定时保留 Codex 原审批流程；批准 `native_action` 授权时安装保留第三方条目的 `~/.codex/hooks.json` 托管 Hook，授权 FFI 失败则回滚本次新增条目。隐私边界最小例外见 `docs/ai/agent-monitor-boundary.md` §13。
  - Codex 安全元数据：`AgentMonitorCodexMetadata` 只读查询 `state_5.sqlite` 项目/任务标签，拒绝路径/URL/控制字符、UTF-8 字节截断，异常/旧 schema/锁冲突降级不阻塞；安全标签仅经显式 `metadata.read` scope 进入投影，不做正文回退。
- **r8 验证证据**：独立 `AgentMonitorEntryTests` **19 组**（含真实 `com.stablyai.orca` `is_installed_only` classifier nil、app-list push 单调 token、断线 `list_apps_resp` phase gate 与 controller session/device map gate 源码断言）、`AgentMonitorApprovalTests` **7 组**（含 Basic 凭据、JSON password、postgres URL、相对文件名等反例）、`AgentMonitorCodexCollectorTests` **10 passed / 0 failed**、`AgentMonitorCodexMetadataTests` **5 passed / 0 failed**；UI harness **12 状态**（initial、settings、source detail、confirmation、observer ready empty、approval pending、approval confirming、hierarchy hosts、hierarchy agents、hierarchy tasks、hierarchy ended viewed、controlled hosts sources）均保持 `620×680`，`focus modality: all assertions passed`；`--agent-approval-hook` CLI 合成输入 `exit=0/stdout=0/stderr=0`（本机 CLI 冒烟，无归档日志路径，仅证明不崩溃/不自动批准）；完整 arm64 App `Build complete! (50.17秒)`、版本 `0.12.5` / build `1208`；安装版与 `build/OpenUU.app` binary SHA-256 均为 `74ecbfd50f199b9b0ba9b72adc06d54ba1e9f8fcd986cbdf884b7ee1de0fc1e0`，codesign 校验通过，`nm -gU` 含 `_openuu_agent_approve_approval_grant`、`_openuu_agent_approve_coding_grant`、`_openuu_agent_decode_approval_frame_json`、`_openuu_agent_pending_approval_grant_json`、`_openuu_agent_reject_approval_grant`、`_openuu_agent_resolve_approval_decision_json`、`_openuu_agent_send_approval_decision_json`，启动日志（PID 25154）确认 `launched version=v0.12.5 build=1208 ...`、`runtime_started`、`approval_bridge_listening`；`build/dist/OpenUU-AgentMonitor-LiquidGlass-arm64-r8.dmg`（20M，SHA-256 `a1399abe15e7206f59f63fb51a2fe76031edef6fc042d9f36133a9f0b2e96ca8`，`hdiutil verify` VALID）与 `OpenUU-AgentMonitor-LiquidGlass-arm64-r8.zip`（17M，SHA-256 `c0a14473c41f5cdf89b6300ed11f7a3ae048175648752a5d3220d0cb91883d9d`，`unzip -t` 无错）已打包并只读核验包内 binary/签名/版本/符号与安装版一致；`SHA256SUMS.r8` 已生成。GitHub 私有预发布 Release assets 已上传并验证为 `uploaded`：DMG size `20686993` / digest `sha256:a1399abe…`、ZIP size `18073430` / digest `sha256:c0a14473…`、`SHA256SUMS.r8` size `222`。**Cargo**：r8 原始日志已归档：`agent-monitor --lib` **27 passed / 0 failed**、`openuu-core --lib agent` **31 passed / 0 failed / 182 filtered**、`agent_channel_ffi` **24 passed / 0 failed**（含审批帧解码、审批桥单次使用/native grant 回环与 `native_action` 授权），证据见 `reports/agent-monitor/tests/agent-monitor-r8.log`、`openuu-core-agent-lib-r8.log`、`agent_channel_ffi-r8.log`；r6 `agent_channel_ffi.log`（22 passed）与 `openuu-core-agent-lib.log`（21 passed）仅作历史基线；Rust release staticlib 随 arm64 App 编译链接成功。
- **仍为 UNVERIFIED**：真实双机打开/关闭各 Agent 后本地面板实时变化；真实双机 Coding 模式自动授权；真实 Codex `PermissionRequest` Hook 完整远程审批链路；正式 Developer ID 签名/公证；完整视觉/辅助功能/旧端互操作/真实中继计量；受控真实四来源与真实任务端到端。逻辑断言、单机 CLI 冒烟、UI harness 与本地打包均不得写成真实双机验收。
- **证据日志**：`reports/agent-monitor/tests/swift-agent-monitor-entry.r8.log`、`swift-agent-monitor-approval.r8.log`、`codex-collector-r8.log`、`codex-metadata-r8.log`、`agent-monitor-ui-harness-r8.log`、`agent-monitor-r8.log`、`openuu-core-agent-lib-r8.log`、`agent_channel_ffi-r8.log`、`macos-app-build.r8.log`、`macos-app-install.r8.log`、`macos-app-launch.r8.log`、`macos-package-r8-verify.log`、`build/dist/SHA256SUMS.r8`。

### 1.0 r7 最新交付（2026-12-24 UTC）

- **问题定位**：本机 `/Applications/OpenUU.app` 已安装 r6（binary mtime `04:14:40 GMT`、安装 `04:15:03 GMT`），但当时运行进程 PID `40722` 启动于 `02:17:51 GMT`，`openuu.log` 最后一次 `[APP] launched` 仍为 `02:17:52`（版本字符串同为 v0.12.5）；之后 `05:47` 的连接与新授权继续由旧进程处理。旧进程没有 r6 投影解码/collector 展示能力，因此“磁盘已装 r6”不等于“当前进程运行 r6”。另确认 `agent-monitor.sqlite3` 的 `tasks=0` 不能证明未收投影，任务状态保存在面板内存模型中。
- **链路复核**：只读临时校验中，真实 collector 快照 21 条记录经 Rust FFI Snapshot 往返、Swift `AgentMonitorProjectionWireCodec`/`Mapper` 与模型注入通过，模型得到 `14 completed / 4 running / 3 cancelled`、默认选中 `running` 分组可见 4 条；未发现 r6 collector、FFI 或 Swift 投影映射的确定性缺陷。
- **r7 修复**：新增 `AgentMonitorBundleFreshness`，应用启动时记录可执行文件身份（路径、mtime、大小、inode），运行期发现安装包被替换时持续提示“完全退出并重开 OpenUU”并仅记一次 `bundle_replaced_requires_restart`；移除任务空态与连接页“四来源/任务投影解码尚未接入”等过期文案，按连接/授权就绪态提示等待远端首帧或重启远端；启动日志增加 `build=`；`AGENT` 日志仅记录固定阶段码、帧 tag、任务计数和字节数，且错误日志按阶段限频，不含 ID、路径、提示词或正文。
- **r7 验证**：独立 Swift `AgentMonitorEntryTests` **17 组**全部通过（新增真实临时文件替换探测与投影文案/权限就绪断言）；collector **9 passed**；UI harness **五态**（初始、设置、来源详情、关闭确认、observer ready empty）均保持 `620×680` 且焦点模态通过，新增等待态文案在截图中完整显示；`run_golden.sh` 退出 0；清空 `.build` 后干净构建 arm64 App `Build complete! (75.66秒)`，版本 `0.12.5` / build `1207`。
- **r7 产物与安装**：binary SHA-256 `3119c58debc4a9c80b0cdbfe41f18033a445ef63bd4e92400198a40d14447782`；安装版与 `build/OpenUU.app` 一致，`codesign --verify --deep --strict` 通过，含三个 Agent 导出符号；DMG SHA-256 `ce959a4d1a2bee71716574d65c95b42552765e3d7c20a6cf4cc41ce80bc1fa78`（`hdiutil verify` VALID），ZIP SHA-256 `51c78e0a1891b52fead9e31f955e0f3fa9ebc92126daa21fa3ed4beb31cb669a`（`unzip -t` 无错），两包内 binary/签名/符号均与安装版一致。三个资产（DMG、ZIP、`SHA256SUMS.r7`）已上传私有 Release `agent-monitor-r7`。
- **启动冒烟**：正常退出旧进程后重开 `/Applications/OpenUU.app`，新进程 PID `55144` 启动于 `06:22:47 GMT`；日志确认 `[APP] launched version=v0.12.5 build=1207 ...` 与 `[AGENT] runtime_started`，且无启动期 Agent 错误。
- **验收边界**：本机现运行 r7；远端仍需完全退出旧 OpenUU、重开 r7，再由用户本机连接并点击设备卡“Coding 模式”运行真实 Codex 会话。r7 双机真实任务投影、正式 Developer ID/公证、x86_64 与完整人工视觉/辅助功能仍未验收，保持 `UNVERIFIED`/`BLOCKED`；不使用样例或虚构任务代替。
- **证据日志**：`reports/agent-monitor/tests/swift-agent-monitor-entry.r7.log`、`codex-collector-r7.log`、`agent-monitor-ui-harness-r7.log`、`run_golden-r7.log`、`macos-app-build.r7.log`、`macos-app-install.r7.log`、`macos-app-verification.r7.log`、`macos-app-launch.r7.log`、`macos-dmg-r7-verify.log`、`macos-zip-r7-verify.log`。

### 1.1 测试计数（r7 最新 + r6 历史）

| 范围 | 命令 | 实际结果 | 原始日志 / 报告 |
| --- | --- | --- | --- |
| r7 独立 Swift 入口/运行态逻辑 | 独立测试 `AgentMonitorEntryTests` | **17 组全部通过**（新增 `bundle freshness & projection copy`：真实临时 executable 替换的路径/元数据探测、observer/host ready 文案、断开态、能力摘要与源码接线；既有投影解码/授权/通知/Coding/布局等无回归） | `reports/agent-monitor/tests/swift-agent-monitor-entry.r7.log` |
| r7 Codex JSONL Collector | 独立测试 `AgentMonitorCodexCollectorTests` | **9 passed / 0 failed**（collector 未改，r7 复跑） | `reports/agent-monitor/tests/codex-collector-r7.log` |
| r7 面板 UI 回归 Harness | `bash tests/agent_monitor_ui/run.sh` | **PASS**：焦点模态断言通过；初始、设置弹层、来源详情、关闭确认、observer ready empty 五状态 panel 与 hosting frame 均保持 `620×680` | `reports/agent-monitor/tests/agent-monitor-ui-harness-r7.log` |
| r7 黄金与经典回归汇总 | `bash tests/compat/run_golden.sh` | 退出 0：`compat_golden` 7、`protocol::tests` 5、`MenuBarAndDockTests`、session-link、`InjectedKeyFlagsTests` 均通过 | `reports/agent-monitor/tests/run_golden-r7.log` |
| r7 完整 arm64 App 构建/安装/启动 | 清空 `.build` 与干净模块缓存后 `MACOS_ARCH=arm64 SDKROOT=.../MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r7-build-clang-cache-final bash scripts/build-macos.sh`；安装 `/Applications/OpenUU.app`；正常退出旧进程并重开 | **PASS（本机 ad-hoc）**：`Build complete! (75.66秒)`、0.12.5 / build 1207；binary `3119c58d…`、codesign 通过、三符号存在；新进程 PID `55144`，日志含 `build=1207` 与 `runtime_started` | `macos-app-build.r7.log`、`macos-app-install.r7.log`、`macos-app-verification.r7.log`、`macos-app-launch.r7.log` |
| r7 DMG/ZIP 分发包 | `hdiutil create` / `ditto`；只读挂载/解包并核对 SHA、codesign、架构、符号、`hdiutil verify`/`unzip -t` | **PASS（本机 ad-hoc，非正式发布）**：DMG SHA-256 `ce959a4d…`、CRC VALID；ZIP SHA-256 `51c78e0a…`、无错；包内 binary `3119c58d…` 与安装版一致 | `macos-dmg-r7-verify.log`、`macos-zip-r7-verify.log`、`build/dist/SHA256SUMS.r7`、`SHA256SUMS` |
| r6 授权/通道 FFI 定向 | `cargo test --offline -p openuu-core --test agent_channel_ffi`（可绑定本机回环端口的授权环境） | **22 passed / 0 failed**（r5 既有 20 项 + 新增 Snapshot 往返/隐私/拒绝与 Delta 全枚举/畸形输入等 2 项；覆盖白名单字段、数量/标签/64 KiB 上限、非法枚举与角色/授权拒绝） | `reports/agent-monitor/tests/agent_channel_ffi.log` |
| r6 Agent 核心单测 | `cargo test --offline -p openuu-core --lib agent` | **21 passed / 0 failed**（无回归） | `reports/agent-monitor/tests/openuu-core-agent-lib.log` |
| r6 独立 Swift 入口/运行态逻辑 | 独立测试 `AgentMonitorEntryTests` | **16 组断言全部通过**（r5 13 组 + 新增 `coding mode policy transitions`、`projection wire decoding & mapping`、`projection authorization & notifications`；覆盖 Snapshot/Delta 严格解析、notification 映射与去重、授权 preferred 精确匹配且禁止回退 Host 授权、撤销后进入不可重试 revoked 文案） | `reports/agent-monitor/tests/swift-agent-monitor-entry.r6.log` |
| r6 Codex JSONL Collector | 独立测试 `AgentMonitorCodexCollectorTests` | **9 passed / 0 failed**（终态不回退/同时间戳终态优先、超长 lifecycle 降级与普通 event_msg 保持健康、隐私/增量/多轮/保留期/64 条上限/最近文件选择/停滞转 `stopped_unconfirmed`） | `reports/agent-monitor/tests/codex-collector-r6.log` |
| r6 本机真实会话只读采样 | 只读扫描本机最近 Codex JSONL（仅输出数量/耗时/阶段计数） | **PASS（仅本机只读采样）**：耗时 `1.863s`、JSON `12813 bytes`、`23` tasks（`22 completed / 1 running`）、`source_healthy=true`；未输出正文/路径/提示词 | `reports/agent-monitor/tests/codex-collector-real-sessions-r6.log` |
| r6 面板 UI 回归 Harness | `bash tests/agent_monitor_ui/run.sh` | **PASS**：焦点模态断言通过；初始、设置弹层、来源详情、关闭监控确认四场景 panel 与 hosting frame 均保持 `620×680` | `reports/agent-monitor/tests/agent-monitor-ui-harness-r6.log` |
| r6 黄金与经典回归汇总 | `bash tests/compat/run_golden.sh` | 退出 0：`compat_golden` **7 passed**、`protocol::tests` **5 passed**、`MenuBarAndDockTests` 通过、session-link 通过、`PASS InjectedKeyFlagsTests` | `reports/agent-monitor/tests/run_golden-r6.log` |
| r6 完整 macOS arm64 App 构建 | 清空 `apps/macos/.build` 与干净模块缓存后 `MACOS_ARCH=arm64 SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r6-build-clang-cache-final bash scripts/build-macos.sh` | **PASS**：Rust release + Swift release 完成（`Build complete! (75.22秒)`），ad-hoc 签名；binary SHA-256 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`；`nm -gU` 含 `_openuu_agent_approve_coding_grant`、`_openuu_agent_send_projection_snapshot_json`、`_openuu_agent_decode_projection_frame_json`；`Info.plist` 0.12.5 / 1206 | `reports/agent-monitor/tests/macos-app-build.r6.log` |
| r6 本机安装与签名 | 将 `build/OpenUU.app` 覆盖安装至 `/Applications/OpenUU.app`；核对 SHA、codesign、架构、符号 | **PASS（本机 arm64 ad-hoc）**：build/installed 二进制一致（`1bd681ae…`）、thin arm64；`codesign --verify --deep --strict` 通过；版本 0.12.5 / build 1206；含上述导出符号 | `reports/agent-monitor/tests/macos-app-install.r6.log`、`macos-app-verification.r6.log` |
| r6 分发包校验 | 只读挂载 DMG / 解包 ZIP 核对二进制哈希、签名、架构与符号，并 `hdiutil verify`/`unzip -t` | **PASS（本机 ad-hoc，非正式发布）**：DMG 19M SHA-256 `df8c26c0c9adc62021f4f2cd22f9b9f50778601bfed3f657ea225d9949e474c1`，CRC VALID；ZIP 17M SHA-256 `b4a5ee9c2b38faf87e9ed9a75ce92505c43f671d0f1ff1a21f1f6faedeaccf0b`，`unzip -t` 无错误；包内 binary 与已安装版一致（`1bd681ae…`）、codesign 通过、含三个 Agent 导出符号 | `reports/agent-monitor/tests/macos-dmg-r6-verify.log`、`macos-zip-r6-verify.log`、`build/dist/SHA256SUMS.r6`、`SHA256SUMS` |
| r5 远端双机自动授权现场（用户只读报告） | 远端 arm64 macOS 27.0（26A428）安装 r5；只读核对版本/SHA/签名/符号；查看连接与授权日志时间线 | **PASS（仅 r5 远端自动授权链路现场）**：DMG SHA 匹配 `cc8a…9119`、binary 匹配 `337d…f195c`、codesign 严格校验通过；首连 `10:39:43.077` `agent_monitor/connect` → `10:39:43.601` 写入 active grant（约 `0.524s`）；断线重连 `10:50:32.058` → `10:50:32.117` 自动更新 revision=3/active（约 `0.059s`）；grant 为 `purpose=status_projection`、`direction=host_to_observer`、`status=active`，含 `status.read`、`codex`；未人工批准、无待审批/超时/失败；远端 UI“本机被控：已开启”、Agent Monitor connected，并发远控 0 台/0 窗 | 用户 2026-12-24 远端只读联调报告摘要（脱敏记录，不含密码/设备代码/会话正文）；证据等级仅限 r5 授权链路 |
| r5 远端任务投影缺口（用户只读报告） | 远端真实非交互 Codex 会话成功结束（exit 0，约 `15.122s`），只读检查 OpenUU tasks/events/streams/source_health/notifications/outbox | **确认缺口（r5）**：OpenUU `tasks=0 / events=0 / streams=0 / source_health=0 / notifications=0 / pending_outbox=0`；`state_5.sqlite` 共 32 threads、最近活跃 24h/1h/10min 为 `4/4/2`，无实时任务状态列；JSONL 可恢复 `task_started`/`task_complete`/`turn_aborted`；未发现可用 app-server listener；未发现 OpenUU/Codex hooks 配置 | 同上；这是 r6 新增只读 Codex JSONL collector 与 Snapshot/Delta 编解码的原因 |
| r5 远端异常诊断（未定位） | 远端只读日志观察 | **UNVERIFIED**：`10:43:25` 出现 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 诊断报告，连接短暂断开后重连并再次自动获授；根因尚未查明 | 同上；需脱敏堆栈顶部继续排查，不得视为已解决 |
| r5 Coding 真实远控现场观察（历史） | 本机 r5 通过 OpenUU 原生远控连接远端 Mac（Iroh 直连）；远端旧 r4 Host，人工批准订阅 | **PASS（仅旧 Host 人工批准现场） / UNVERIFIED（两端 r5 自动批准）**：等待 20 秒超时后由用户手动批准，按钮变绿色“Coding 监控中”、面板提示“Host 已批准订阅：观察端授权已写入本机授权库。”、原远控仍“操控中 · Iroh 直连 · 231ms” | `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、`2026-12-24-r5-coding-waiting-host.png`、`2026-12-24-r5-coding-active-manual-approval.png` |
| r5 授权/通道 FFI 定向（历史） | `cargo test --offline -p openuu-core --test agent_channel_ffi`（r5 轮次） | **20 passed / 0 failed**（既有 16 + 新增 4 个 `coding_grant*` 集成测试；覆盖同设备 HostInbound Viewer 自动批准且 Viewer 存活/撤销/断开 Agent 不影响 Viewer、无 Viewer 或身份不匹配 `-6` 保留 pending、非 coding 不自动批准且人工批准仍可、出站 Client 即使 peer id 相同也拒绝） | 同一 `agent_channel_ffi.log` 现已被 r6 **22 passed** 覆盖，r5 20 项为历史轮次 |
| r5 Agent 核心单测 | `cargo test --offline -p openuu-core --lib agent` | **21 passed / 0 failed**（165/182 filtered 等既有 Agent 协议/授权/传输/FFI 单测无回归） | `reports/agent-monitor/tests/openuu-core-agent-lib.log` |
| r5 黄金与经典回归汇总 | `bash tests/compat/run_golden.sh` | 复跑退出 0：`compat_golden` **7 passed**、`protocol::tests` **5 passed**、`MenuBarAndDockTests` 全部断言通过、session-link 通过、`PASS InjectedKeyFlagsTests` | `reports/agent-monitor/tests/run_golden.log` |
| r5 独立 Swift 入口/运行态逻辑 | 独立测试 `AgentMonitorEntryTests` | **13 组断言全部通过**（新增 `coding mode policy`：Coding 订阅 ID 生成/唯一/长度/字符集与 5 类拒绝、错误文案、phase、pending `coding_mode` 编解码及 Entry/Coordinator/Workspace/Bridge/App 源码接线断言；既有入口偏好、路由、布局、玻璃、外部点击/模态等无回归） | `reports/agent-monitor/tests/macos-agent-monitor-entry-tests.log` |
| r5 面板 UI 回归 Harness | `bash tests/agent_monitor_ui/run.sh` | **PASS**：焦点模态断言通过；初始、设置弹层、来源详情、关闭监控确认四种状态下 panel 与 hosting frame 均保持 620x680；输出各状态快照 | `reports/agent-monitor/tests/macos-agent-monitor-panel-ui-harness.log` |
| r5 完整 macOS arm64 App 构建 | `MACOS_ARCH=arm64 SDKROOT=.../MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r5-build-clang-cache bash scripts/build-macos.sh`（清空 `apps/macos/.build` 与干净模块缓存后全量重建） | **PASS**：Rust release + Swift release 完成（`Build complete! (48.99秒)`），ad-hoc 签名；binary SHA256 `337de6f0f111d7ecbbd8e3be30f4d8e0646f9fee9827b6aa80222246fb5f195c`；`nm -gU` 含 `_openuu_agent_approve_coding_grant` | `reports/agent-monitor/tests/macos-app-build.log` |
| r5 本机安装与签名 | 将 `build/OpenUU.app` 覆盖安装至 `/Applications/OpenUU.app`；核对 SHA、codesign、架构、符号 | **PASS（本机 arm64 ad-hoc）**：build/installed 二进制一致（`337de6f0…`）、thin arm64；`codesign --verify --deep --strict` 通过；含 6 个 Agent 授权/连接相关导出符号；mtime `2026-12-24T02:16:09Z` | `reports/agent-monitor/tests/macos-app-install.log`、`macos-app-verification.log` |
| r5 分发包校验 | 只读挂载 DMG / 解包 ZIP 核对二进制哈希、签名、架构与符号，并 `hdiutil verify`/`unzip -t` | **PASS（本机 ad-hoc，非正式发布）**：DMG 18M SHA-256 `cc8a576e4c1a7e01817eaa6ae28a6514b6017544a22759764e3acafc0e019119`，CRC VALID；ZIP 17M SHA-256 `c3807696e24fe5f16fd3538ea93ce7b62fd2f06f9168631f458254764603e951`，`unzip -t` 无错误；包内 binary 与已安装版一致（`337de6f0…`）、codesign 通过、含 `_openuu_agent_approve_coding_grant` | `reports/agent-monitor/tests/macos-dmg-r5-verify.log`、`macos-zip-r5-verify.log`、`build/dist/SHA256SUMS.r5`、`SHA256SUMS` |
| r5 Coding 真实远控现场观察 | 本机 r5 通过 OpenUU 原生远控连接用户提供的远端 Mac（Iroh 直连）；点击设备卡“Coding 模式”；远端旧 r4 Host 下 20 秒超时；用户在远端手动批准订阅 | **PASS（仅旧 Host 人工批准现场） / UNVERIFIED（两端 r5 自动批准）**：设备卡第二行出现 Coding 模式，点击后“等待 Host 授权…”→超时错误+“重试 Coding 模式”；人工批准后按钮变绿色“Coding 监控中”，面板提示“Host 已批准订阅：观察端授权已写入本机授权库。”，原远控仍“操控中 · Iroh 直连 · 231ms” | `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、`2026-12-24-r5-coding-waiting-host.png`、`2026-12-24-r5-coding-active-manual-approval.png` |
| r4 历史全量核心测试（仅作基线） | `cargo test -p openuu-core --offline --locked`（r4 轮次） | lib **199 passed / 4 ignored**；`agent_channel_ffi` **16 passed**；`compat_golden` **7 passed** | `reports/agent-monitor/tests/openuu-core-full.log` |
| r4 历史其他新增 Rust 包（仅作基线） | agent-monitor / agent-providers / agent-hook / agent-harness-tests / agent-slice-tests（r4 轮次） | **123 passed / 0 failed**（`25 + 65 + 26 + 5 + 2`）；r5 未重跑全部附带包 | 上述五份历史日志；`r4` 结果不与 r5 定向计数混算 |
| r4 历史核心去重合计（仅作基线） | `openuu-core`（199 + 16 + 7）与新增包 123 | **345 passed / 0 failed / 4 ignored**（历史基线） | 上述日志；r5 未重跑全量 |
| r4 历史本机真实点击与 Liquid Glass 视觉 | 已安装 r4 App 上真实鼠标事件 16 步 + 截图 | **PASS（历史 UI 基线）**：13 项断言，620x680/无蓝色焦点框/设置/确认/来源详情可点击/圆角裁切/外部点击/状态图标开关；r5 面板样式/布局未改但未重跑整套真实点击 | `reports/compatibility/glass/r4-ui-acceptance-evidence.txt`、`2026-12-24-r4-*.png`、`reports/compatibility/glass/README.md` |

`openuu-core` 的 4 个 ignored 是既有环境项：`plugin_tsnet_quic_ffi`、`plugin_tsnet_quic`、`desktop_adapter_handoff`、`public_stun_health`。基线阶段日志保留在 `reports/baseline/build/openuu-core-tests.log`（178 passed / 4 ignored），r4 历史全量日志为 199 passed / 4 ignored，均不得与 r6 定向 22+21 计数混写。**r6 双机端到端（远端安装 r6 后自动授权 + 真实任务投影进入本地面板）尚未执行，保持 `UNVERIFIED`；r5 远端自动授权 PASS 不外推为 r6 双机 PASS。**

格式检查：`cargo fmt --all -- --check` 因当前 `stable-aarch64-apple-darwin` 工具链未安装 `rustfmt` 组件而无法执行；`git diff --check` 与新增文本的尾随空白检查均通过，未擅自安装工具链组件。

### 1.2 本轮复核修复

以下修复已落在 r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`，并由刷新后的测试日志验证其离线/回环行为：

1. **Agent 回调统一门闩与 destroy 等待在途回调**：Agent frame/status 回调统一经过接受门闩与在途计数；关闭时先停止接受新回调，再等待在途回调退出；`openuu_runtime_destroy` 在释放运行时和回调上下文前等待在途回调完成，同时保留允许重入/自回调不死的线程局部标记。
2. **状态迁移串行**：新增状态迁移锁与状态派发计数；断开状态与重连后的已连接状态按顺序派发，状态回调在释放内部锁后执行，允许回调内重入 `openuu_agent_status_json` 或触发断开重连而不乱序、不死锁。
3. **单 writer 严格 FIFO 与有界 outbox**：Agent 出站帧不再由调用方并发异步发送，而是进入单 writer 严格 FIFO；自动 Hello 后的快速 600 帧保持发送顺序，`MAX_AGENT_OUTBOX_PENDING=1024` 限制待写待处理配额；配额满或会话已经失效时返回背压/失败关闭，不无限堆积。
4. **非法 connect 参数不拆原会话**：`openuu_agent_connect_client` 在断开现有 Agent 会话前先检查运行时/指针、主机代次、订阅 ID、目标地址、PIN 与 UTF-8；无效参数直接拒绝，不破坏已有 Agent 会话。
5. **原子状态快照**：`openuu_agent_status_json` 在同一临界区内读取连接槽与逻辑会话状态，避免连接与逻辑会话跨代混读，再释放锁序列化 JSON。
6. **Agent 入站溢出隔离**：Agent 入站队列容量 1024；队列满时只关闭 Agent 入站流并记录告警，不阻塞共享控制流。压力回归验证 1040 帧下普通 Ping 仍及时到达，Agent 流按预期 EOF 收敛；600 帧快速 FIFO 测试仍完整通过。
7. **field 80 / protobuf group 预检**：`protocol.rs` 在正式解码前检查 field 80 的类型、重复、空值、64 KiB 原始长度上限及未闭合/非法 protobuf group，避免未知字段或畸形分组绕过边界。
8. **失败 envelope 不耗 sequence**：`AgentLogicalSession::build_envelope` 仅在验证成功后递增序列号；失败的 envelope 不会留下序号空洞，重试仍复用原 sequence，且由 `agent_transport` 专项单测覆盖。
9. **真实 GrantEngine 通道/FFI 接线**：`openuu-core` 通过 `AgentGrantStore` 懒加载 runtime 身份配置目录下的 `agent-monitor.sqlite3`；新增 `openuu_agent_approve_grant`、`openuu_agent_reject_grant`、`openuu_agent_revoke_grant` 与 `openuu_agent_grants_json`。Host/ Observer 的 `Hello`、`HelloAck`、`SubscribeRequest`、`SubscriptionGrant` 与 `host_generation` 均绑定逻辑会话身份/代次；数据帧发送与接收均调用真实 `GrantEngine`（Host issuer / Observer subject），鉴权失败不提交入站 sequence；手工经 `openuu_agent_send_frame` 伪造接受授权或撤销返回 `-6`。增量中无来源字段的解决项/通知要求 `status.read`。
10. **撤销即时阻断且只关闭匹配的 Agent 会话**：`openuu_agent_revoke_grant` 先持久化撤销修订；仅当被撤销授权匹配当前活动 Agent 逻辑会话时，才清空 Agent outbox/终止 writer 并关闭 Agent-only transport。撤销非活动授权只更新持久化记录，不再破坏另一活动会话的 outbox/writer。撤销不会调用 `openuu_disconnect`、不会关闭 `active_session` 或移除原信任；Host 撤销后原 Viewer 徽标/控制通路继续通过，且 `host_agent_enabled` 保持 true。Host 或 Observer 本地持久化的 revoked 记录会在 accepted `HelloAck` 后重放 `SubscriptionRevoke`，使离线撤销在重连后完成对账并保持旧修订拒绝。
11. **离线撤销重连对账**：`AgentGrantStore::revoked_revocations` 按当前 peer 身份、方向/用途与 `host_generation` 匹配已持久化 revoked 记录；Observer 离线调用 `openuu_agent_revoke_grant` 后重连，在收到 accepted `HelloAck` 时自动重放 `SubscriptionRevoke`，Host 将 active rev1 对账为 revoked rev2，双方断开且保持未授权。`SubscriptionRevoke` 的会话校验改为要求已完成 accepted hello 握手，实际身份、修订与代次校验仍由 `apply_peer_revoke` 针对持久化授权完成。
12. **发送前整帧重核权**：Agent outbox 项保存待发帧，单 writer 在真正发送前用真实 `GrantEngine::authorize_frame` 对整个帧重新核权（来源/status scope、过期、修订与撤销），不再仅检查首个 scope；续期降 scope 后仅跳过不再被授权的单帧（由接收端按缺口重同步），不会永久停写合法帧；只有授权整体失效/撤销/过期或控制发送失败时才停止 writer 并清除僵尸 outbox 标记。过期撤销（`GrantEngine::revoke` 在 `now_ms >= expires_at_ms`）不再改写记录，仅返回 `Expired`，与 SQLite 路径一致，并保留后续按新修订续期能力。
13. **独立复核闭环**：独立审查复核确认撤销非活动授权隔离、离线撤销重连重放与锁序无阻塞；其指出的“writer 单帧授权失败会永久停写”风险已按第 12 项改为单帧跳过、整体失效才停写，并由 `agent_transport` 单测 `queued_frame_auth` 的 Send/Skip/StopSession 分支覆盖。
14. **出站状态事务化**：`AgentLogicalSession` 将信封准备与状态提交分离；`HelloAck`/sequence 仅在 outbox 成功入队后提交，入队失败不会误报“已发送”或污染后续重试；新增发送失败回归测试。
15. **握手幂等与冲突完整校验**：`openuu_agent_accept_hello` 与低层 `openuu_agent_send_frame` 共用单次 `HelloAck` 约束；完全相同的 accepted/reason/sources 载荷返回 0，任一载荷差异或相反结论返回 -4；Observer 入站拒绝重复 `HelloAck`。
16. **撤销重放可恢复**：接受 `HelloAck` 后若离线撤销重放失败，不再吞掉错误返回 0；Caller 可用完全相同的接受调用重试重放，避免重复发送 `HelloAck`。头文件契约与实现同步，`request_subscription` 不再误称自身重放撤销。
17. **高层 FFI 生产接线**：App 启动监控时由 `AgentMonitorRuntimeCoordinator` 调用真实 `openuu_agent_configure_host`、`status/grants/pending`、`accept_hello`、`request_subscription`、`approve/reject/revoke`、`connect/disconnect`；生产入口初始为 `waitingForRuntime`，不再显示 `AgentMonitorSampleData` 假任务。
18. **液态玻璃样式修复**：旧实现仅用 `NSVisualEffectView` 并在根视图叠加 68% `windowBackgroundColor` 蒙层、卡片 88%/98.5% 填充，观感退化为灰白实心底，不符合 macOS 26+ Liquid Glass。现新增 `AgentMonitorGlassSurface`：macOS 26+ 使用真实 SwiftUI `glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 26, style: .continuous))`；移除整屏 68% 蒙层（默认 7% 自适应轻染色，增强对比度 24%），卡片降为 42%/68% 半透明表面；降低透明度、锁屏与旧系统回退真实 `NSVisualEffectView(.behindWindow)` / 不透明窗口背景。新增仅验收用的 `--open-agent-monitor-panel` 入口并在本机浅色实窗口截图确认背景模糊折射与玻璃高光边缘。
19. **全新安装默认启用监控（原生菜单根因）**：上一版 `AgentMonitorEntryPreferences.load` 用 `defaults.bool(forKey:)`，偏好键不存在时返回 `false`，导致新装的远端 Mac 保持上游 `NSStatusItem.menu`，左键直接打开 OpenUU 自带原生菜单。r2 改为读取可选存储值，缺省时使用 `defaultMonitoringEnabled = true`；全新安装或从上一版升级（旧版启动未写入 `false`）均默认启用 Agent 监控，左键打开面板。用户显式关闭并保存 `false` 后仍恢复原菜单与原点击行为。
20. **移除失焦自动收起**：删除 `AgentMonitorPanelController` 的 `NSWindow.didResignKeyNotification` 观察器、`.resignKey` dismiss reason 与相关抑制状态；程序化或主窗/远端窗口获得 key 不再触发 `orderOut`。保留再次点击图标、Esc、面板外鼠标点击、状态菜单、monitoringDisabled、statusItemRemoved 与真正外部应用激活的收起路径。
21. **OpenUU 窗口家族激活不收起**：新增 `AgentMonitorPanelLifecyclePolicy`；当前 OpenUU 进程 PID、当前 bundle id 或 `ren.onekb.openuu.dockproxy.*` 远端代理子进程激活时，不按 `.outsideApplication` 收起面板；对无关应用仍保持外部激活收起。保持 `.floating` 与 `hidesOnDeactivate = false`，并在不收起时 `orderFrontRegardless()` 保持置顶且不抢新窗口键盘焦点。
22. **监控面板打开时抑制主窗自动弹出**：`AgentMonitorEntryController` 暴露 `isPanelVisible`，显示面板时调用 `MainPanelCoordinator.noteAgentMonitorPanelPresented()` 取消待执行自动弹窗；`handleApplicationDidBecomeActive`、延迟自动弹窗任务执行前、`handleApplicationReopen` 与自动 `showMainPanel` 均检查面板可见性；自动判断的可见窗口集合包含 `AgentMonitorPanel`。未修改 `MenuBarAndDockCoordinator.hasOpenUserWindows`，不改变既有 Dock/激活策略。
23. **圆角外直角修复**：r2 的 Liquid Glass 形状本身为 26pt 圆角，但根内容层（含 7% 轻染色与底层材质）未按同一形状裁切，`NSHostingView` 也未设置圆角遮罩，因此圆角外露出矩形底色/直角。r3 在 `AgentMonitorPanelRootView` 增加 `.clipShape(RoundedRectangle(cornerRadius: AgentMonitorPanelLayout.cornerRadius, style: .continuous))`，并在创建 `NSHostingView` 时设置透明背景、`cornerRadius = 26`、`cornerCurve = .continuous`、`masksToBounds = true`；截图与角部放大图确认圆角外已无矩形直角。
24. **点击面板外任意位置关闭**：r2 本地 `NSEvent` 监听只能收到 OpenUU 自身事件，外部点击若未引起前台应用切换（点击已在最前的其他应用）不会触发 `didActivateApplicationNotification`，导致只能再次点状态图标关闭。r3 在面板可见期间增加全局鼠标按下监听（左键/右键/其他键），新增 `AgentMonitorPanelLifecyclePolicy.shouldDismissForGlobalOutsideClick` 判断：面板 frame 内与状态图标命中区（±6pt）不关闭，其余位置以 `.outsideClick` 关闭；保留本地监听、Esc、状态菜单、繁忙交互保护与「自动激活 OpenUUProxy 不收起、用户真实点击其他窗口才收起」策略。真实点击验收确认：ChatGPT 保持前台时点击其窗口可关闭面板且前台应用不变，面板内点击保持打开，状态图标仍可独立开/关。
25. **指针点击后蓝色焦点框修复**：r3 在点击或首次显示时，头部图标等按钮会残留 macOS 原生蓝色焦点环。r4 新增 `AgentMonitorInputModality` 区分指针/键盘模态：本地事件监听在鼠标按下时记录指针交互并关闭键盘焦点视觉，仅 Tab/方向键切换为键盘模态；根视图应用 `.focusEffectDisabled(!inputModality.showsKeyboardFocus)`，可聚焦自定义按钮仅在键盘模态显示自绘焦点环。r4 安装版真实点击设置、开关、完成、确认/取消、来源详情、分页与筛选后不再出现蓝色焦点框；Tab/方向键键盘焦点能力保留（UI harness 断言模态切换）。
26. **设置按钮拉长面板修复**：r3 点击“监控面板设置”齿轮后，`NSHostingView` 将 SwiftUI 叠加层的拟合高度反馈给 `NSPanel`，窗口高度从 680 被撑到 2409px，设置卡片被推到屏幕外而无法点击。r4 由固定面板布局接管 hosting 尺寸：`hosting.sizingOptions = []`、固定 620x680 frame 与 width/height autoresizing mask，禁止 SwiftUI 理想尺寸反向拉伸窗口。r4 真实点击验收确认设置、开关、完成、关闭监控确认/取消、来源详情与关闭全过程面板始终 620x680，设置/确认/详情控件均可点击；`tests/agent_monitor_ui/` harness 自动断言各弹层状态下 panel 与 hosting frame 保持 620x680。
27. **r5 Coding 模式入口**：用户要求把监控授权与 OpenUU 原生远控结合，在远控连接成功后让设备列表中的设备卡出现 Coding 模式按钮，点击后自动完成监控授权并启动监控。r5 在 `ManagedDeviceCardView` 已连接操作区第二行增加 `Coding 模式`，通过共享 `AgentMonitorEntryController.shared` 传入 `codingModePhase` 与 `onStartCodingMode`；按钮状态为 idle“Coding 模式”、connecting/awaitingApproval 禁用进度、active 绿色“Coding 监控中”（点击打开监控面板）、failed“重试 Coding 模式”+错误说明。该改动是对原“不修改 `WorkspaceMainView`”冻结边界的最小用户授权例外，未改 `SidebarTab`、导航、原页面结构或新增第二状态图标，已在 `docs/ai/agent-monitor-boundary.md` §12 记录。
28. **r5 Coding 订阅与运行时生命周期**：`AgentMonitorEntryController` 新增 `codingModeDeviceID/codingModePhase`、`codingModePhase(for:)`、`startCodingMode(for:session:)`（校验已连接 `RemotePeerSession`、远端身份与 PIN；Agent-only 连接强制 `no_trust` 且空 PIN 失败；必要时 `setMonitoringEnabled(true)`；构建请求后交给运行时协调器）、`remoteSessionDidDisconnect(deviceID:)`、`presentMonitoringPanel()`。`RemotePeerSession` 记录连接成功时写入的 `remoteDeviceID`（断开/失败清空）；`OpenUUApp` 在断开、全部断开、删除受管设备、连接状态不再是 connected 时通知清理；`AgentMonitorRuntimeCoordinator` 新增 `startCodingObserver(deviceID:request:)`（独立 `observerBridge`，20 秒握手超时）、`stopCodingObserverIfNeeded(deviceID:)`、`resetCodingModeState()` 与抽取的 `openObserverConnection`；tag12 收到 pending 时调用 `approveAgentCodingGrant()`、tag11/13/14/status 同步 Coding 阶段，成功 tag13 → active，失败/超时 → failed；关闭监控或切换/断开设备时清理对应 Observer；原远控 `active_session` 不被替换或断开。
29. **r5 Host 自动授权门禁**：`openuu-core` 新增 `SessionOrigin { HostInbound, ClientOutbound }` 记录在 `SessionSlot`，入站 LAN/WAN Viewer 为 `HostInbound`、出站连接为 `ClientOutbound`，断开清除；新增 FFI `openuu_agent_approve_coding_grant`（头文件声明+详细契约）并抽取共享 `approve_host_pending_grant`。仅当本机为 Host、pending 存在、订阅 ID 以 `coding-mode:` 开头、pending 设备 ID 与 Agent 逻辑对端一致且 `rt.active_session` 为 `HostInbound` 且 peer id 一致时，才走与人工 `openuu_agent_approve_grant` 完全一致的真实 `GrantEngine` 校验、持久化、`install_grant`、发 Grant 与清 pending；任一条件不满足返回 `-6`，不清 pending/不发授权、保留人工批准入口。`openuu_agent_pending_subscription_json` 新增 `coding_mode` 布尔字段；Swift `AgentMonitorPendingSubscription` 解码 `coding_mode`（缺省 false），pending 卡在 `codingMode` 时提示未通过原远控 Viewer 同设备身份自动授权、可人工批准/拒绝。
30. **r5 Coding 现场验证与边界**：本机 r5 通过原生远控连接用户提供的远端 Mac（Iroh 直连），点击 Coding 模式进入等待；远端仍是 r4 旧 Host，无 r5 自动授权 FFI，20 秒后超时并显示“重试 Coding 模式”与“等待远端 Host 授权超时：请确认对端已更新版本且已启用 Agent 监控。”；用户在远端手动批准订阅并告知“已批准并授权”后，本机设备卡变绿色“Coding 监控中”，监控面板顶部提示“Host 已批准订阅：观察端授权已写入本机授权库。”，原远控保持“操控中 · Iroh 直连 · 231ms”在线。证据见 `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` 与两张 r5 截图。该现场只证明旧 Host 人工批准路径；两端均为 r5 的自动批准真实双机路径仍未验证（仅由 4 个 Rust 本机回环集成测试覆盖）。面板样式/布局未改，r4 历史 13 项真实点击与 7 张截图保留为 UI 基线，r5 UI harness 与 13 组 Swift 逻辑断言复跑通过。
31. **r6 Snapshot/Delta 生产 FFI 编解码**：`openuu-core` 新增 `openuu_agent_send_projection_snapshot_json` 与 `openuu_agent_decode_projection_frame_json`。前者对 Snapshot JSON 做严格白名单解析，校验枚举、数量、安全标签与 64 KiB 编码上限，复用真实授权门禁与有序 outbox，拒绝未知字段、非法枚举与不安全别名；后者只接受 tag 15/16，严格 protobuf 解码并输出 snake_case JSON。`include/openuu_core.h` 已同步声明、字段与释放契约；`agent_channel_ffi` 定向测试 **22 passed**（新增 Snapshot 往返、非法输入、隐私、拒绝/角色校验与 Delta 全枚举/畸形输入）。
32. **r6 Coding 自动授权 TOCTOU 修复**：`openuu_agent_approve_coding_grant` 在单一临界区持续持有 Agent session、逻辑会话、Viewer 与 `SessionOrigin` 锁，直到 `GrantEngine` 持久化、安装授权并完成入队；自动授权与撤销的安全策略保持不变（撤销记录持久化，撤销后不能自动恢复）。
33. **r6 Swift 投影线上解析与严格授权映射**：新增 `AgentMonitorProjectionWire.swift`，严格解析 Snapshot/Delta；Delta `notifications` 不再丢弃，映射为 `AgentMonitorNotificationReference`。授权解析要求 preferred 按 `id + revision` 精确命中，且必须为有效的 `.observer` / `.hostToObserver` / `.statusProjection` / 未撤销 / 未过期授权；preferred 无效直接返回 `nil`；无 preferred 时也只选择有效 observer 授权，禁止回退 Host 授权。
34. **r6 面板通知映射**：`AgentMonitorPanelData` / `AgentMonitorPanelModel` 的 `AgentMonitorDelta` 支持 notifications；按任务有效性、授权状态、revision 与可行动性过滤并去重；撤销、过期或任务解决后自动清理无效通知。
35. **r6 只读 Codex JSONL Collector**：`AgentMonitorCodexCollector` 只读扫描最近 Codex JSONL rollout 文件，64 KiB 分块增量读取、不完整行缓冲、超长行流式丢弃；仅映射 `task_started → running`、`task_complete → completed`、`turn_aborted → cancelled`，**不伪造 waiting/failed**；running 超时 → `stopped_unconfirmed`；生命周期状态机忽略旧时间戳、同时间戳终态优先、迟到/重复 `task_started` 不覆盖 completed/cancelled；仅超长 lifecycle `event_msg` 将来源降级为 degraded，普通超长正文/普通 `event_msg` 不长期误降级；最多 64 条可见记录；按域隔离 SHA-256 假名 ID 与安全别名；不上行 prompt、title、cwd、path、command、output。独立测试 **9 passed**；本机真实会话只读采样 23 tasks（22 completed / 1 running，`source_healthy=true`，`1.863s`，JSON 12813 bytes）。
36. **r6 运行时采集与投影注入**：`AgentMonitorRuntimeCoordinator` 仅在真实 active Host grant 时创建 collector 并后台轮询发送 Snapshot；每次 collector 重建使用唯一 `codex-jsonl-<uuid>` streamID；断开、撤销或发送失败时停止 collector；Observer 解码 tag15/16 并注入面板模型；授权撤销、远端断开、超时均做状态对账。
37. **r6 撤销后不可重试 UI**：`AgentMonitorCodingModePhase` 新增 `revoked(String)`；撤销后 UI 显示“Coding 授权已撤销”及说明，不再显示“重试 Coding 模式”，不承诺可重新发起；文案明确撤销记录保留、不会自动恢复，原远控不受影响。Coordinator 在订阅请求返回 `-6` 且存在已撤销 observer projection grant 时进入不可重试 revoked 态。**残余**：当前版本没有“解除撤销/重置授权”UI 入口，如需恢复须清理/重置授权存储后重新连接（文档如实记录，不伪造恢复入口）。

### 1.3 GRANT 接线结果与残余边界

- `crates/agent-monitor/src/auth.rs` 与 `store.rs` 已实现并测试 `GrantEngine`：独立于原配对的设备身份、方向、用途、作用域、单调修订、TTL、终止性撤销与重启持久化；收到的授权还会校验确定性 `grant_id` 与 24 小时 TTL 上限。
- `crates/openuu-core` 已接入真实授权持久化与门禁：`AgentGrantStore` 使用 runtime 身份目录的独立 `agent-monitor.sqlite3`，Host 只能通过批准接口生成接受授权，Observer 收到授权后校验、持久化并安装；所有数据帧在发送入队、writer 实际发送前和入站提交 sequence 前按真实 `GrantEngine` 核权，撤销/过期/旧修订/错误身份/错误代次/越权 scope 均拒绝。撤销为终止性状态； revoked 记录在重连握手后重放，`GrantEngine::approve` 对 revoked 的拒绝仍由授权库单测覆盖。
- 逻辑会话已把 `Hello`/`HelloAck` 的 `device_id`、`host_generation` 与 `PeerSession.peer_device_id` 和期望代次强制绑定；Host 必须先发出接受的 `HelloAck` 才接受 `SubscribeRequest`，Observer 必须先接受 `HelloAck` 才可订阅。**当前候选的 `host_generation` 仍固定为 1（`AtomicU32::new(1)`），未实现持久化代次轮换**；错配拒绝测试只证明绑定校验路径。底层传输的 `peer_device_id` 在全部路径（尤其 Iroh/PIN 证书路径）上的密码学设备 ID 绑定仍未被本次真机验收证明，不能把本机回环结果写成真实双机身份认证已通过。
- 已由离线/本机回环证明：未授权发送返回 `-6`、作用域拒绝与 `orca` 限定通过、过期/非法 scope/旧 revision 拒绝、手工作弊授权/撤销拒绝、拒绝授权后保持未授权并可重新请求、撤销非活动授权不影响另一活动会话、Host 撤销后 Viewer 徽标通路继续且 Agent 断开、重启后 revoked 状态保留且重连自动重放撤销并断开（不再尝试重试订阅后 `approve -6`，该终止性拒绝由 `agent-monitor`/`agent_auth` 单测覆盖）、离线 Observer 撤销后重连对账为双方 revoked rev2、错误 `host_generation` 不转发 Hello 且不扰动 Viewer。
- r5 Coding 自动授权已由 4 个新增 `agent_channel_ffi` 集成测试覆盖（`agent_channel_ffi` 合计 20 passed）：同设备 HostInbound Viewer 活跃时自动批准 coding 订阅且 Agent 断开/撤销不影响原 Viewer；无 Viewer 或身份不匹配返回 `-6` 并保留 pending 供之后人工/同身份 Viewer 批准；非 coding 订阅返回 `-6` 且人工批准仍可；撤销后 Viewer 仍可收 badge；仅出站 Client 连接即使 peer id 相同也因 `SessionOrigin=ClientOutbound` 被拒绝。自动批准复用与人工批准一致的真实 `GrantEngine` 路径，不伪造授权。
- 现场证据边界：已观察本机 r5 + 远端旧 r4 Host 的人工批准真实远控路径（Coding 按钮 → 等待/超时 → 用户手动批准 → 绿色“Coding 监控中” + 面板“Host 已批准订阅…” + 原远控在线），以及用户远端只读报告中 **r5 远端自动授权链路**：首连 `agent_monitor/connect` 后约 `0.524s` 写入 active grant，断线重连后约 `0.059s` 自动更新为 revision=3/active，全程未人工批准（详见 §1.4）。**两端均为 r6 的自动批准 + 真实任务投影双机路径尚未实测**；旧 Host 不具备 `openuu_agent_approve_coding_grant`，因此保持人工批准是旧端兼容行为。
- 残余约束：`AgentGrantStore` 按单运行时懒加载并缓存授权；同一配置目录被多个运行时共享时不会跨实例实时刷新，当前按单运行时/单实例使用，未实现多运行时一致性。Swift 授权/连接/Coding UI 已接入生产 FFI 并随完整 arm64 App 编译，但仍未证明：真实设备身份、`host_generation` 真实轮换、两端 r6 自动批准与真实任务投影、完整真机双机/旧端/中继与真实宿主；这些继续标 `UNVERIFIED`，不能由离线/回环 `PASS`、r5 自动授权现场或旧 Host 手动批准现场替代。审批持久化/install 后入队失败的原子性仍是残余风险。

### 1.4 r5 远端只读联调现场（历史证据，不等同 r6 双机）

以下来自用户提供的 2026-12-24 远端只读联调报告，仅记录脱敏字段，不包含访问密码、设备代码、PIN、附件原始路径或会话正文：

- **测试 A（r5 自动授权链路）`PASS`**：远端 arm64 macOS 27.0（26A428）安装 r5，DMG SHA 匹配 `cc8a…9119`，二进制匹配 `337d…f195c`，`codesign --verify --deep --strict` 通过，`_openuu_agent_approve_coding_grant` 可见，版本 `0.12.5` build `1205`。
  - 首连：`10:39:43.077` 出现 `agent_monitor/connect` → `10:39:43.601` 授权库写入 `active` grant（约 `0.524s`）。
  - 断线重连：`10:50:32.058` 出现连接事件 → `10:50:32.117` 自动更新为 `revision=3 / active`（约 `0.059s`）。
  - 全程未在远端人工批准；无待审批、超时或授权失败。grant：`purpose=status_projection`、`direction=host_to_observer`、`status=active`，scope 含 `status.read`、`codex` 等。
  - 远端可见“本机被控：已开启”、Agent Monitor connected；并发远控计数 `0 台 / 0 窗`。本地绿色 UI 文字无法由远端直接观察。
  - 异常：`10:43:25` 出现 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 诊断报告，连接短暂断开，控制端随后重连并再次自动获授；**根因未查清，保持 `UNVERIFIED`**，需脱敏堆栈顶部继续排查。
- **测试 B（r5 任务投影缺口）**：远端 `codex-cli 0.172.0`，GUI 进程 `ChatGPT`（`com.openai.codex`）版本 `26.1218.51550` build `48034` 正在运行；真实非交互 Codex 会话成功结束（exit 0，约 `15.122s`），但 OpenUU `tasks=0 / events=0 / streams=0 / source_health=0 / notifications=0 / pending_outbox=0`。
  - `state_5.sqlite`：总 thread 32；最近 24h/1h/10min 活跃数 `4 / 4 / 2`；`updated_at_ms`、`thread_source`、`source` 可读且 32 行非空；表内没有实时任务状态列，只能用于发现线程。
  - JSONL 可恢复的生命周期字段主要是 `event_msg/task_started`、`task_complete`、`turn_aborted`；样本中 `turn_aborted.reason` 仅见 `interrupted`；JSONL 没有稳定的等待审批、等待输入或 failed 事件，`message.status` 只是消息项状态。
  - 首选状态源（尚未接入）：Codex app-server 只读协议 `thread/list`、`thread/read`、`thread/loaded/list`、`thread/turns/list` 与 `thread/status/changed`、`turn/started`、`turn/completed`；`Thread.status.activeFlags` 可映射 `waitingOnApproval` / `waitingOnUserInput`，`Turn.status` 可映射 `inProgress / completed / failed / interrupted`。
  - 远端当时无可用 app-server listener（`app-server-control`、`app-server-daemon` 不存在，旧 `ipc.sock` 连接 `ECONNREFUSED`），未发送任何控制/审批命令；未发现 OpenUU/Codex hooks 配置。
- **r6 对应改进**：r6 新增只读 Codex JSONL collector（`running/completed/cancelled`、stale/`stopped_unconfirmed`，不伪造 waiting/failed）、Snapshot/Delta FFI 生产编解码与 Swift 投影注入（§1.2 第 31–37 项），并在本机真实会话 JSONL 上只读采样通过；但 **r6 两端双机端到端（远端安装 r6、自动授权、真实任务进入本地监控面板）仍未实测，保持 `UNVERIFIED`**。

### 1.5 验收总判定

- 可声明 `PASS` 的是离线逻辑/回环/回放、独立 Swift 逻辑、r6 本机真实 Codex JSONL 只读采样与本机 arm64 App 构建/安装/打包：`BASE`、`SPEC`（含用户要求的 Coding 设备卡最小例外记录）、`QA`、`ENV`、`BUILD`（r6 arm64 离线构建/安装/打包；双架构/正式签名除外）、`GOLDEN`、`WIRE`、`GRANT`（离线接线 + 22 项 FFI 回环 + r5 远端自动授权现场单独标注）、`CHANNEL`（本机回环 22 项 + r5 远端自动授权现场）、`HARNESS`、`STATE`、`SYNC`、四来源回放、`HOOK`、`ENTRY`（完整 App 编译、16 组逻辑断言与 UI harness 固定尺寸/焦点模态断言，含 r6 投影解码/授权/通知/revoked 态、Coding 模式策略、fresh 默认启用、远端代理激活策略、圆角裁切与全局外部点击断言）、`SLICE`（模拟链路 + 本机 collector 闭环）。
- `MACUI` 已随完整 r6 SwiftUI App 编译链接并安装；面板样式/布局沿用 r4，r6 UI harness 复跑通过；r6 面板已接入真实 Snapshot/Delta 解码与通知过滤（本机真实采样只读验证 collector 输出）。历史 r4 真实点击/窗口层级/7 张截图验证保留（`layer=3` 在 `layer=0` 主窗之上；设置/确认/来源详情全程 620x680 且可点击，指针点击后无蓝色焦点框；状态图标可开/关，外部点击可关闭）；深色/高细节壁纸、多屏/刘海/Spaces、辅助功能开关、VoiceOver、状态图标右键菜单与 **r6 双机真实任务面板**仍 `UNVERIFIED`。`DIRECTONLY` 产品开关仍 `BLOCKED`；`x86_64` 双架构与 Developer ID/公证仍 `BLOCKED`。
- 真实任务数据链路方面：r6 已实现 Codex 只读 JSONL collector、Snapshot/Delta 严格 FFI 编解码、Swift 投影解析/授权映射/通知注入（v6 本机采样与独立单测 `PASS`）；但仅覆盖 Codex JSONL 可恢复的 `running/completed/cancelled` 与 stale/`stopped_unconfirmed`，JSONL 无稳定 waiting/failed 来源（不伪造），Orca/Claude/Antigravity 生产采集器与 app-server 接入仍未实现，**r6 双机端到端未验收**。`LIVE`、`ALL`、真实 `STATUSQA`/`COMPATQA`、`E2EQA`、`PKG`、`MAC1` 保持 `UNVERIFIED`/`BLOCKED`；**`MAC1` 未通过**。
- `ACT*`、`WIN*`、`DIST`、`POWER`、`PHONE` 为非 M1 后续项，未开始且不阻塞本次首版工程交付。

## 2. 任务图逐项状态（38 项）

以下逐项条目保留为 r6 历史基线记录；r7/r8/r9/r10/r11 的增量验证与当前候选状态见 §1.0-r11 及 `reports/` 汇总。每项列出任务 ID、状态、固定基线、r6 候选提交、环境、命令、预期、实际、日志/报告位置和阻塞/边界。未特别说明的候选均为 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已推送至私有仓库并创建私有预发布 Release `agent-monitor-r6`），已构建并安装本机 arm64 ad-hoc App，但无正式/双架构签名发布包；r11 文档同步改动随本次收口提交推送。

### BASE

- 状态：`PASS`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；Git 可用；全新克隆并保留上游历史。
- 命令：`git rev-parse HEAD`、`git rev-parse HEAD^{tree}`、`git branch --show-current`、`git remote -v`，并核对许可证与上游 `AGENTS.md`。
- 预期：精确检出固定提交、创建本地二开分支、保留历史/`upstream`，记录 MIT、基线树与约定。
- 实际：BASE 建立时 `HEAD=7826422d...`，基线树 `cbbf85537fff5a5b1607ee376ea8b24cce20801e`，分支 `feat/agent-monitor-v0.6`，上游历史来源 `https://github.com/onekb/OpenUU.git`；当前 r6 已以该基线提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 推送至私有仓库 `https://github.com/gjxsc/OpenUU`，未覆盖 `main`。
- 日志 / 报告：`reports/baseline/inventory.md`。
- 阻塞 / 边界：无；BASE 已完成；r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 已推送并创建私有预发布 Release `agent-monitor-r6`，但尚非正式签名/公证发布包；本机 `/Applications/OpenUU.app` 为 r6 ad-hoc 测试安装。

### SPEC

- 状态：`PASS`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；文档/源码审阅，无真实宿主或私密数据。
- 命令：将路线图 §1、§3、§4 与 `docs/ai/agent-monitor-boundary.md` 逐条对照核对。
- 预期：明确原功能冻结边界、增量命名空间、协商、独立授权、Liquid Glass 面板、`follow_openuu` 与 `direct_only` 边界及禁止修改清单。
- 实际：规范覆盖命名空间、可选握手、64 KiB 边界、授权拒绝矩阵、状态/存储最小化、原生材质、唯一状态图标与发送策略；未提出第二套中继、剪贴板或 Viewer。r5 按用户明确要求对 `WorkspaceMainView` 已连接设备卡第二行增加 Coding 模式入口，并在 `docs/ai/agent-monitor-boundary.md` §12 记录该最小例外及 Host 自动授权安全门禁，未新增导航页或第二状态图标。
- 日志 / 报告：`docs/ai/agent-monitor-boundary.md`。
- 阻塞 / 边界：规范为冻结文本；其验收清单未勾选不代表真实验收通过，真实资源项仍按下文保持待测。

### QA

- 状态：`PASS`（场景规范完成；不是真实验收通过）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；仅读取/校验文档与 JSON，无真实会话数据。
- 命令：逐项核对 `docs/ai/scenarios/manifest.json` 与各场景文档的 ID、前置条件、断言、失败条件与证据格式。
- 预期：覆盖全部 S/MON/UI/GLASS/NET/COST/REG/E2E/ACT/WIN/REL 编号，监控与原功能回归分开，明确缺资源标记。
- 实际：`manifest.json` 共 **48** 项：S01–S05、MON01–MON03、UI01–UI06、GLASS01–GLASS04、NET01–NET06、COST01–COST05、REG01–REG05、E2E01–E2E05、ACT01–ACT04、WIN01–WIN03、REL01–REL02；其中 39 项 `m1_blocking=true`，9 项 ACT/WIN/REL 为非阻塞后续项。
- 日志 / 报告：`docs/ai/scenarios/README.md`、`agent-status.md`、`direct-only-cost.md`、`e2e.md`、`later-actions-windows-release.md`、`mac-entry-glass.md`、`network-compat.md`、`regression.md`、`manifest.json`。
- 阻塞 / 边界：仅完成可复现场景规范；真实场景执行结果与缺资源项由 `STATUSQA`/`COMPATQA`/`E2EQA` 记录，未把定义完成写成验收通过。

### ENV

- 状态：`PASS`（环境盘点完成）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3（26C62）arm64；主机/工具链/设备/签名资源只读清点。
- 命令：`rustc --version`、`cargo --version`、`swiftc --version`、Xcode/`dotnet`/`msbuild`/Android/OHOS 工具定位及环境资源只读检查。
- 预期：逐项标记 Rust、Swift/Xcode、C#/.NET、签名、受控宿主与双机设备可用/缺失/待授权，不读取真实会话或密钥。
- 实际：Rust/Cargo 1.96.0 可用；Swift 6.4.4 仅 Command Line Tools，默认 SDK 不匹配但指定 CLT MacOSX26.5 SDK 后已实测可构建 arm64 App（r6 `Build complete! (75.22秒)`）；无完整 Xcode、无 `x86_64-apple-darwin` 与其他移动/Windows target；无 .NET 8、Windows/WSL、隔离测试账户/两端 r6 双机、旧端、Developer ID/公证与中继计量环境；通过用户提供的远端 Mac（r5 远端只读报告：自动授权链路 PASS、任务投影缺口确认；另一次旧 r4 Host 人工批准现场）观察真实远控路径，该机非隔离测试环境。
- 日志 / 报告：`reports/environment.md`；基线构建证据见 `reports/baseline/build/`。
- 阻塞 / 边界：无完整 Xcode 正式归档流程；四类真实宿主、两端 r6 隔离双机、旧端、带标签计量与 Developer ID/公证均未授权/不可用；r5 远端自动授权现场、单次旧 Host 手动批准观察及 r6 本机采样均不能外推为 r6 双机端到端验收。

### BUILD

- 状态：`PASS（离线 Rust、arm64 macOS App 构建与本机安装） / BLOCKED（x86_64 双架构、正式签名/公证）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；Apple Swift 6.4.4（仅 Command Line Tools），用 `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` 绕过默认 SDK 不匹配；缺完整 Xcode、`x86_64-apple-darwin` 与 Developer ID/公证资源。
- 命令：`cargo test --offline -p openuu-core --test agent_channel_ffi`；`cargo test --offline -p openuu-core --lib agent`；`bash tests/compat/run_golden.sh`；`MACOS_ARCH=arm64 SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r6-build-clang-cache-final bash scripts/build-macos.sh`。
- 预期：固定上游可重复通过的原测试保留；新增核心/包测试可离线重复；arm64 macOS 客户端可构建、签名校验并本机启动。
- 实际：r6 `agent_channel_ffi` **22 passed / 0 failed**、`openuu-core --lib agent` **21 passed / 0 failed**；`run_golden.sh` 退出 0（compat_golden 7、protocol 5、菜单/Dock/链接/注入键）；r6 独立 Swift 入口/运行态 **16 组**、`AgentMonitorCodexCollectorTests` **9 passed**、本机真实会话只读采样 23 tasks（22 completed / 1 running，`source_healthy=true`）、UI harness 通过；r4 历史全量去重 **345 passed / 0 failed / 4 ignored**（核心 lib 199 + FFI 16 + golden 7 + 新包 123）保留为历史基线，r6 未重跑全部附带包。r6 完整 arm64 App 重建成功（清空 `apps/macos/.build` 与干净模块缓存后 Rust release + Swift release `Build complete! (75.22秒)`），新增 `AgentMonitorProjectionWire`、`AgentMonitorCodexCollector`、通知映射、revoked 状态与 Snapshot/Delta FFI 均完成编译链接；`build/OpenUU.app` 已 ad-hoc 签名并安装至 `/Applications/OpenUU.app`（版本 0.12.5 / build 1206），binary SHA256 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`，`codesign --verify --deep --strict` 通过，`nm -gU` 含 `_openuu_agent_approve_coding_grant`、`_openuu_agent_send_projection_snapshot_json`、`_openuu_agent_decode_projection_frame_json`；r6 DMG/ZIP 已生成并核验。`openuu-web` 仍被 workspace exclude，未纳入构建。
- 日志 / 报告：`reports/agent-monitor/tests/agent_channel_ffi.log`、`openuu-core-agent-lib.log`、`run_golden-r6.log`、`swift-agent-monitor-entry.r6.log`、`codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`、`agent-monitor-ui-harness-r6.log`、`macos-app-build.r6.log`、`macos-app-verification.r6.log`、`macos-app-install.r6.log`、`macos-dmg-r6-verify.log`、`macos-zip-r6-verify.log`；环境见 `reports/environment.md`。
- 阻塞 / 边界：缺 `x86_64-apple-darwin`（无法 `MACOS_ARCH=all` 生成双架构）与 Developer ID/公证、签名发布环境；当前 App 是 r6 功能提交 `38083fcc...` 的本地 arm64 ad-hoc 构建，DMG/ZIP 已随私有预发布 Release `agent-monitor-r6` 上传，但不是正式签名/公证发布包；r6 双机端到端（远端安装 r6 自动授权 + 真实任务投影进入本地面板）、完整 Liquid Glass/深色壁纸/多屏人工视觉、辅助功能、真实宿主与完整双机原功能回归仍 `UNVERIFIED`。

### GOLDEN

- 状态：`PASS（离线黄金/旧解析器） / UNVERIFIED（真实旧端与真机回归）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0，Swift CLT 6.4.4；合成字节与经典 Swift 测试，无真实旧端。
- 命令：`bash tests/compat/run_golden.sh`；其中含 `cargo test --locked -p openuu-core --test compat_golden`、`protocol::tests`、`tests/compat/run_menubar_golden.sh`、`scripts/test-session-link.sh`、`scripts/test-injected-key-flags.sh`。
- 预期：原握手/文本/剪贴板/Ping/媒体字节固定，旧解析器忽略未知字段，菜单/Dock/链接/注入键基线不变；Agent 启用时 field 80 黄金字节固定。
- 实际：`compat_golden` 7 passed；`protocol::tests` 5 passed；`MenuBarAndDockTests` 全部断言通过；session-link 通过；`PASS InjectedKeyFlagsTests`；脚本退出 0。旧解析器模拟忽略未知握手字段与 field 80。
- 日志 / 报告：`reports/agent-monitor/tests/run_golden.log`、`compat_golden.log`、`protocol_tests.log`、`reports/baseline/characterization/README.md`（历史基线记录，当前计数以最新日志为准）。
- 阻塞 / 边界：未使用未修改官方 v0.12.5 旧端二进制做双向互操作；真实菜单点击、远控、剪贴板、WAN 回退和性能基线未执行，`NET06` 等保持 `UNVERIFIED`。

### WIRE

- 状态：`PASS（离线协议/旧解析器） / UNVERIFIED（真实旧端二进制）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；全合成字节，无真实会话。
- 命令：`cargo test -p openuu-core --lib agent_wire --offline --locked`；`cargo test -p openuu-core --lib protocol::tests --offline --locked`；`cargo test -p openuu-core --test compat_golden --offline --locked`。
- 预期：独立 Agent 命名空间与版本/能力协商可用；拒绝错误版本、空/截断/超限帧、非法字段、group 畸形；未协商或旧端不产生 Agent 业务帧且原字节不变。
- 实际：`agent_wire` 8 passed；`protocol::tests` 5 passed；`compat_golden` 7 passed；field 80 重复/类型/64 KiB 原始预检与 group 检查通过；旧解析器忽略未知 field 80 后重编码保持原 Hello 字节。
- 日志 / 报告：`reports/agent-monitor/tests/agent_wire.log`、`protocol_tests.log`、`compat_golden.log`、`run_golden.log`、`reports/implementation/README.md`。
- 阻塞 / 边界：真实未修改旧端二进制互操作与双机链路尚未验证；当前 `PASS` 仅离线解析/黄金协议层。

### GRANT

- 状态：`PASS（agent-monitor 授权库/store + openuu-core 通道/FFI + 本机回环含 r5/r6 snapshot/delta 与 coding grant 门禁 + Swift 生产 FFI 接线 + r5 远端自动授权现场） / UNVERIFIED（真实设备身份、r6 双机端到端与完整真机双端）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；runtime 本机回环与独立 SQLite 临时目录；本机 r6 arm64 App；用户提供的远端 Mac 提供 r5 远端只读报告（自动授权链路 PASS）及另一次旧 r4 Host 人工批准观察；无两端 r6 隔离双机。
- 命令：`cargo test --offline -p openuu-core --test agent_channel_ffi`；`cargo test --offline -p openuu-core --lib agent`；`cargo test -p agent-monitor --offline --locked`（r4 历史）；`cargo test -p openuu-core --lib agent_auth::tests --offline --locked`；`cargo test -p openuu-core --lib agent_transport::tests --offline --locked`（历史）。
- 预期：绑定双端身份、方向、用途、范围、单调修订、TTL、撤销；未配对/旧端/仅订阅/过期/回退/重启后旧修订均拒绝，撤销不删原信任。
- 实际：r6 `agent_channel_ffi` **22 passed**（r5 20 项 + Snapshot/Delta 2 项）、`openuu-core --lib agent` **21 passed**；r4 历史 `agent-monitor` 25、`agent_auth` 2、`agent_transport` 4/5 等与完整核心 lib 199 保留为基线。既有测试覆盖 `GrantEngine` 歧义拒绝、确定性 `grant_id`/TTL 上限、Subject 视角授权、真实 runtime 身份绑定、Host 批准/拒绝/撤销/持久化查询、未授权发送 `-6`、scope 限定、过期限期、旧 revision 拒绝、手工接受授权/撤销与冲突 HelloAck 绕过拒绝、拒绝后可重新请求、撤销后 Viewer 通路不中断、撤销非活动授权不影响另一活动会话、离线 Observer 撤销后重连自动重放并对账为双方 revoked rev2、跨 Host 重启 revoked 状态保留且重连自动重放撤销并断开、错误 `host_generation` 不转发 Hello。r5 新增覆盖 `openuu_agent_approve_coding_grant` 的严格前置条件（Host 本机/pending/`coding-mode:` 前缀/设备身份一致/`rt.active_session` 为 `HostInbound` 且 peer id 一致）、不满足返回 `-6` 保留 pending 与人工批准、自动批准后原 Viewer 存活/Agent 断开不影响 Viewer、撤销后 Viewer 仍可收 badge、非 coding 订阅不自动批准、出站 Client 即使 peer id 相同也因 origin 拒绝；r6 修复该自动授权的 TOCTOU（在单一临界区持有 session/logical/Viewer/SessionOrigin 锁直至持久化、install 与入队完成），并新增严格 Snapshot/Delta 编解码与角色/授权拒绝测试。**r5 远端只读现场**：首连约 `0.524s`、断线重连约 `0.059s` 自动写入 active grant 且全程未人工批准（§1.4 测试 A）；**新缺陷**：`10:43:25` 出现 `EXC_BREAKPOINT/SIGTRAP` 诊断且根因未查清（§1.4）；r5 任务投影缺口见测试 B，r6 双机自动授权+真实任务投影仍未实测。
- 日志 / 报告：`reports/agent-monitor/tests/agent_channel_ffi.log`、`openuu-core-agent-lib.log`、`agent-monitor.log`、`agent_transport_tests.log`、`openuu-core-full.log`（r4 历史）、`reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、`reports/implementation/README.md`、`reports/agent-monitor/status/README.md`。
- 阻塞 / 边界：真实设备身份、r6 双机自动授权+任务投影与完整 Swift 双机接线仍 `UNVERIFIED`；`host_generation` 在当前候选固定为 1，未实现持久化轮换；`AgentGrantStore` 单运行时缓存授权，同一配置目录多运行时共享不会跨实例刷新；`PeerSession.peer_device_id` 在 Iroh/PIN 等所有底层路径上的密码学来源未由真机证据覆盖；审批持久化/install 后入队失败的原子性仍是残余风险；不得把本机回环、SQLite 测试、r5 自动授权现场或旧 Host 手动批准现场等同于 r6 双机端到端验收。原 `openuu_agent_connect_client` 参数仍只是通道参数，实际授权由批准记录与会话内真实 `GrantEngine` 核权决定。

### CHANNEL

- 状态：`PASS（本机回环与离线单元，r6 定向 22 项含 Snapshot/Delta 与 Coding grant 门禁；r5 远端自动授权现场） / UNVERIFIED（真实 LAN/WAN/中继/r6 双机任务投影）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；本机 `127.0.0.1` runtime 回环；另有用户提供的远端只读报告（r5 自动授权链路 PASS + 任务投影缺口）与旧 r4 Host 手动批准观察，无两端 r6 隔离双机。
- 命令：`cargo test --offline -p openuu-core --test agent_channel_ffi`；`cargo test --offline -p openuu-core --lib agent`；`cargo test -p openuu-core --lib transport::tests::agent_monitor --offline --locked`（历史）。
- 预期：独立 Agent 逻辑会话复用 OpenUU 运行时/握手，不占 Viewer 槽位；关闭监控不驱逐原会话；回调重入/销毁安全；顺序、隔离与关闭语义稳定。
- 实际：r6 `agent_channel_ffi` **22 passed**（既有 16 + r5 4 个 coding grant + r6 2 个 Snapshot/Delta 编解码与严格校验测试）、`openuu-core --lib agent` **21 passed**；r4 历史 `transport::tests::agent_monitor` 3 passed、完整核心 lib 199 passed / 4 ignored 保留为基线。既有覆盖独立于远端会话、Host 禁用断观察者、Viewer+Agent 同 runtime 共存、回调重入状态查询、自动 Hello/快速帧顺序、连接中断无残留、destroy 等待在途 frame/status 回调、断连先于重连状态、Agent 入站队列溢出隔离、出站失败不提交 HelloAck/sequence、重复 HelloAck 拒绝，以及真实批准/拒绝/撤销/续期/手工作弊拒绝、撤销非活动授权不破坏另一活动会话、离线撤销跨重连对账、发送前整帧重核权、身份与 host_generation（当前固定为 1）绑定校验和 Viewer 隔离。r5 新增覆盖 `SessionOrigin` 与 `openuu_agent_approve_coding_grant` 的匹配/拒绝/保留 pending 回环路径；r6 新增 Snapshot/Delta 严格白名单、非法枚举/角色拒绝、notifications 编码与授权映射测试，并把 Coding 自动授权临界区修复为锁内完成持久化/install/入队。r5 远端只读现场记录自动授权链路 PASS（§1.4）与 `EXC_BREAKPOINT` 未定位异常；WebRTC 控制通道仍明确拒绝 Agent 帧，未验证真实 WebRTC 远控双机并存。
- 日志 / 报告：`reports/agent-monitor/tests/agent_channel_ffi.log`、`openuu-core-agent-lib.log`、`transport_agent_handshake.log`、`openuu-core-full.log`（r4 历史）、`reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、`reports/implementation/README.md`。
- 阻塞 / 边界：本机回环不等于真实中继/WAN/切网或 r6 双机端到端；r5 远端自动授权现场不等同 r6 双机任务投影；WebRTC 控制通道明确拒绝 Agent 帧，但真实浏览器/WebRTC 远控与双机并存仍未验证。

### DIRECTONLY

- 状态：`BLOCKED`（产品级 `direct_only` 开关不开放；离线策略状态机仅逻辑验证）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；无带标签中继探针、无双机、无真实发送路径观测。
- 命令：审阅 `reports/directonly/feasibility.md`；`cargo test -p agent-monitor --offline --locked`；`cargo test -p agent-harness-tests --offline --locked`。
- 预期：`follow_openuu` 继续复用上游栈；仅在确认承载 Agent 帧的真实路径为直连时严格发送，中继/未知/降级暂停并恢复对账；无法保证原子路径时不得提供假开关。
- 实际：离线 `SendPolicy` 验证了 `follow_openuu` 允许中继、`direct_only` 在中继/未知时暂停、核验恢复后对账与终端通知抑制；UI 将严格模式显示为不可用/禁用并说明原因，无假开关、无零中继业务声明。
- 日志 / 报告：`reports/directonly/feasibility.md`、`reports/agent-monitor/tests/agent-monitor.log`、`agent-harness-tests.log`、`reports/implementation/README.md`。
- 阻塞 / 边界：上游 `PeerSession` 共用控制队列/写者，无“发送时原子证明直连”的原语，也无带标签业务字节计量；`COST01–COST05` 真实计量保持 `UNVERIFIED`，产品开关保持 `BLOCKED`。

### HARNESS

- 状态：`PASS（离线逻辑）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；无外部网络、无真实剪贴板/宿主。
- 命令：`cargo test -p agent-monitor --offline --locked`；`cargo test -p agent-harness-tests --offline --locked`。
- 预期：虚拟时钟、可控事件源、假网络重复/乱序/路径切换、重连与崩溃重开可复现，且不访问外部网络或私密数据。
- 实际：库内 `harness` 5 passed；独立 `agent-harness-tests` 5 passed；覆盖运行/等待/完成去乱序、`follow_openuu` 中继语义、`direct_only` 阻塞/恢复、缺口请求快照、游标/授权重启保持。
- 日志 / 报告：`reports/agent-monitor/tests/agent-monitor.log`、`agent-harness-tests.log`、`tests/agent_harness/README.md`、`reports/implementation/README.md`。
- 阻塞 / 边界：只证明模拟逻辑，不代表真实 OpenUU 选路、真实中继计量、真实双机切换或真实宿主回调。

### STATE

- 状态：`PASS（离线逻辑）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；临时目录 SQLite WAL，无真实宿主正文。
- 命令：`cargo test -p agent-monitor --offline --locked`；`cargo test -p agent-slice-tests --offline --locked`。
- 预期：来源、宿主、设备、原生会话、轮次、待办、健康度、通知决策；独立 SQLite WAL；拒绝正文/路径/命令；重复、乱序、旧轮次、部分列表、崩溃恢复、通知去重。
- 实际：`model` 2 + `store` 7 passed；数据库 WAL、schema 无正文列、快照/增量幂等、缺口检测、outbox 轮转、撤销持久化、旧轮次不覆盖当前会话、解决项不重发均通过；slice 额外验证端到端入库与晚到旧轮次保护。
- 日志 / 报告：`reports/agent-monitor/tests/agent-monitor.log`、`agent-slice-tests.log`、`reports/implementation/README.md`、`reports/agent-monitor/status/README.md`。
- 阻塞 / 边界：真实宿主生产接线、真实持久化故障注入和真实磁盘/系统权限行为未验证；当前仅离线投影与存储逻辑。

### CODEX

- 状态：`PASS（离线回放/隐私 + r6 本机只读 JSONL collector 采样） / UNVERIFIED（受控真实宿主与双机端到端）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；合成夹具 7 个；r6 本机最近 Codex JSONL 只读采样（仅数量/阶段/耗时，无正文）。
- 命令：`cargo test -p agent-providers --offline --locked`；`AgentMonitorCodexCollectorTests`（9 项）；本机真实 Codex JSONL 只读采样。
- 预期：只读解析已加载/运行/审批/后台/终态与未知版本，无可信来源明确缺口，不调用恢复/启动/写入，不保留正文/路径/原始 ID。
- 实际：Codex 离线单测 **15 passed**；集成有 `all_codex_fixtures_are_private_and_read_only` 等 10 项整体通过；r6 `AgentMonitorCodexCollector` **9 passed**，本机真实采样 `1.863s`、23 tasks（22 completed / 1 running）、`source_healthy=true`、JSON 12813 bytes；仅映射 `task_started/task_complete/turn_aborted` → `running/completed/cancelled`，running 停滞 → `stopped_unconfirmed`，**不伪造 waiting/failed**。
- 日志 / 报告：`reports/agent-monitor/tests/agent-providers.log`、`codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`、`crates/agent-providers/fixtures/README.md`、`reports/implementation/README.md`。
- 阻塞 / 边界：未接受控真实 Codex 账户/app-server 只读协议（`thread/status/changed` 等可提供 waitingOnApproval/waitingOnUserInput/failed 的来源）；r6 双机端到端与真实任务面板未验证，`LIVE`、`ALL` 保持 `UNVERIFIED`。

### ORCA

- 状态：`PASS（离线回放/隐私） / UNVERIFIED（真实宿主）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；6 个合成夹具，未调用真实 Orca。
- 命令：`cargo test -p agent-providers --offline --locked`。
- 预期：只读适配 chat/terminal、截断、不可见宿主、已确认/未确认终态与可信原生映射；不得按目录或时间合并，缺终态不判完成。
- 实际：Orca 单测 **11 passed**；集成有 `all_orca_fixtures_are_private_and_read_only`、`s02_only_verified_mapping_merges_native_and_orca_turns` 等通过；映射与未确认终态规则成立。
- 日志 / 报告：`reports/agent-monitor/tests/agent-providers.log`、`crates/agent-providers/fixtures/README.md`、`reports/implementation/README.md`。
- 阻塞 / 边界：未调用真实 Orca chat/terminal 接口；真实四来源覆盖与端到端入库缺失，`UNVERIFIED`。

### CLAUDE

- 状态：`PASS（离线回放/隐私） / UNVERIFIED（真实宿主）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；7 个合成夹具，未调用真实 Claude Code。
- 命令：`cargo test -p agent-providers --offline --locked`。
- 预期：只读解析交互/后台/审批/提问/取消/限额/未知版本；idle、后台未结束与主回复结束均不误报完成。
- 实际：Claude 单测 **11 passed**；集成有 `all_claude_fixtures_are_private_and_read_only` 等通过；失败/取消/限额区分、审批不判完成、未知版本降级均通过。
- 日志 / 报告：`reports/agent-monitor/tests/agent-providers.log`、`crates/agent-providers/fixtures/README.md`、`reports/implementation/README.md`。
- 阻塞 / 边界：未接真实 Claude Code；真实 Hook 执行、版本/覆盖矩阵及真实 UI 链路未验证，`UNVERIFIED`。

### AGY

- 状态：`PASS（离线回放/隐私） / UNVERIFIED（真实宿主）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；5 个合成夹具，未调用真实 Antigravity。
- 命令：`cargo test -p agent-providers --offline --locked`。
- 预期：按根会话归并活动/后台/终止原因/限额，缺终态不判成功，未知版本与不可见条目有记录且不猜测。
- 实际：Antigravity 单测 **14 passed**；集成有 `all_antigravity_fixtures_are_private_and_read_only` 等通过；根/子会话合并、后台优先、重复 Hook 只确认一次、旧版本/缺失版本降级均通过。
- 日志 / 报告：`reports/agent-monitor/tests/agent-providers.log`、`crates/agent-providers/fixtures/README.md`、`reports/implementation/README.md`。
- 阻塞 / 边界：未接真实 Antigravity；真实宿主覆盖、版本矩阵与生产接线未验证，`UNVERIFIED`。

### HOOK

- 状态：`PASS（离线库/合成文件系统） / UNVERIFIED（真实宿主配置与守护进程）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；临时目录与 `UnixStream::pair`；未改真实用户配置。
- 命令：`cargo test -p agent-hook --offline --locked`。
- 预期：封闭字段白名单、脱敏引用、安装预览/diff/备份/原子应用/幂等卸载/保留第三方 Hook；离线/超时/坏回执安全 spool；不注入正文与审批返回。
- 实际：**11 unit + 15 integration = 26 passed**；预览只读、旧 preview 拒绝、冲突/重复/畸形拒绝、全文件备份、幂等、spool 去重与损坏恢复、超时快速返回、显式根目录防逃逸、假 HOME 不受影响均通过。
- 日志 / 报告：`reports/agent-monitor/tests/agent-hook.log`、`crates/agent-hook/README.md`、`reports/implementation/README.md`。
- 阻塞 / 边界：无独立可执行 hook/CLI/守护进程；真实 Codex/Claude/Orca/Antigravity 配置 schema、真实 pathname Unix socket bind/connect 与异步 Hook 生命周期未测；Windows 投递未执行。

### SYNC

- 状态：`PASS（离线逻辑） / UNVERIFIED（真实路径/时钟/通知）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；虚拟时钟与 FakeNetwork；无真实双机网络。
- 命令：`cargo test -p agent-monitor --offline --locked`；`cargo test -p agent-harness-tests --offline --locked`；`cargo test -p agent-slice-tests --offline --locked`。
- 预期：快照水位、增量范围/确认、15 秒心跳、45 秒离线闩锁、断线对账、通知去重、取消/过期不重放；路径切换只保留正确状态。
- 实际：`sync` 5 passed；harness 与 slice 覆盖 `follow_openuu` 中继语义、重连请求快照、历史完成不补提醒、20 分钟仅提示复查、解决待办不重发、冲突/重复幂等；切片端到端入库和通知计数通过。
- 日志 / 报告：`reports/agent-monitor/tests/agent-monitor.log`、`agent-harness-tests.log`、`agent-slice-tests.log`、`reports/implementation/README.md`。
- 阻塞 / 边界：真实网络时钟、真实丢包/切网、真实通知延迟与真实宿主事件入库未验证；不能从 FakeNetwork 推导真实中继或计量结论。

### ENTRY

- 状态：`PASS（r6 完整 arm64 App 编译链接、16 组入口/运行态逻辑、UI 面板固定尺寸/焦点模态 harness、fresh 默认启用/显式关闭恢复、菜单黄金、本机真实 Codex JSONL 只读采样；r5 远端自动授权现场与 r4 历史真实点击/圆角/设置/焦点修复基线） / UNVERIFIED（真实右键菜单/通知/辅助功能、r6 双机端到端与真实任务面板）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；Swift 6.4.4 仅 Command Line Tools，使用 CLT MacOSX26.5 SDK 与干净 `/private/tmp/openuu-r6-build-clang-cache-final`；无完整 Xcode；本机已有 r6 arm64 App 与本机真实 Codex JSONL 只读采样；用户远端只读报告提供 r5 自动授权现场与任务投影缺口，旧 r4 Host 人工批准现场为历史。
- 命令：`bash tests/compat/run_golden.sh`；`scripts/build-macos.sh`（`MACOS_ARCH=arm64` + SDKROOT + r6 clean cache）；独立测试 `AgentMonitorEntryTests`、`AgentMonitorCodexCollectorTests`；本机真实 Codex JSONL 只读采样；`bash tests/agent_monitor_ui/run.sh`；历史 r4 上真实鼠标点击序列保留。
- 预期：关闭监控时原菜单/点击/图标/Dock/窗口不变；启用时复用唯一状态图标，左键面板、右键保留全部原菜单，零待办不改图标，提供恢复左键原菜单偏好；已连接设备卡提供 Coding 模式入口，点击校验远端身份/PIN、必要时启用监控、创建独立 Observer 订阅 `coding-mode:<uuid>`，等待 Host 授权/失败可重试，成功后变绿色“Coding 监控中”并可打开面板，原远控不被替换/断开；Host 自动批准仅在安全前置条件满足时进行，否则保留人工批准。
- 实际：r6 完整 App 编译链接成功（`Build complete! (75.22秒)`，版本 0.12.5 / build 1206），`OpenUUAppDelegate` 的 `state.hostBridge` 仍传入 `AgentMonitorEntryController`；**16 组断言全部通过**：在 r5 13 组基础上新增 `coding mode policy transitions`、`projection wire decoding & mapping`、`projection authorization & notifications`，覆盖 Snapshot/Delta 严格解析、Delta notifications 保留与过滤去重、preferred 授权按 `id+revision` 精确匹配且禁止回退 Host 授权、撤销后进入不可重试 `revoked` 文案、`-6` 且存在已撤销 observer grant 时的 revoked 对账；既有入口偏好、左右键路由、徽标、布局、成本策略、通知核权/撤销、状态保持/锁屏、面板保持/主窗抑制、圆角裁切、全局外部点击、固定 hosting 尺寸与焦点模态、waiting runtime/启动门、runtime payload 映射与动作、Coding ID/请求/5 类拒绝/phase/pending 编解码均无回归。`AgentMonitorCodexCollectorTests` **9 passed**；本机真实会话只读采样 23 tasks（22 completed / 1 running、`source_healthy=true`、`1.863s`、JSON 12813 bytes）；`AgentMonitorPanelUIHarness` r6 通过（四状态 620x680、焦点模态）；`MenuBarAndDockTests` 全部通过。`SidebarTab` 未改；`WorkspaceMainView` 仅 `ManagedDeviceCardView` 已连接操作区第二行增加 Coding 模式入口（`docs/ai/agent-monitor-boundary.md` §12），未新增导航页或第二状态图标。r6 `revoked` 态文案明确撤销记录保留、不自动恢复、原远控不受影响；当前无“解除撤销/重置授权”入口。历史 r4 真实点击验收保留为 UI 基线。
- 日志 / 报告：`reports/agent-monitor/tests/swift-agent-monitor-entry.r6.log`、`codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`、`agent-monitor-ui-harness-r6.log`、`run_golden-r6.log`、`macos-app-build.r6.log`、`macos-app-install.r6.log`、`macos-app-verification.r6.log`、`reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、`reports/compatibility/glass/r4-ui-acceptance-evidence.txt`、`reports/compatibility/README.md`、`reports/implementation/README.md`。
- 阻塞 / 边界：真实状态图标右键 NSMenu、系统通知点击、多屏与通知权限未完成人工验收；r6 双机端到端（远端安装 r6 自动授权 + 真实任务投影进入面板）与完整双机/原远控/剪贴板/文件回归仍待实测；16 组逻辑断言、本机采样与 UI harness 不等同于完整 GUI/双机人工验收。

### MACUI

- 状态：`PASS（r6 完整 SwiftUI App 编译链接、UI harness、r6 投影解码/通知/revoked 逻辑与本机真实 Codex JSONL 采样；r5 远端自动授权现场；r4 历史 Liquid Glass 实现与固定 620x680/无蓝色焦点框/圆角/外部点击/状态图标真实点击验收） / UNVERIFIED（深色/壁纸/多屏人工视觉、辅助功能开关、VoiceOver、r6 双机真实任务面板）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；Swift 6.4.4 仅 Command Line Tools + MacOSX26.5 SDK；无完整 Xcode；未切换系统深色/壁纸/多屏/辅助功能开关；已有本机 r6 arm64 App；用户远端只读报告提供 r5 自动授权现场与任务投影缺口，旧 r4 Host 手动批准为历史现场。
- 命令：`scripts/build-macos.sh` 完整 r6 arm64 构建；独立 `AgentMonitorEntryTests`（16 组）与 `AgentMonitorCodexCollectorTests`（9 项）；`bash tests/agent_monitor_ui/run.sh`；本机真实 Codex JSONL 只读采样；历史 r4 清偏好打开面板并 `screencapture -x`，通过系统鼠标事件逐项点击设置/开关/完成/确认/取消/来源详情/面板内/外部 ChatGPT 窗口/状态图标，检查窗口尺寸、弹层可见性与前台应用并留存 `r4-ui-acceptance-evidence.txt`；`git diff --name-only 7826422d...` 与源码审阅 `Views/AgentMonitorPanel/`、`WorkspaceMainView`。
- 预期：macOS 26+ 使用真实 Apple Liquid Glass（SwiftUI `glassEffect` 或 `NSGlassEffectView`），真实透出/折射面板后方窗口，亮暗与复杂背景可读；降低透明度、锁屏与旧系统回退系统材质；支持增强对比度、减少动态效果、键盘、VoiceOver；任务/来源/授权/连接成本区齐全；按用户要求仅在设备卡操作区增加 Coding 模式入口，不改 `SidebarTab`、原导航或其他工作区页面。
- 实际：`SystemGlassBackground.swift` 的 `AgentMonitorGlassSurface` 继续使用 macOS 26+ `glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 26, style: .continuous))`、7% 自适应轻染色与 42%/68% 半透明卡片；低于 macOS 26/降低透明度回退 `NSVisualEffectView(.behindWindow)`，锁屏不透明隐私遮蔽；r5/r6 未改 Liquid Glass 样式。r3 的根视图 26pt continuous 裁切与 `NSHostingView` layer `cornerRadius=26`/continuous/`masksToBounds=true` 保留；r4 的 `AgentMonitorInputModality` + `.focusEffectDisabled(!inputModality.showsKeyboardFocus)` 指针点击无蓝色焦点框、`hosting.sizingOptions = []` + 固定 620x680 设置弹层不拉长均保留；`AgentMonitorEntryPreferences` 验收 flag 不自行改变监控偏好，fresh-pref 默认启用逻辑保留。完整 r6 SwiftUI App 各 View/控制器/`AgentMonitorProjectionWire`/`AgentMonitorCodexCollector`/`AgentMonitorCodingMode`/运行时协调器/FFI 桥全部编译链接并打入已安装 App；生产模型初始 `waitingForRuntime`，收到 Snapshot/Delta 后按严格 wire 解析注入，通知经授权/revision/可行动性过滤去重；Coding 撤销进入不可重试 `revoked` 态（无恢复入口，文案说明撤销记录保留）。r6 UI harness 通过（焦点模态 + 四场景 620x680）。r5 设备卡 Coding 入口（仅 `ManagedDeviceCardView`/`DeviceBookListView` 最小接线，未改 `SidebarTab`、导航或第二状态图标，`docs/ai/agent-monitor-boundary.md` §12）保留；r4 7 张浅色截图、真实点击与独立 API 探针历史证据保留，证明固定 620x680/无蓝色焦点框/圆角外无直角/主窗不覆盖/外部点击关闭；r5 远端自动授权现场（§1.4）与旧 Host 手动批准现场仅作历史证据，r6 双机真实任务界面未验证。
- 日志 / 报告：`reports/compatibility/glass/README.md`、r4 历史截图/转录（`r4-ui-acceptance-evidence.txt`、`2026-12-24-r4-*.png`，历史 r3/r2/r1 保留）；`reports/agent-monitor/coding-mode/`（r5 现场）；`reports/agent-monitor/tests/macos-app-build.r6.log`、`swift-agent-monitor-entry.r6.log`、`codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`、`agent-monitor-ui-harness-r6.log`、`macos-app-verification.r6.log`、`reports/implementation/README.md`、`reports/compatibility/README.md`、`reports/acceptance/e2e/README.md`。
- 阻塞 / 边界：r4 截图/点击与 r6 UI harness/逻辑断言不等于完整视觉验收或 r6 双机真实任务面板验收；深色/高细节壁纸、多屏/刘海/Spaces、降低透明度/增强对比度/减少动态效果真实开关、辅助功能/VoiceOver、输入法、系统通知、状态图标右键菜单仍未人工实测（`UNVERIFIED`）；r6 双机/原功能回归仍待实测。

### SLICE

- 状态：`PASS（模拟链路、r6 本机 Codex JSONL collector 只读采样、Snapshot/Delta FFI 与 Swift 投影/授权/通知接线） / UNVERIFIED（真实双机/四来源生产链路）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；合成 Codex 回放、FakeNetwork、临时 SQLite；r6 本机真实 Codex JSONL 只读采样；无真实双机/系统通知环境。
- 命令：`cargo test -p agent-slice-tests --offline --locked`（r4 历史基线）；`cargo test --offline -p openuu-core --test agent_channel_ffi`；独立 `AgentMonitorEntryTests`、`AgentMonitorCodexCollectorTests`、本机真实 Codex JSONL 只读采样。
- 预期：Codex 回放经脱敏、投影、protobuf、两个隔离端点、observer 入库与通知去重；假原远控槽位不互相驱逐；同一原生会话多轮次不互相覆盖；r6 Snapshot/Delta 严格编解码进入 Swift 模型并过滤通知。
- 实际：slice **2 passed**（r4 历史基线，r5/r6 未改 slice）；`codex_replay_to_observer_relay_slice_preserves_notifications_and_privacy` 与多轮游标测试保留。r6 生产链路已接通代码：`AgentMonitorRuntimeCoordinator` 在真实 active Host grant 时启动 `AgentMonitorCodexCollector`（只读最近 Codex JSONL，64 KiB 增量、终态单调、超长 lifecycle 降级、64 条上限、SHA-256 假名、仅 `running/completed/cancelled` + stale/`stopped_unconfirmed`）并后台轮询发送 Snapshot；`openuu_agent_send_projection_snapshot_json` 严格白名单校验/64 KiB/复用授权与有序 outbox；`openuu_agent_decode_projection_frame_json` 只解 tag15/16；Swift `AgentMonitorProjectionWire` 严格解码并映射通知；授权 preferred 必须 `id+revision` 精确命中 observer 且禁止回退 Host 授权；撤销/过期/任务解决清理通知；订阅 `-6` 且已撤销进入不可重试 `revoked` 态。证据：collector 9 passed、本机真实会话采样 23 tasks（22 completed / 1 running，healthy）、FFI 22 passed、Swift 16 组、UI harness 通过；`agent-slice-tests` 仍为历史 2 passed。
- 日志 / 报告：`reports/agent-monitor/tests/agent-slice-tests.log`、`agent_channel_ffi.log`、`swift-agent-monitor-entry.r6.log`、`codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`、`reports/implementation/README.md`、`reports/live-codex/README.md`。
- 阻塞 / 边界：r6 生产 App 已接入 Codex JSONL→Snapshot→FFI→Swift 解码的本地闭环（本机只读采样 `PASS`），但 **r6 双机端到端未实测**；Codex 仅能映射 `running/completed/cancelled` 与 stale/`stopped_unconfirmed`，JSONL 无稳定 waiting/failed 来源（不伪造）；Orca/Claude/Antigravity 无生产采集器，Codex app-server 只读接口未接入；真实系统通知与完整真实任务 UI 未验收。不能把模拟 slice、本机采样或 FFI/逻辑测试写成双机真实任务 UI 已通过。

### LIVE

- 状态：`UNVERIFIED`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，已有本机 r6 arm64 App；r6 本机真实 Codex JSONL 只读采样已执行；无受控真实 Codex 账户、无第二台隔离 r6 Mac、无真实中继/计量；用户远端只读报告仅提供 r5 自动授权现场与任务缺口。
- 命令：未执行受控真实宿主端到端/双机 LIVE 验收；已执行本机最近 Codex JSONL 只读采样（仅数量/阶段/耗时，无正文）与离线回放日志核对。
- 预期：用受控账户和实际 Codex 会话复现运行、等待、结束的真实变化，记录版本/入口/时间戳/通知/覆盖限制，且不记录正文。
- 实际：r6 本机真实 Codex JSONL 只读采样 `PASS`（约 `1.863s`、23 tasks：22 completed / 1 running、`source_healthy=true`、JSON 12813 bytes），证明本机只读发现/映射/脱敏与健康度路径可运行；该采样未验证双机传输、实时 waiting/approval/failed（JSONL 无稳定来源，不伪造）、系统通知、延迟或授权现场。r5 远端报告确认当时真实 Codex 会话未上行（`tasks=0` 等，见 §1.4 测试 B）；r6 远端安装后的双机真实任务入库仍**未执行**。现有 `agent-providers` Codex 单测 15、`agent-slice-tests` 2 与 `agent-harness-tests` 5 均为离线合成输入。
- 日志 / 报告：`reports/live-codex/README.md`、`reports/agent-monitor/tests/codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`、`agent-providers.log`、`agent-slice-tests.log`、`agent-harness-tests.log`。
- 阻塞 / 边界：缺受控真实 Codex 宿主端到端账户、`mac_pair`（两端 r6）、真实中继/计量与完整系统通知/延迟环境；真实双机路径、通知、授权与延迟保持 `UNVERIFIED`，不以本机采样或合成回放冒充 LIVE 通过。

### ALL

- 状态：`UNVERIFIED（真实四来源） / PASS（离线四来源回放）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，Rust/Cargo 1.96.0；25 个合成夹具；r6 仅本机 Codex JSONL 只读采样；未访问受控真实 Orca/Claude/Antigravity 宿主。
- 命令：`cargo test -p agent-providers --offline --locked`；真实四来源矩阵命令未执行。
- 预期：四来源真实可见状态/去重/终态与版本/启动入口覆盖矩阵，单来源故障/未知版本不阻断其他来源，轮询发现时间不计入事件入库时间。
- 实际：离线 **65 passed**（Codex 15、Orca 11、Claude 11、Antigravity 14 + redact 2 + registry 2 + integration 10）；r6 仅实现 Codex JSONL 只读生产采集器并在本机采样/单测通过（9 passed），并接通 Snapshot/Delta→Swift 投影/通知；Orca、Claude Code、Antigravity 仍只有离线适配器/合成回放，无生产采集循环。真实四来源覆盖矩阵、受控宿主版本/入口与端到端入库均未执行。
- 日志 / 报告：`reports/agent-monitor/tests/agent-providers.log`、`reports/live-codex/README.md`、`reports/implementation/README.md`、`reports/agent-monitor/status/README.md`。
- 阻塞 / 边界：缺四来源受控真实会话、r6 双机与其余三来源生产采集接线、真实等待/失败状态稳定来源；真实四来源结论保持 `UNVERIFIED`。

### STATUSQA

- 状态：`UNVERIFIED（真实任务 S01–S05 / MON01–MON03；r6 本机只读采集与逻辑/回环 `PASS`；r5 远端自动授权现场与任务缺口为历史证据）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；已有本机 r6 arm64 App 与本机真实 Codex JSONL 只读采样；用户远端只读报告提供 r5 自动授权链路 PASS 与任务投影缺口（§1.4）；无两端 r6 隔离双机、四宿主、旧端与真实通知权限环境。
- 命令：已运行离线 `cargo test` 包测试与 `bash tests/compat/run_golden.sh`；真实 S01–S05、MON01–MON03 验收未执行。
- 预期：逐来源记录真实版本、入口、预期/实际、命令与脱敏记录；不能以模拟或静态检查替代真实宿主/双机验收。
- 实际：r4 历史离线 `agent-monitor` 25、`agent-providers` 65、`agent-hook` 26、`agent-harness-tests` 5、`agent-slice-tests` 2；r6 定向 `agent_channel_ffi` 22、`--lib agent` 21、Swift 16 组、collector 9 passed、本机真实采样 23 tasks（healthy）、UI harness 与 golden 通过可作逻辑/本机证据；r5 远端只读报告确认自动授权链路 PASS（首连约 0.524s、重连约 0.059s）但任务投影 `tasks=0` 等、且 `10:43:25` `EXC_BREAKPOINT` 根因未查清（§1.4）；r6 新增只读 Codex JSONL → Snapshot/Delta FFI → Swift 投影/通知/revoked 逻辑闭环，但 r6 双机端到端未实测；`reports/agent-monitor/status/README.md` 中真实任务/双机场景仍标 `UNVERIFIED`。
- 日志 / 报告：`reports/agent-monitor/status/README.md`、`docs/ai/scenarios/agent-status.md`、`reports/agent-monitor/tests/` 相关日志。
- 阻塞 / 边界：缺受控 Codex/Orca/Claude/Antigravity 会话、受控账户、两端 r6 双 Mac、真实通知权限与真实网络；JSONL 无稳定 waiting/failed 来源（不伪造）；STATUSQA 整体不能标 `PASS`。

### COMPATQA

- 状态：`UNVERIFIED（真实 UI/GLASS/NET/REG） / PASS（离线黄金与逻辑部分）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，已有本机 r6 arm64 Liquid Glass App；用户远端只读报告提供 r5 自动授权链路 PASS 与任务缺口；无完整 Xcode、无两端 r6 隔离双 Mac、无旧端、无深色/高细节壁纸/多屏/辅助功能视觉测试环境。
- 命令：`bash tests/compat/run_golden.sh`；r6 完整 arm64 App 构建与安装验证；16 组 Swift 入口/运行态测试、collector 9 项、本机真实 Codex JSONL 采样；面板 UI harness；`git diff --name-only 7826422d...` 静态边界检查（含 `WorkspaceMainView` 设备卡最小例外核对）；真实 UI01–UI06、GLASS01–GLASS04、NET01–NET06、REG01–REG05 仅完成部分本机浅色历史证据、r6 逻辑/harness 与 r5 远端自动授权现场，其余未执行。
- 预期：开启/关闭监控对照固定上游；原远控、剪贴板、文件、设置、更新、身份与旧端互操作不回归；macOS 26+ 真实 Liquid Glass 可读性、旧系统回退与辅助功能通过后才可交付。
- 实际：r6 离线 golden/协议/菜单/Dock/链接/注入键检查通过（`run_golden-r6.log` 退出 0）；完整 SwiftUI App 编译链接、安装与 DMG/ZIP 核验通过；16 组 Swift 断言、collector 9 项、本机真实采样与面板 UI harness 通过；静态核对 `SidebarTab`/导航未改，`WorkspaceMainView` 仅设备卡增加 Coding 入口（`docs/ai/agent-monitor-boundary.md` §12），面板源码仍使用真实 `glassEffect`（旧系统/降低透明度回退 `NSVisualEffectView`）；r4 历史浅色实窗口截图与真实点击保持（`reports/compatibility/glass/`），确认后方窗口内容模糊折射与玻璃高光边缘、26pt 圆角外无直角、Agent 面板在 OpenUU 主窗之上、设置/确认/来源详情全程 620x680 可点击、无蓝色焦点框、状态图标可开/关、外部点击关闭；r6 面板新增投影解析/通知过滤/revoked 态逻辑；r5 远端自动授权现场与旧 Host 人工批准观察均不替代 r6 双机真实任务 UI。`reports/compatibility/README.md` 对完整真实场景仍标 `UNVERIFIED`，无官方旧端/r6 双机/真实任务面板/深色壁纸/多屏/辅助功能与右键菜单证据。
- 日志 / 报告：`reports/compatibility/README.md`、`reports/compatibility/glass/README.md`、`reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、r4 历史 `r4-ui-acceptance-evidence.txt`/`2026-12-24-r4-*.png`、`reports/agent-monitor/tests/run_golden-r6.log`、`swift-agent-monitor-entry.r6.log`、`codex-collector-r6.log`、`codex-collector-real-sessions-r6.log`、`agent-monitor-ui-harness-r6.log`、`agent_channel_ffi.log`。
- 阻塞 / 边界：缺 r6 双机真实任务面板/旧端/真实中继/WAN/完整真实远控/剪贴板/文件回归与完整人工视觉/辅助功能检查；任何真实回归或 Liquid Glass 不可读均阻止合并，COMPATQA 整体保持 `UNVERIFIED`。

### E2EQA

- 状态：`UNVERIFIED`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；用户远端只读报告提供 r5 自动授权链路 PASS 与任务缺口；r6 有本机真实 Codex JSONL 只读采样与本地闭环代码；仍缺两端 r6 隔离双机、可切换网络、旧端、真实 Codex/Orca 受控账户与带标签流量计量。
- 命令：E2E01–E2E05 与 COST01–COST05 真实双机命令未执行；仅执行离线逻辑测试（不作为 E2E 结果）。
- 预期：两台异地 Mac 完成面板提醒、收起继续、远控/剪贴板并存、切网恢复、撤销监控、关闭对照；默认中继正常，严格直连仅直连发送且 Agent 中继业务为零并分项计量。
- 实际：无完整真实 E2E/COST 验收证据；r5 远端只读报告仅证明自动授权时间线（约 0.524s/0.059s）并确认任务投影缺口（`tasks=0`），含一次 `EXC_BREAKPOINT` 未定位异常；另有一次旧 Host 手动批准 Coding 现场；r6 已实现本机 Codex JSONL collector→Snapshot/Delta FFI→Swift 投影/通知本地闭环，但未做远端 r6 双机实测、受控切网、真实任务面板、计量或原功能回归，不能算 E2E01–E2E05 通过；`DIRECTONLY` 产品开关 `BLOCKED`，严格直连真实路径与零中继业务计量也不能通过。
- 日志 / 报告：`reports/directonly/feasibility.md`、`reports/acceptance/e2e/README.md`。
- 阻塞 / 边界：缺两端 r6 `mac_pair`、`wan`、真实 Codex/Orca、旧端、标签计量与 r6 双机真实任务投影验证；r5 现场、本机采样与旧 Host 手动批准观察不能替代双机真实 E2E，E2EQA 全部保持 `UNVERIFIED`，不得以模拟 `FakeNetwork` 替代。

### PKG

- 状态：`PARTIAL（本机 r6 arm64 ad-hoc App 已构建、安装并打包） / BLOCKED（正式包、双架构、签名/公证、升级回滚）`
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64；Swift CLT + MacOSX26.5 SDK 可构建 arm64，缺完整 Xcode、`x86_64-apple-darwin`、Developer ID/公证授权与升级/回滚测试环境。
- 命令：`MACOS_ARCH=arm64 SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r6-build-clang-cache-final bash scripts/build-macos.sh`；替换安装 `/Applications/OpenUU.app`；`codesign --verify --deep --strict`；DMG/ZIP 打包与只读挂载/解包校验；启动冒烟；历史 r5 远控现场观察保留。
- 预期：按上游流程生成开发候选，记录构建标识与依赖锁定，包内无测试密钥/正文/凭据，原更新机制不被关闭；缺资源则保留待测。
- 实际：已生成 r6 arm64 ad-hoc 签名 `.app` 并安装（含只读 Codex JSONL collector、Snapshot/Delta FFI、Swift 投影/授权/通知/revoked 态、设备卡 Coding 模式入口、保留 Liquid Glass/圆角/固定 620x680/无蓝色焦点框/外部点击等），版本 `0.12.5` / build `1206`，binary SHA256 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`，build/installed 一致，`codesign --verify --deep --strict` 通过，`nm -gU` 含 `_openuu_agent_approve_coding_grant`、`_openuu_agent_send_projection_snapshot_json`、`_openuu_agent_decode_projection_frame_json`；r6 分发副本 `build/dist/OpenUU-AgentMonitor-LiquidGlass-arm64-r6.dmg`（SHA256 `df8c26c0c9adc62021f4f2cd22f9b9f50778601bfed3f657ea225d9949e474c1`，19M，CRC VALID）与 `OpenUU-AgentMonitor-LiquidGlass-arm64-r6.zip`（SHA256 `b4a5ee9c2b38faf87e9ed9a75ce92505c43f671d0f1ff1a21f1f6faedeaccf0b`，17M，`unzip -t` 无错），包内 App 二进制/签名与安装版一致；`SHA256SUMS`/`SHA256SUMS.r6` 已更新，r5/r4 文件保留历史。r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU`，并已创建私有预发布 Release `agent-monitor-r6`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r6`，上传 r6 DMG、ZIP、`SHA256SUMS.r6`）；本次六份文档同步改动将在后续收口提交中推送。仍无正式签名/公证、无双架构、无安装器、无隔离账户并存/升级/回滚证据；r6 双机端到端未验证。
- 日志 / 报告：`reports/environment.md`、`reports/agent-monitor/tests/macos-app-build.r6.log`、`macos-app-verification.r6.log`、`macos-app-install.r6.log`、`macos-dmg-r6-verify.log`、`macos-zip-r6-verify.log`、`reports/package/README.md`、`build/dist/SHA256SUMS.r6`。
- 阻塞 / 边界：x86_64 双架构、Developer ID/公证、正式发布流水线与升级/回滚缺失；r6 双机端到端与完整真实验收缺失；当前 r6 已提交推送并创建私有预发布 Release `agent-monitor-r6`（本地 ad-hoc arm64 DMG/ZIP），但不是正式签名/公证发布包，未公开发布。

### MAC1

- 状态：`UNVERIFIED / BLOCKED`（M1 未通过）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`）。
- 环境：macOS 27.3 arm64，已有本机 r6 arm64 App；用户远端只读报告提供 r5 自动授权链路 PASS 与任务缺口；无两端 r6 隔离双机、四宿主、旧端、标签计量、正式签名安装与深色/壁纸/多屏 Liquid Glass/辅助功能环境。
- 命令：已执行 r6 定向 Rust 测试（FFI 22 + lib agent 21）、collector 9 项、16 组 Swift 入口/运行态测试、本机真实 Codex JSONL 采样、面板 UI harness、`run_golden.sh`、r6 arm64 App 构建安装与 DMG/ZIP 核验；r5 远端现场与 r4 历史真实点击验收保留；仍无 M1 完整真机/双机真实任务收口证据。
- 预期：同一候选收齐四来源真实运行、S01–S05、双机演示、完整原生 Liquid Glass/辅助功能、两种策略与真实成本计量、原 UI/连接/远控/剪贴板回归、安装与更新证据。
- 实际：r6 定向离线逻辑/回环/回放、collector 9 项与本机真实 Codex JSONL 只读采样（23 tasks，healthy）、16 组 Swift 入口/运行态断言、面板 UI harness、完整 r6 arm64 App 构建安装与 DMG/ZIP 核验已完成；r6 已接通只读 Codex JSONL→Snapshot/Delta FFI→Swift 投影/通知/revoked 的本地闭环代码；r5 远端自动授权现场 PASS 与任务投影缺口、r5 旧 Host 人工批准现场、r4 历史 Liquid Glass 截图与真实点击验收保留；但 r6 双机端到端与真实任务面板、`LIVE`、`ALL`、真实 `STATUSQA`/`COMPATQA`/`E2EQA`、正式 `PKG` 均未完成；`DIRECTONLY` 为 `BLOCKED`，无完整两端 r6 双机及受控四宿主证据，深色/壁纸/多屏/辅助功能/状态图标右键菜单未验收；`EXC_BREAKPOINT` 未定位；**MAC1 不得标通过**。
- 日志 / 报告：`reports/implementation/README.md`、`reports/agent-monitor/status/README.md`、`reports/compatibility/README.md`、`reports/live-codex/README.md`、`reports/directonly/feasibility.md`、`reports/M1.md`。
- 阻塞 / 边界：r6 双机端到端/完整双机、四宿主、旧端、中继计量、真实任务面板验收、Liquid Glass 完整人工视觉与辅助功能、正式签名安装仍缺失；按开工指令必须保持 `UNVERIFIED/BLOCKED`。

### ACT

- 状态：`NOT_STARTED`（M2 后续管理，非 M1 阻塞）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项无 ACT 实现）。
- 环境：macOS 27.3 arm64；无 `action_lab` 受控动作环境与隔离宿主。
- 命令：未执行（M2 后续项）。
- 预期：未来若启用，审批/答复/新指令须绑定原请求、设备、宿主代次、会话版本、范围、期限、幂等键，默认关闭，失败/过期/越权拒绝且不重放。
- 实际：未实现动作协议与 UI；M1 保持严格只读，不提供假动作开关。
- 日志 / 报告：`docs/ai/scenarios/later-actions-windows-release.md`；无 `reports/actions/` 证据。
- 阻塞 / 边界：非 M1 范围，未开始；不得以 M1 监控切片或 UI 占位冒充原生动作支持。

### ACTHOST

- 状态：`NOT_STARTED`（M2 后续，非 M1 阻塞）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项无实现）。
- 环境：macOS 27.3 arm64；无原生响应链验证环境与 `action_lab`。
- 命令：未执行。
- 预期：仅证实 Codex 有效请求、Claude 同步回调、Orca chat 支持范围后才实现无害动作；Antigravity 未验证不开放写入。
- 实际：未实现任何原生写入/审批/答复适配器；所有来源保持只读。
- 日志 / 报告：`docs/ai/scenarios/later-actions-windows-release.md`；无动作宿主报告。
- 阻塞 / 边界：非 M1；缺隔离动作实验与各宿主真实链路证据。

### ACTUI

- 状态：`NOT_STARTED`（M2 后续，非 M1 阻塞）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项无实现）。
- 环境：macOS 27.3 arm64；已有本机 arm64 App；无动作宿主、受控动作实验室与真实动作测试环境。
- 命令：未执行。
- 预期：未来在独立 `AgentMonitorPanel` 详情内按需显示范围、单次确认、发送结果、回执与重新核对，区分送达/执行、审批/答复、steer/queue，默认不显示不支持动作。
- 实际：当前面板仅展示只读状态/授权/连接，不包含原生动作实现；待办点击仅本地只读导航。
- 日志 / 报告：`docs/ai/scenarios/later-actions-windows-release.md`、`reports/implementation/README.md`；无动作 UI 证据。
- 阻塞 / 边界：非 M1；依赖 `ACTHOST` 与真实动作/回调验收环境。

### ACTQA

- 状态：`NOT_STARTED`（M2 后续，非 M1 阻塞）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项未验收）。
- 环境：macOS 27.3 arm64；缺 `mac_pair`、`action_lab` 与隔离真实会话。
- 命令：ACT01–ACT04 与并发/超时/断网/锁屏回归未执行。
- 预期：在已授权隔离会话逐宿主核验正常/失败回调、并发、超时、断网、锁屏及原远控/剪贴板回归；至少一个真实可核实闭环才开放该宿主动作。
- 实际：无 ACT 真实验收，动作能力保持关闭/只读。
- 日志 / 报告：`docs/ai/scenarios/later-actions-windows-release.md`；无 `reports/actions/`。
- 阻塞 / 边界：非 M1；缺真实动作实验室与双机资源。

### WINSOURCE

- 状态：`NOT_STARTED`（M3 后续，非 M1，环境阻塞）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项无 Windows/WSL 实现）。
- 环境：当前 macOS 27.3 arm64；无 Windows 11、.NET 8、MSVC、WSL 测试机。
- 命令：未执行（无构建/运行环境）。
- 预期：只用读取接口适配 Windows 原生与 WSL 四来源，区分执行设备/图形宿主/用户/发行版/运行环境，不唤醒休眠发行版，不改 Windows 主机采集。
- 实际：未实现 Windows/WSL 来源；仅 macOS/Rust 离线适配器与回放覆盖。
- 日志 / 报告：`reports/environment.md`、`docs/ai/scenarios/later-actions-windows-release.md`；无 `reports/windows/`。
- 阻塞 / 边界：缺 Windows/WSL 工具链与设备，非 M1 工程范围；未开始。

### WINUI

- 状态：`NOT_STARTED`（M3 后续，非 M1）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项无 Windows UI 实现）。
- 环境：当前 macOS 27.3 arm64；无 Windows 构建链/.NET 8/WinUI 运行环境。
- 命令：未执行。
- 预期：沿用原 C# 客户端/侧栏/托盘/主题/语言，在原窗口增 Agent 页与受控入口，不改托盘点击、远控、剪贴板、设置与窗口行为。
- 实际：未实现 Windows UI；原 Windows 客户端与代码未验证/未改动产品行为。
- 日志 / 报告：`reports/environment.md`、`docs/ai/scenarios/later-actions-windows-release.md`；无 Windows UI 证据。
- 阻塞 / 边界：非 M1；缺 Windows 构建环境；不得以 macOS 面板替代。

### WINQA

- 状态：`NOT_STARTED`（M3 后续，非 M1）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项未验收）。
- 环境：当前 macOS 27.3 arm64；无 Windows/WSL 对端、Win 构建与旧端。
- 命令：WIN01–WIN03 与 Windows 托盘/远控/剪贴板回归未执行。
- 预期：记录 Windows 构建/版本并核对来源/互操作/旧端兼容，原 Windows 功能无回归；未验证能力保持关闭。
- 实际：无 Windows 构建、互操作或旧端结果；全部为未开始。
- 日志 / 报告：`reports/environment.md`、`docs/ai/scenarios/later-actions-windows-release.md`；无 `reports/windows/`。
- 阻塞 / 边界：非 M1；缺 Windows/WSL 设备与旧端资源。

### DIST

- 状态：`NOT_STARTED`（可选/非 M1）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项未建立独立分发渠道）。
- 环境：macOS 27.3 arm64；无签名/公证、发布渠道/凭据，且本次边界不建立独立分发；r6 仅创建私有预发布 Release。
- 命令：未执行独立分发包/更新清单流程。
- 预期：若未来决定独立分发，须建立分支签名、更新清单与回滚，沿用原更新体验且不泄露凭据/不恢复已撤销监控。
- 实际：本次不建立独立分发；未修改应用身份、更新地址或发布渠道；仅创建私有预发布 Release `agent-monitor-r6` 上传 r6 DMG/ZIP，无独立更新清单或正式发布证据。
- 日志 / 报告：`reports/environment.md`、`docs/ai/scenarios/later-actions-windows-release.md`；无 `reports/release/`。
- 阻塞 / 边界：非 M1、未开始；不建立独立分发，r6 仅完成私有预发布 Release，正式签名/公证 `PKG` 尚未完成。

### POWER

- 状态：`NOT_STARTED`（可选/非 M1）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项无电源管理实现）。
- 环境：macOS 27.3 arm64；无 `mac_pair` 与可控电源/空闲测试环境。
- 命令：未执行。
- 预期：若实现，可选按用户开关与可信 Agent 活动防止空闲休眠，独立原远控防休眠；停止/等待/失联/无进展/异常/超时释放。
- 实际：未实现、未测试，原 OpenUU 电源行为未改动。
- 日志 / 报告：`reports/environment.md`、`docs/ai/scenarios/later-actions-windows-release.md`；无专项报告。
- 阻塞 / 边界：可选后续项，不阻塞 M1。

### PHONE

- 状态：`NOT_STARTED`（可选/非 M1）
- 基线 / 候选：基线 `7826422d14865a272b969886cd465189e5b8aa1e`；r6 候选提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（`feat/agent-monitor-v0.6`，已提交并推送至私有仓库，创建私有预发布 Release `agent-monitor-r6`；本项无手机提醒实现）。
- 环境：macOS 27.3 arm64；无手机端/通知服务测试环境。
- 命令：未执行。
- 预期：若实现，默认关闭的手机单向脱敏提醒，只发白名单摘要，不含正文或操作入口；本地模拟验证白名单/重试/去重/失败隔离，手机不能审批或控制。
- 实际：未实现、未测试，原通知配置未改动。
- 日志 / 报告：`reports/environment.md`、`docs/ai/scenarios/later-actions-windows-release.md`；无专项报告。
- 阻塞 / 边界：可选后续项，不阻塞 M1。

## 3. 阻塞、待实测与下一步

### 3.1 真实资源阻塞

- `mac_build`：使用 CLT MacOSX26.5 SDK 已能构建并运行 arm64 App；仍缺 `x86_64-apple-darwin` 做双架构，缺完整 Xcode 做正式归档流水线。
- `mac_pair / wan / old_client`：用户远端只读报告确认 r5 自动授权链路 PASS（首连约 0.524s、断线重连约 0.059s，未人工批准），但 r5 任务投影 `tasks=0` 等且出现一次未定位 `EXC_BREAKPOINT`；另有旧 r4 Host 人工批准观察。仍缺两端 r11 隔离双机（两端安装 r11 并完全退出旧进程后重开，确认 build 1211，验证 13 来源、标题授权/隐藏、6 个 Hook 真实触发、CLI 活跃会话、真实任务面板/远程审批与四类远控快捷按钮）、未修改官方 v0.12.5 旧端、可切换网络与带标签中继探针；r11 双机端到端/E2E/COST/旧端互操作/完整真实远控与剪贴板回归保持 `UNVERIFIED`。
- `codex / orca / claude / agy`：r6 起已实现只读 Codex JSONL collector 并在本机真实会话只读采样通过，Snapshot/Delta FFI 与 Swift 投影/通知/revoked 逻辑闭环已接通；r9 修复项目/会话名并新增项目→会话→任务层级；r10 增加“全部”选项并在授权缺少 `metadata.read` 或未协商安全元数据能力时给出明确提示；r11 新增 9 个工具只读 Adapter 与 6 个 Hook 来源、标题授权/隐藏与 CLI 活跃会话判定；但受控真实 13 来源、Orca/Claude/Antigravity 生产采集器与 Codex app-server 只读协议仍未接入或验证，真实双机名称/任务显示仍待实机复测。
- `mac_sign`：未查询 Keychain、未授权 Developer ID/公证、未正式签名/公开发布；仅完成本机 ad-hoc 签名 App 构建/安装/打包；r11 功能提交 `86b2afbc1787a80adb80b320169ae09fc598d105` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 并创建私有预发布 Release `agent-monitor-r11`（DMG/ZIP/`SHA256SUMS.r11` 已上传并验证 `uploaded`）。
- Windows/WSL：缺 .NET 8、Windows 构建链、WSL 与测试机；WIN/ACT/WIN/REL 相关后续项未开始。
- 当前生产接线与残余缺口：Swift 侧已接真实 Host/Observer FFI 状态、授权、待审批、批准/拒绝/撤销、Coding 模式订阅/自动授权门禁/revoked 状态、只读 Codex JSONL collector、Snapshot/Delta 严格编解码与投影/通知注入；r9 已实现 Codex 项目/会话名解析、项目→会话→任务层级与四类远控快捷入口；r10 已实现任务“全部”筛选与安全元数据就绪提示；r11 已接入 13 来源多源采集框架、9 个新增只读 Adapter、6 来源 Hook 配置安装/桥接、安全标题授权/隐藏与 CLI-only 15 分钟活跃会话判定。当前本机只读 SQLite 已能解析项目 `yc` 与会话 `推进 Agent Monitor 实现与验收`，但真实双机端到端、真实四类远端打开、未保存密码提示、真实任务“全部”与真实 13 来源/项目/会话名显示未验收；JSONL 无稳定 waiting/failed 来源（不伪造）；Orca/Claude/Antigravity 无生产采集器；审批持久化/install 后入队失败原子性、`host_generation` 固定为 1 与 `AgentGrantStore` 多运行时一致性仍是残余风险；r5 远端 `EXC_BREAKPOINT` 根因未查清。`SLICE` 模拟、SQLite 夹具、隐私哨兵与本机采样不能替代真实双机/真实工具任务端到端。

### 3.2 下一步（按优先级）

r11 已推送与发布状态（2026-12-24）：r11 功能提交 `86b2afbc1787a80adb80b320169ae09fc598d105` 已推送并创建私有预发布 Release `agent-monitor-r11`，DMG/ZIP/`SHA256SUMS.r11` 已上传并由 GitHub 验证 `uploaded`；接下来需两端安装 r11 并完全退出旧进程后重开（确认 build 1211），重新连接/重建订阅验证 13 来源、标题授权/隐藏、CLI 活跃会话与真实项目/会话名，逐项验证 6 个 Hook 的真实安装/触发/卸载与隐私不回传，再验证真实双机打开/关闭各 Agent 后本地面板实时变化、四类快捷按钮、未保存密码提示、Coding 模式自动授权、真实 Codex `PermissionRequest` Hook 完整远程审批与真实任务投影。以下为当前待验收事项：

1. 在两端隔离测试 Mac 安装私有预发布 Release `agent-monitor-r11`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r11`，DMG SHA-256 `dd633e6bc3c9f2863767aa66c7efdf67654a047981d6a2702a1622afa4854ab7`），完全退出旧进程后重开并确认 `0.12.5 / build 1211`；验证 13 来源运行列表、项目/会话名、标题授权与隐藏开关、CLI 活跃会话（最近 15 分钟）以及任务分组/亮点/远程快捷按钮。
2. 在本机已安装的工具上逐项验证真实 9 个新增 Adapter 与 6 个 Hook 配置（ZCode、MiniMax Code、Kimi Code、Cursor、TRAE CN、CodeBuddy）实际运行态触发、版本/schema 兼容、安装前确认/备份/第三方配置保留/卸载还原、Hook 固定静默退出 0 与隐私不回传。
3. 复测真实双机 Coding 自动授权、真实 Codex `PermissionRequest` 完整远程审批、13 来源任务投影、打开/关闭各 Agent 后本地面板与来源页实时变化、四类远控快捷入口、未保存密码提示、撤销/断线重连与状态对账。
4. 继续排查 r5 远端 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 诊断的根因（需脱敏堆栈顶部/复现记录），不将其视为已解决；继续核对审批持久化/install 后入队失败原子性、`host_generation` 固定为 1 与 `AgentGrantStore` 多运行时共享等残余风险。
5. 具备 `x86_64-apple-darwin` 与签名资源后做 universal 双架构和正式 Developer ID/公证发布包；完成隔离账户升级/回滚与原更新机制验证；保持 `DIRECTONLY` 产品级 `BLOCKED`，不开放假开关、不声称零中继业务。
6. 在授权隔离环境补采真实 13 来源、两端 r11 双机/旧端/切网、真实原远控与剪贴板/文件回归、中继计量、深色/高细节壁纸与多屏 Liquid Glass 视觉、降低透明度/增强对比度/VoiceOver/键盘/系统通知/状态图标右键菜单/辅助功能证据；当前不得把真实任务 UI 或 `MAC1` 声明为通过。
7. 持续同步 `progress.md`、`reports/M1.md`、`reports/package/README.md`、`reports/compatibility/README.md` 与原始日志；r6/r7/r8/r9/r10 已推送提交与私有预发布 Release 保留为历史；本批 r11 文档同步随收口提交推送；任何缺资源或未完成项继续标 `UNVERIFIED`/`BLOCKED`。
