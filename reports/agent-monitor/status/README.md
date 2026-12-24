# STATUSQA · 监控状态与数据语义验收

- 任务：`STATUSQA`（`depends_on`: `ALL`, `SYNC`, `BUILD`, `ENV`）
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 候选提交：r7 功能提交 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb`（分支 `feat/agent-monitor-v0.6`，已推送至私有仓库 `https://github.com/gjxsc/OpenUU`），并已创建私有预发布 Release `agent-monitor-r7`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r7`，含 r7 DMG、ZIP、`SHA256SUMS.r7`）；最新 **r7** 本地 ad-hoc arm64 App 已构建、安装、重开并打包为 DMG/ZIP（0.12.5 / build 1207），无正式签名分发候选包；r6 提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 与 Release `agent-monitor-r6` 保留为功能基线；本次六份文档同步改动将在后续收口提交中推送
- 环境：macOS 27.3（26C62）arm64，`rustc/cargo 1.96.0`，Node 22.22.3，Apple Swift 6.4.4；以 CLT SDK 26.5 覆盖完成 arm64 App 构建；用户远端只读报告提供 r5 自动授权链路现场与任务投影缺口（§2），旧 r4 Host 人工批准现场为历史；本机 r7 已完全重启，仍缺隔离双机/两端 r7、完整 Xcode 归档/universal、正式签名与真实宿主环境
- 验收结论：**真实宿主/真实任务端到端/双机场景 `UNVERIFIED` / `BLOCKED`**；离线回放、逻辑测试、r6 定向 FFI/回环测试（22 项）、Swift 16 组历史逻辑断言、collector 9 项与 r6 本机真实 Codex JSONL 只读采样、r6 本地 arm64 构建/安装/打包、r4 固定 620×680/去蓝色焦点框 UI 证据、r6 UI harness 复跑，以及 r7 Swift 17 组、collector 9 项、5 状态 UI harness、本机 arm64 App 构建/安装/重开/打包 **PASS**；r5 远端只读报告确认自动授权链路 PASS（首连约 0.524s、重连约 0.059s）但任务投影缺口（`tasks=0` 等）与未定位 `EXC_BREAKPOINT`；r6 已实现只读 Codex JSONL → Snapshot/Delta FFI → Swift 投影/通知/revoked 逻辑闭环，r7 修复安装包替换后旧进程继续运行的探测/重启提示与过期投影文案，**但两端 r7 双机端到端与真实任务面板仍未实测**。
- 当前去重/定向测试事实：r7 独立 Swift 入口/运行时测试 **17 组**全部通过（r6 16 组 + 新增 `bundle freshness & projection copy`，含真实文件替换探测）；`AgentMonitorCodexCollectorTests` **9 passed / 0 failed**；UI harness **5 状态**通过（新增 `observer ready empty`，均保持 620×680）；`run_golden.sh` 退出码 0；r7 arm64 App `Build complete! (75.66秒)`（binary `3119c58d…`、DMG `ce959a4d…`、ZIP `51c78e0a…`），已安装并以 build 1207 重开。r6 定向 `agent_channel_ffi` **22 passed / 0 failed**、`openuu-core --lib agent` **21 passed / 0 failed**、独立 Swift 16 组与 collector 9 项/本机真实采样 `1.863s`、23 tasks（22 completed / 1 running）、`source_healthy=true`、JSON 12813 bytes 保留为功能基线；r7 未重跑 Rust FFI 定向测试。r4 历史全量 Rust 去重 `345 passed / 4 ignored`（lib 199 + FFI 16 + golden 7 + 新包 123）保留为历史全量基线，不混算为新全量总数。
- 脱敏声明：全部夹具为合成/脱敏数据；现场证据记录了设备列表显示与监控授权状态，未在报告中写入访问密码，未读取真实宿主会话、剪贴板、凭据、私钥或用户内容。

## 1. 场景结果（S01–S05、MON01–MON03）

权威定义见 `docs/ai/scenarios/agent-status.md` 与 `docs/ai/scenarios/manifest.json`。

| 场景 | 真实验收 | 缺项 | 离线逻辑与现场观察（非完整验收） | 报告/日志 |
| --- | --- | --- | --- | --- |
| S01 先运行任务再启动监控 | `UNVERIFIED` | `mac_pair`、四个真实宿主（Codex/Orca/Claude/Antigravity）受控账户 | 只读适配器/回放与脱敏不产生历史通知由 `agent-providers` 回放测试覆盖；未启动真实宿主 | `reports/agent-monitor/tests/agent-providers.log` |
| S02 可信映射合并与独立任务保留 | `UNVERIFIED` | 真实 `codex`/`orca` 同轮证据、`mac_pair` | `TaskProjection` 合法性与独立轮次不按目录/标题合并由 `agent-monitor`/`agent-slice-tests` 覆盖 | `reports/agent-monitor/tests/agent-monitor.log`、`agent-slice-tests.log` |
| S03 主回复结束但后台继续 | `UNVERIFIED` | 真实 `codex`/`claude` 终态证据、`mac_pair` | 回放夹具区分 `waiting`/`completed`、缺失终态不判完成、20 分钟仅复查逻辑在提供方与监控层单测/回放中覆盖 | `reports/agent-monitor/tests/agent-providers.log`、`agent-monitor.log` |
| S04 离线期间解决与过期待办对账 | `UNVERIFIED` | `mac_pair`、真实断网重连 | `FakeNetwork` 重连对账、保留范围缺口重建、解决项不重发、重复乱序幂等在 `agent-monitor` 与 `agent-slice-tests` 中覆盖 | `reports/agent-monitor/tests/agent-monitor.log`、`agent-slice-tests.log` |
| S05 拒绝通知且不授予录屏/辅助功能 | `UNVERIFIED` | 隔离 macOS 图形账户、真实通知权限拒绝 | 无权限依赖的状态投影/未读逻辑仅在独立 Swift 模型测试与回放中覆盖；未实测系统通知拒绝 | `reports/agent-monitor/tests/agent-monitor-entry.log` |
| MON01 回放 Codex 运行/待审批/结束 | `UNVERIFIED`（真实宿主） | `mac_pair`、真实 `codex` | `agent-slice-tests` 完成 `running → awaiting_approval → completed`，一次可行动等待 + 一次完成通知，去重/晚到旧轮次不覆盖；`agent-providers` 覆盖回放与隐私过滤 | `reports/agent-monitor/tests/agent-slice-tests.log`、`agent-providers.log` |
| MON02 原远控/剪贴板/监控并存 | `UNVERIFIED`（完整真实双机） | 两端 r7 `mac_pair`、受控网络、原远控/剪贴板/文件/输入真机回归 | 单 runtime 下 viewer 与 agent 会话并存、关闭 agent 不驱逐 viewer：`agent_channel_ffi` 本机回环（22 项）；r6 Coding 自动授权 TOCTOU 修复为单临界区锁内完成持久化/install/入队；r5 远端只读报告确认自动授权（约 0.524s/0.059s）与原远控/Viewer 存活；旧 r4 Host 人工批准现场为历史；r7 本机已重开并新增旧安装包替换提示，但双机真实任务面板、剪贴板/文件/输入回归未验证 | `reports/agent-monitor/tests/agent_channel_ffi.log`、`reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` |
| MON03 撤销监控后断网重连/重启 | `UNVERIFIED`（真实双机） | 两端 r7 `mac_pair`、真实重启/重连 | 授权修订单调/撤销/过期/重启持久性由 `agent-monitor` 的 auth/store 测试覆盖；`openuu-core` 已通过 `AgentGrantStore` 接入真实持久化与 `GrantEngine` 门禁，离线撤销跨重连对账已 `PASS`（本地持久化 revoked 在 accepted `HelloAck` 后自动重放 `SubscriptionRevoke`）；r6 Swift 在订阅 `-6` 且存在已撤销 observer grant 时进入不可重试 `revoked` 态（不显示重试、不承诺自动恢复，无重置入口）；真实设备身份与两端 r7 真机仍 `UNVERIFIED`；disconnect/reconnect 状态串行由 FFI 测试覆盖 | `reports/agent-monitor/tests/agent-monitor.log`、`agent_channel_ffi.log`、`swift-agent-monitor-entry.r6.log`、`swift-agent-monitor-entry.r7.log`、`agent_auth_tests.log` |

## 2. 已执行离线/现场命令与实际结果

固定基线提交为 `7826422d14865a272b969886cd465189e5b8aa1e`；r7 候选提交为 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb`，已推送至私有仓库并创建私有预发布 Release `agent-monitor-r7`；r6 提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 与 Release `agent-monitor-r6` 保留为功能基线。

| 任务组 | 命令/方式 | 预期 | 实际 | 日志 |
| --- | --- | --- | --- | --- |
| STATE / GRANT / SYNC / HARNESS | `cargo test -p agent-monitor --offline --locked`（r4 历史全量基线） | 授权、SQLite WAL、快照增量、去重、离线对账与虚拟时钟通过 | `25 passed; 0 failed` | `reports/agent-monitor/tests/agent-monitor.log` |
| CODEX/ORCA/CLAUDE/AGY | `cargo test -p agent-providers --offline --locked`（r4 历史全量基线） | 25 合成夹具、只读回放、脱敏与来源规则通过 | `55 unit + 10 integration passed; 0 failed` | `reports/agent-monitor/tests/agent-providers.log` |
| HOOK | `cargo test -p agent-hook --offline --locked`（r4 历史全量基线） | 预览/备份/冲突/幂等/spool 去重与防逃逸通过 | `11 unit + 15 integration passed; 0 failed` | `reports/agent-monitor/tests/agent-hook.log` |
| HARNESS | `cargo test -p agent-harness-tests --offline --locked`（r4 历史全量基线） | 虚拟时钟、假网络切换与重启恢复通过 | `5 passed; 0 failed` | `reports/agent-monitor/tests/agent-harness-tests.log` |
| SLICE | `cargo test -p agent-slice-tests --offline --locked`（r4 历史全量基线） | Codex 回放→脱敏→入库→protobuf→FakeNetwork→observer→通知闭环 | `2 passed; 0 failed` | `reports/agent-monitor/tests/agent-slice-tests.log` |
| r6 授权/通道 FFI 定向 | `cargo test --offline -p openuu-core --test agent_channel_ffi`（需在可绑定回环端口的授权环境运行） | r5 20 项 + 新增 Snapshot/Delta 严格编解码 2 项全部通过，原 Viewer 不被监控连接/撤销破坏 | **22 passed; 0 failed**；覆盖 Snapshot 往返/隐私/拒绝、Delta 全枚举/畸形输入、白名单字段/数量/标签/64 KiB 上限；Coding 自动授权改为单临界区锁内完成持久化/install/入队 | `reports/agent-monitor/tests/agent_channel_ffi.log` |
| r6 Agent 核心单测 | `cargo test --offline -p openuu-core --lib agent` | Agent 协议/授权/传输/FFI 单测无回归 | `21 passed; 0 failed` | `reports/agent-monitor/tests/openuu-core-agent-lib.log` |
| r6 独立 Swift 入口/运行态逻辑 | 独立入口/运行时测试集（16 组，r5 13 + `coding mode policy transitions`、`projection wire decoding & mapping`、`projection authorization & notifications`） | Snapshot/Delta 严格解析、notifications 映射/过滤/去重、preferred observer 授权按 `id+revision` 精确命中且禁止回退 Host、撤销后不可重试 `revoked` 文案；既有入口/玻璃/外部点击/模态断言无回归 | 16 组全部通过；仅为逻辑/源码断言，不代表真实双机端到端 | `reports/agent-monitor/tests/swift-agent-monitor-entry.r6.log` |
| r6 Codex JSONL collector / 本机采样 | `AgentMonitorCodexCollectorTests`（9 项）+ 最近 Codex JSONL 只读采样 | 终态单调、超长 lifecycle 降级、普通 event_msg 保持健康、多轮/保留期/64 条上限/最近文件选择/隐私假名；仅数量/阶段计数 | 9 passed；本机采样 `1.863s`、JSON 12813 bytes、23 tasks（22 completed / 1 running）、`source_healthy=true`；只映射 `running/completed/cancelled` 与 stale/`stopped_unconfirmed`，不伪造 waiting/failed | `reports/agent-monitor/tests/codex-collector-r6.log`、`codex-collector-real-sessions-r6.log` |
| r6 BUILD / 本地安装与打包 | 清空 `apps/macos/.build` 与干净模块缓存后执行 `MACOS_ARCH=arm64 SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r6-build-clang-cache-final bash scripts/build-macos.sh`；安装至 `/Applications/OpenUU.app` 后核验 | 干净全量构建 r6 Rust release staticlib + Swift release App；ad-hoc codesign；arm64 thin；版本 0.12.5 / build 1206 | 构建退出码 0、`Build complete! (75.22秒)`；build/installed binary SHA-256 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`，`codesign --verify --deep --strict` 通过，`nm -gU` 含 3 个 Agent 导出符号；DMG 19M SHA-256 `df8c26c0c9adc62021f4f2cd22f9b9f50778601bfed3f657ea225d9949e474c1`（CRC VALID）、ZIP 17M SHA-256 `b4a5ee9c2b38faf87e9ed9a75ce92505c43f671d0f1ff1a21f1f6faedeaccf0b`（`unzip -t` 无错） | `macos-app-build.r6.log`、`macos-app-install.r6.log`、`macos-app-verification.r6.log`、`macos-dmg-r6-verify.log`、`macos-zip-r6-verify.log` |
| r6 MACUI / UI harness | `bash tests/agent_monitor_ui/run.sh`（`PanelUIHarness.swift`） | 焦点模态断言通过；四场景 `NSPanel` 与 hosting view 保持 620×680 | 输出 `focus modality: all assertions passed`、四场景 `frame=(0.0, 0.0, 620.0, 680.0)` 与 content `620×680`、`AgentMonitorPanelUIHarness: all assertions passed`；仅为进程内布局断言 | `reports/agent-monitor/tests/agent-monitor-ui-harness-r6.log` |
| r7 旧进程根因与投影链诊断 | 本机现场时间线比对、SQLite 状态核对、临时真实链路 21 条 collector records 往返验证 | 判断“远端有任务、本地面板为空”的原因，并区分投影解码缺陷与进程版本问题 | **根因定位**：r6 安装后旧 OpenUU 进程 PID `40722`（启于 `02:17:51 GMT`）未退出；r6 binary mtime `04:14:40 GMT`、安装约 `04:15:03 GMT`，旧进程处理了 `05:47` 连接/自动授权但无 r6 解码器与 collector。SQLite `tasks=0` 不能单独证明未收到投影（任务在 `AgentMonitorPanelModel` 内存）；21 条真实链路记录经 Rust FFI Host/Observer 往返、tag15 解码、Swift `ProjectionWireCodec`/`ProjectionWireMapper`、`PanelModel.apply` 未发现确定性投影缺陷 | 脱敏诊断摘要；不含会话正文、路径、提示词、设备码、密码或授权 ID |
| r7 独立 Swift 入口/运行态逻辑 | 独立入口/运行时测试集（17 组，r6 16 + `bundle freshness & projection copy`） | 旧安装包替换探测、固定错误码/频率限制、任务空态文案准确，既有入口/玻璃/外部点击/模态断言无回归 | **17 组全部通过**；真实文件替换探测通过；`AGENT` 日志仅固定阶段码/frame tag/任务数/字节数，无设备/授权 ID、路径或正文，重复错误限频；仅为逻辑/源码断言，不代表真实双机端到端 | `reports/agent-monitor/tests/swift-agent-monitor-entry.r7.log` |
| r7 Codex collector 复跑 | `AgentMonitorCodexCollectorTests` | 既有终态单调、超长 lifecycle 降级、64 条上限、隐私假名与来源恢复无回归 | **9 passed / 0 failed** | `reports/agent-monitor/tests/codex-collector-r7.log` |
| r7 BUILD / 本地安装、重开与打包 | 干净构建 r7 arm64 App；安装至 `/Applications/OpenUU.app`；校验签名/架构/符号/哈希并重启；只读挂载 DMG 与解包 ZIP 核验 | 版本 0.12.5 / build 1207；包内与安装二进制一致；启动日志确认 build 1207 与运行时启动 | `Build complete! (75.66秒)`；binary SHA-256 `3119c58debc4a9c80b0cdbfe41f18033a445ef63bd4e92400198a40d14447782`；`codesign --verify --deep --strict` 通过、thin arm64、三 Agent 导出符号齐全；DMG 19M `ce959a4d1a2bee71716574d65c95b42552765e3d7c20a6cf4cc41ce80bc1fa78`（CRC VALID）、ZIP 17M `51c78e0a1891b52fead9e31f955e0f3fa9ebc92126daa21fa3ed4beb31cb669a`（`unzip -t` 无错）；日志见 `launched version=v0.12.5 build=1207` 与 `runtime_started` | `reports/agent-monitor/tests/macos-app-build.r7.log`、`reports/agent-monitor/tests/macos-app-install.r7.log`、`reports/agent-monitor/tests/macos-app-verification.r7.log`、`reports/agent-monitor/tests/macos-app-launch.r7.log`、`reports/agent-monitor/tests/macos-dmg-r7-verify.log`、`reports/agent-monitor/tests/macos-zip-r7-verify.log`、`build/dist/SHA256SUMS.r7` |
| r7 MACUI / UI harness | `bash tests/agent_monitor_ui/run.sh`（`PanelUIHarness.swift`） | 焦点模态断言通过；新增 `observer ready empty` 空态文案，五状态均保持 620×680 | `focus modality: all assertions passed`；initial/settings/source detail/confirmation/observer ready empty 五状态均为 `frame=(0.0, 0.0, 620.0, 680.0)`、`content=(0.0, 0.0, 620.0, 680.0)`、`AgentMonitorPanelUIHarness: all assertions passed` | `reports/agent-monitor/tests/agent-monitor-ui-harness-r7.log` |
| r5 远端自动授权现场（历史） | 用户远端只读报告：远端 arm64 macOS 27.0（26A428）r5；连接/授权日志与签名/哈希核对 | 只读验证自动授权链路与原远控/Viewer 存活 | **PASS（仅 r5 自动授权链路）**：首连 `10:39:43.077` → `10:39:43.601` 写入 active grant（约 `0.524s`）；重连 `10:50:32.058` → `10:50:32.117` 自动更新 revision=3/active（约 `0.059s`）；未人工批准、无待审批/超时/失败；`10:43:25` 出现 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 短暂断开后重连（根因未查清）；任务投影 `tasks=0` 等缺口确认 | 脱敏用户只读报告摘要（不含密码/设备代码/PIN/会话正文）；仅 r5，不外推 r6/r7 双机 |
| r5 真实远控 Coding 观察（历史） | 本机 r5 通过 OpenUU 原生远控连接用户提供的远端 Mac；旧 r4 Host 20 秒超时后用户手动批准订阅 | 观察真实远控连接、Coding 入口、等待/超时、人工批准后成功态与原远控存活 | 已观察：按钮先“等待 Host 授权…”并报超时，用户手动批准后设备卡变绿色“Coding 监控中”、面板“Host 已批准订阅…”，原远控保持“操控中 · Iroh 直连” | `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` 与两张 r5 截图 |
| 历史 r4 固定尺寸、去焦点框与真实点击 | 已安装 r4 App 上执行 16 次真实点击并核对 13 项断言、窗口边界与 front app；检查 7 张截图（r5/r6/r7 面板样式/布局未改，r4 产物为历史） | 设置按钮打开监控面板设置后不拉长面板且卡片可点击；开关/完成/确认/取消/来源详情均可操作；指针点击无蓝色焦点框 | 13 项断言通过：干净启动、设置、开关开/关、完成、确认、取消、来源详情开/关全程保持 620×680；按钮点击后截图无蓝色焦点框；面板内点击保持；点击外部 ChatGPT 关闭且 front 不变；状态项可重新打开再关闭 | `reports/compatibility/glass/r4-ui-acceptance-evidence.txt`、`2026-12-24-r4-*.png` |

补充的 FFI/通道回归（均在 r6 `agent_channel_ffi` 22 项或 `openuu-core --lib agent` 21 项内，历史 r4 全量归档在 `*.r4.log`/`openuu-core-full.log`；r5 20 项为历史轮次）：

- `runtime_destroy_waits_for_in_flight_observer_frame_callback` 与 `runtime_destroy_waits_for_in_flight_observer_status_callback`：runtime destroy 等待在途 observer frame/status 回调结束。
- `disconnected_status_finishes_before_reconnect_connected_status`：断开状态先于重连成功状态串行完成，旧会话回调不再干扰新会话。
- `automatic_hello_and_rapid_frames_preserve_send_order`：自动 Hello 后 600 帧快速发送保持 FIFO 序号 1..600；`MAX_AGENT_OUTBOX_PENDING=1024` 提供有界 outbox。
- `agent_channel_ffi_is_independent_from_remote_session`：空 target 与非法 UTF-8 target 被拒绝且不破坏原 viewer 会话。
- `status_callback_can_reenter_agent_status_and_arguments_are_validated`：状态回调重入、参数校验及锁外原子状态快照不产生死锁/撕裂。
- Agent 入站队列为有界通道（容量 1024），溢出只关闭 Agent 入站流并记录告警，不阻塞普通 Ping；协议与传输测试同时覆盖角色方向、特性位与失败校验不消耗 sequence。
- **r5 Coding 自动授权回归**：仅当 Host 本机、pending 存在、订阅 ID 带 `coding-mode:`、pending 设备 ID 与 Agent 逻辑对端一致且 `rt.active_session` 为 `HostInbound` 且 peer id 一致时，`openuu_agent_approve_coding_grant` 才复用真实 `GrantEngine` 批准/持久化/install_grant/发送；无 Viewer、身份不匹配、非 coding 订阅及仅出站 Client（即使 peer id 相同）均返回 `-6` 且保留 pending/人工批准；自动批准后 Viewer 仍存活并可收 badge，撤销后 Viewer 仍可收 badge。
- 真实授权接线回归：未授权发送返回 `-6`、过期/非法 scope/旧 revision 拒绝、手工经 `openuu_agent_send_frame` 伪造接受授权或撤销拒绝、`orca` 限定 scope、拒绝后可重新请求批准、Host 撤销后 Agent 断开且 Viewer 通路不中断、任意一端本地持久化 revoked 在 accepted `HelloAck` 后自动重放 `SubscriptionRevoke`、跨 Host 重启仍 revoked rev2、错误 `host_generation` 不转发 Hello。
- `revoking_inactive_grant_does_not_disrupt_other_agent_session`：撤销非当前活动授权仅更新持久化记录，不清空/终止另一活动 Agent 会话的 outbox/writer，后者仍可发送并收到快照。
- `offline_observer_revoke_reconciles_after_reconnect` 与重连重放：Observer 离线本地撤销后重连，在 accepted `HelloAck` 后自动重放持久化 `SubscriptionRevoke` 并完成跨端对账；`host_revoke_preserves_viewer_and_persists_revocation_across_restart` 断言 Host 撤销后重连自动重放撤销并断开、跨重启仍 revoked rev2。
- 发送前重核权：Agent outbox 项保存帧，单 writer 在真正发送前用真实 `GrantEngine` 对整个帧重新核权（含 scope/过期/修订），避免续期降 scope 的排队竞态。
- 高层 FFI 与审查修复：新增 `openuu_agent_accept_hello`、`openuu_agent_request_subscription`、`openuu_agent_pending_subscription_json`（r5 新增 `coding_mode` 字段）；`HelloAck` 仅在入队成功后提交；accepted `HelloAck` 后的撤销重放失败返回错误，幂等重试会再次重放；raw `send_frame` 不能绕过一次性 `HelloAck` 或已接受授权/撤销；重复入站 `HelloAck` 拒绝；待审批订阅 JSON 去除 nonce。
- **r6 投影与编码回归**：`openuu_agent_send_projection_snapshot_json` 严格白名单解析并拒绝未知字段/非法枚举/不安全别名/超限编码，复用真实授权与有序 outbox；`openuu_agent_decode_projection_frame_json` 仅接受 tag15/16 并严格 protobuf 解码输出 snake_case JSON；Snapshot/Delta 测试覆盖往返、隐私、拒绝/角色校验与 Delta 全枚举/畸形输入。
- **r6 授权/通知 UI 语义**：Swift `AgentMonitorProjectionWire` 严格解析 Snapshot/Delta，Delta notifications 映射为 `AgentMonitorNotificationReference`；preferred 授权按 `id+revision` 精确命中且必须为有效 `.observer`/`.hostToObserver`/`.statusProjection`/未撤销/未过期，preferred 无效即返回 `nil`；无 preferred 时只选有效 observer，禁止回退 Host 授权；通知按任务有效性/授权/revision/可行动性过滤去重并在撤销/过期/任务解决后清理；订阅 `-6` 且存在已撤销 observer projection grant 时进入不可重试 `revoked` 态（文案说明撤销记录保留、不自动恢复、原远控不受影响；当前无解除撤销/重置授权入口）。

## 3. 未验证边界

- 四类真实宿主的版本、启动入口、原生会话 ID、轮次映射、终态证据与真实通知延迟未采集；r6/r7 仅 Codex 本机 JSONL 做了只读采样（23 tasks，healthy），未验证双机传输或受控真实四来源。
- **r7 双机端到端尚未实测**：r6 安装后本机旧进程未退出是“远端有真实任务、本地面板为空”的直接原因，r7 已加入安装包替换探测与持久重启提示；r5 远端只读报告确认自动授权链路 PASS（首连约 0.524s、重连约 0.059s）但任务投影 `tasks=0` 等且 `10:43:25` 出现未定位 `EXC_BREAKPOINT`；需两端完全退出并重开 r7 后复测自动授权 + 真实 Codex 任务进入本地面板。真实远程安装/升级后的菜单/连接、真实中继计量、真实断网/重启、真实远控/剪贴板/文件并存回归仍未执行。
- 系统通知被拒绝时的真实 macOS 权限行为未执行。
- `GRANT` 的授权库/store 位于 `agent-monitor` 层；`openuu-core` 已通过 `AgentGrantStore` 接入真实持久化与 `GrantEngine` 授权门禁，生产 Swift 入口/运行时已编译链接并调用真实高层 FFI。r5 远端自动授权现场 PASS，但 r7 双机端到端、真实设备身份、旧端/中继，以及 `PeerSession.peer_device_id` 在 Iroh/PIN 等所有底层路径的密码学来源仍 `UNVERIFIED`；审批持久化/install 后入队失败原子性仍是残余风险。
- **生产链路现状**：r6 已新增只读 Codex JSONL collector、Snapshot/Delta 严格 FFI 编解码、Swift 投影解析/授权映射/通知过滤/revoked 态，并完成本机只读采样与独立逻辑/回环测试；r7 修复运行中安装包被替换后的重启提示、删除过期投影缺口文案并按连接/就绪/首帧状态显示准确空态，不改变采集、FFI 编解码或授权主链路。但 Orca/Claude/Antigravity 无生产采集器，Codex app-server 只读协议（可提供 waitingOnApproval/waitingOnUserInput/failed）未接入，JSONL 无稳定 waiting/failed（不伪造）；**两端 r7 双机真实任务端到端未验证**。`STATUSQA` 不能据此声称真实任务状态验收通过。
- 代次与缓存残余约束：`host_generation` 当前候选仍固定为 1（`AtomicU32::new(1)`），未实现持久化轮换；错配拒绝测试只证明绑定校验路径，不能声称真实代次轮换通过。`AgentGrantStore` 目前为单运行时缓存授权，同一配置目录多运行时共享的跨实例刷新未实现，属于残余约束/风险，需在真实宿主/双机验收前评估。
- `DIRECTONLY` 的产品级严格直连开关仍为 `BLOCKED`；仅 `follow_openuu` 可用，离线策略机不等于真实直连发送原语。
- 本报告中的 `PASS` 限定为离线逻辑/回环/回放、r7 本地 arm64 构建/安装/重开/打包、r7 17 组逻辑断言、collector 9 项、5 状态 UI harness、r6 历史 UI harness/16 组逻辑断言与本机真实只读采样，以及明确标注的 r5 远端自动授权现场；r5 旧 Host 人工批准现场与 r4 的 13 项真实点击/截图仅作历史基线。深色/高细节壁纸与多屏视觉、辅助功能、VoiceOver、系统通知权限及两端 r7 双机真实任务投影仍未验收。按 `docs/ai/scenarios/agent-status.md`，上述场景整体仍为 `UNVERIFIED`。

## 4. 解除阻塞所需

1. 两端均安装 r7 并**完全退出旧进程后重开**（确认启动日志 build 1207），复测自动授权（无需人工点击）、真实 Codex 会话经 Snapshot/Delta 进入本地面板与通知，并保留双端版本/日志/截图；同时排查 r5 远端 `EXC_BREAKPOINT` 根因。
2. 两台隔离测试 Mac、未修改官方 v0.12.5 旧端与可控测试账户；真实原远控/剪贴板/文件回归。
3. 补齐 Orca/Claude Code/Antigravity 生产只读采集器与 Codex app-server 只读协议（`thread/status/changed`、`turn/started`、`turn/completed` 等）；验证 waiting/failed 稳定来源与不伪造边界，并复测 Snapshot/Delta 双机任务展示与系统通知。
4. 各宿主受控测试账户、可触发 `running/waiting/completed/failed/limited/cancelled` 的只读观察入口与版本记录。
5. 未测应用/窗口/多屏交互、完整视觉/辅助功能与通知权限环境；已测单机点击序列不替代这些验收。
6. 可记录选路事件或带标签流量计量的受控网络（用于 MON02 及关联 COST/NET）。
