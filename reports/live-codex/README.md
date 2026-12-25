# LIVE / ALL · 真实宿主与四来源验收边界

- 任务：`LIVE`、`ALL`
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 候选提交：r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（分支 `feat/agent-monitor-v0.6`，已推送至私有仓库 `https://github.com/gjxsc/OpenUU`），并已创建私有预发布 Release `agent-monitor-r6`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r6`，含 r6 DMG、ZIP、`SHA256SUMS.r6`）；最新 **r6** 本地 ad-hoc arm64 App 已构建、安装并打包为 DMG/ZIP，无正式签名分发候选包；本次六份文档同步改动将在后续收口提交中推送
- 环境：macOS 27.3 (26C62) arm64，Rust/Cargo 1.96.0；已用 CLT SDK 26.5 完成 r6 arm64 App 干净全量构建；有一台用户提供的真实远端 Mac 的 **r5 只读联调报告**（自动授权链路、任务投影与短暂异常），另有旧 r4 Host 手动批准现场作为历史；仍缺两端 r6 `mac_pair`、受控真实四来源宿主、完整 Xcode 归档/universal、正式签名与真实视觉/通知环境
- 验收结论：**真实 Codex 受控会话端到端、r6 双机任务投影及 `ALL` 四来源真实运行/等待/完成与入库均 `UNVERIFIED`；r6 已实现只读 Codex JSONL collector → Snapshot/Delta 严格 FFI → Swift 投影/通知/`revoked` 的本地闭环，并完成本机真实 JSONL 只读采样（23 tasks、`source_healthy=true`）、定向测试、16 组 Swift 断言、UI harness 与 arm64 构建/安装/打包；r5 远端只读报告仅证明 r5 自动授权链路 `PASS`，同时确认任务投影 `tasks=0` 与未定位 `EXC_BREAKPOINT`，不得外推为 r6 双机、真实任务面板或正式发布通过。**
- 脱敏声明：本机真实 Codex 采样仅只读最近 JSONL 并上行业务状态投影（枚举、时间、耗时、错误码及假名），未上行正文、路径、标题、预览、工具参数/输出、提示词或凭据；未核验远端设备代码/访问密码、私钥、访问令牌或剪贴板内容。

## 1. LIVE 真实 Codex 会话

当前没有可控的真实 Codex 宿主环境，也没有两台可自由配置的隔离测试 Mac 或真实中继路径；r6 仅在本机对真实 Codex JSONL 做了只读采样，不能替代真实双机 `LIVE` 流程，因此以下 `LIVE` 断言均未执行（r5 远端只读报告与旧 r4 Host 人工批准现场仅见 §2 历史/有限现场）：

- 真实 Codex 任务从 `running → awaiting_approval/waiting → completed` 的只读采集；
- 真实宿主原生会话 ID、轮次 ID、终态证据与后台活动判定；
- 真实路径下的授权、握手、快照、增量、心跳、回执与断网重连；
- 真实系统通知、徽标、点击定位、面板展示与端到端延迟统计；
- 真实中继/严格直连路径与按标签流量计量。

这些项目保持 `UNVERIFIED`；在获得受控账户和隔离测试环境前，不生成虚假的真实会话记录，也不把 JSONL 缺少稳定来源的 `waiting`/`failed` 伪造成真实状态。

## 2. 离线回放、本地构建与有限现场证据（不是 LIVE）

已有证据只能证明离线逻辑、本机回环/构建、本机只读采样、有限 UI 逻辑，以及 r5 远端自动授权和旧 Host 人工批准的有限现场，均不构成 `LIVE`/`ALL`：

| 证据 | 范围 | 结果 | 日志 |
| --- | --- | --- | --- |
| r6 核心定向回归与离线黄金 | `agent_channel_ffi`（r5 4 个 coding grant 测试 + r6 2 个严格 Snapshot/Delta 编解码测试）、`openuu-core --lib agent`、`run_golden.sh` | `agent_channel_ffi` **22 passed / 0 failed**、`openuu-core --lib agent` **21 passed / 0 failed**、`run_golden.sh` 退出码 0；仅证明离线/本机回环、严格线格式与黄金兼容 | `reports/agent-monitor/tests/agent_channel_ffi.log`、`openuu-core-agent-lib.log`、`run_golden-r6.log` |
| r6 Codex 只读 collector 与本机真实 JSONL 采样 | `AgentMonitorCodexCollectorTests`；对最近真实 Codex JSONL 的本机只读采样 | collector **9 passed / 0 failed**；本机真实采样 `1.863s`、JSON `12813 bytes`、`23 tasks`（`22 completed / 1 running`）、`source_healthy=true`；覆盖 64 KiB 增量、不完整行缓冲、终态单调、超长 lifecycle 降级、64 条上限与 SHA-256 假名；未验证双机传输、系统通知或 `waiting`/`failed`（JSONL 无稳定来源，不伪造） | `reports/agent-monitor/tests/codex-collector-r6.log`、`codex-collector-real-sessions-r6.log` |
| r6 Swift 入口/运行时测试、UI harness 与本地 arm64 App/DMG/ZIP | 16 组独立 Swift 入口/运行态/投影授权断言；面板 UI harness；清空 `.build` 后 CLT SDK 26.5 干净全量构建、安装、签名及 DMG/ZIP 核验 | 16 组全部通过（新增投影线解码/映射、授权/通知过滤/撤销、Coding 授权临界区）；UI harness 四场景 620×680 且焦点模态通过；`Build complete! (75.22秒)`，版本 `0.12.5` / build `1206`；`build/OpenUU.app` 与 `/Applications/OpenUU.app` 为 thin arm64、ad-hoc 有效、二进制 SHA-256 均为 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`；DMG 19M SHA-256 `df8c26c0c9adc62021f4f2cd22f9b9f50778601bfed3f657ea225d9949e474c1`（CRC VALID），ZIP 17M SHA-256 `b4a5ee9c2b38faf87e9ed9a75ce92505c43f671d0f1ff1a21f1f6faedeaccf0b`；`nm -gU` 含 `_openuu_agent_approve_coding_grant`、`_openuu_agent_send_projection_snapshot_json`、`_openuu_agent_decode_projection_frame_json` | `swift-agent-monitor-entry.r6.log`、`agent-monitor-ui-harness-r6.log`、`macos-app-build.r6.log`、`macos-app-install.r6.log`、`macos-app-verification.r6.log`、`macos-dmg-r6-verify.log`、`macos-zip-r6-verify.log`、`build/dist/SHA256SUMS.r6` |
| r5 远端只读联调报告（仅 r5 现场） | 远端 arm64 Mac（macOS 27.0 / 26A428）安装 r5 后的自动授权链路与任务投影只读观测 | **r5 自动授权链路 PASS / 任务投影缺口 / r6 双机 UNVERIFIED**：首连 `10:39:43.077` `agent_monitor/connect` → `10:39:43.601` 写入 active grant（约 `0.524s`）；断线重连 `10:50:32.058` → `10:50:32.117` 自动更新 `revision=3 / active`（约 `0.059s`），未人工批准；真实非交互 Codex 会话 exit 0（约 `15.122s`）但 `tasks=0 / events=0 / streams=0 / source_health=0 / notifications=0 / pending_outbox=0`；`10:43:25` 出现 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 后短暂断开并重连，根因未查清；远端当时无可用 app-server listener 或 OpenUU/Codex hooks 配置 | 用户 2026-12-24 远端只读联调报告摘要（脱敏；不含设备代码/访问密码）；r5 结果不代表 r6 双机或真实任务投影通过 |
| r5 旧 Host 人工批准现场（仅历史） | 本机 r5 经 OpenUU 原生远控连接旧 r4 Host（Iroh 直连），点击设备卡“Coding 模式” | 仅旧 Host 手动批准路径 `PASS`：旧 Host 无自动授权 FFI，20 秒超时显示重试；用户手动批准后设备卡变绿色“Coding 监控中”，面板提示“Host 已批准订阅：观察端授权已写入本机授权库。”，原远控保持在线；不证明自动批准或任务投影 | `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`、`2026-12-24-r5-coding-waiting-host.png`、`2026-12-24-r5-coding-active-manual-approval.png`；仅作历史现场 |
| r4 历史本地 UI 与真实点击基线 | 独立入口/运行时测试 12 组；面板 UI harness；r4 7 张截图与 13 项真实点击断言 | 历史 UI 基线通过：r4 监控面板设置/开关/完成/确认/取消/来源详情全程保持 620×680、可点击且无蓝色焦点框；外部点击收起与状态项开关正常，保留 r3 圆角/global monitor 和 r2 fresh-pref 默认监控及 in-family 激活行为；r5/r6 未改面板样式/布局，r6 重跑 UI harness 与逻辑断言但未重跑 r4 整套真实鼠标点击 | `reports/compatibility/glass/r4-ui-acceptance-evidence.txt`、`2026-12-24-r4-*.png`（7 张）、`reports/compatibility/glass/README.md`；r3 及更早记录仅作历史 |
| r4 历史离线回放基线 | Codex 适配器单测、四来源集成回放、模拟首片与离线 Harness（r6 未重跑这些附带包） | 历史基线：Codex 适配器 `15 passed`（含在 `agent-providers` `55 unit`）；四来源集成 `10 passed`；模拟首片 `2 passed`；离线 Harness `5 passed` | `reports/agent-monitor/tests/agent-providers.log`、`agent-slice-tests.log`、`agent-harness-tests.log`；r4 全量去重 `345 passed / 4 ignored` 仅作历史基线，不与 r6 定向计数混算 |

上述回放与模拟结果只覆盖合成输入和测试网络；`agent-slice-tests` 中的“远控槽位”也是假会话，不构成真实 OpenUU 远控、剪贴板或真实任务 UI 验收。r6 本地 App 构建/安装、16 组入口/运行时断言、collector 9 项、本机真实 JSONL 只读采样、UI harness 四场景与定向回环测试只证明编译链接、离线/本机逻辑、有限窗口布局及本机只读采集/解码闭环，不构成 r6 双机端到端、受控真实宿主、真实任务面板或完整视觉/辅助功能验收。r5 远端报告仅证明 r5 自动授权链路，r5 旧 Host 现场仅证明旧 Host 手动批准后原远控存活；r4 的 7 张截图与 13 项真实点击仅保留为历史 UI 基线，r3/r2/r1 记录仅作历史。

## 3. ALL 四来源真实覆盖

`ALL` 要求 Codex、Orca、Claude Code、Antigravity 的真实运行、等待、结束与跨来源语义全部验证。当前仅有离线适配器覆盖：

| 来源 | 合成夹具 | 离线单测 | 真实宿主 |
| --- | --- | --- | --- |
| Codex | 7 | 15 | 本机真实 JSONL 只读采样 `PASS`（23 tasks、healthy）；受控真实宿主与 r6 双机端到端 `UNVERIFIED` |
| Orca | 6 | 11 | `UNVERIFIED` |
| Claude Code | 7 | 11 | `UNVERIFIED` |
| Antigravity | 5 | 14 | `UNVERIFIED` |

离线回放与隐私过滤 `PASS` 不代表任何真实宿主可发现、可只读订阅、可准确判定终态或可安全观察。r6 仅新增 Codex JSONL 本机只读采集器；Orca、Claude Code、Antigravity 无生产采集循环，Codex app-server 只读 `thread/list`、`thread/read`、`thread/loaded/list`、`thread/turns/list` 及 `thread/status/changed`、`turn/started`、`turn/completed` 仍未接入，因此无法可靠映射 `waitingOnApproval`、`waitingOnUserInput`、`failed`。真实四来源覆盖矩阵、版本记录与双机端到端结果仍缺失。

## 4. 原生生产接线与任务投影现状

- 生产入口已脱离示例数据：`AgentMonitorEntryController` 以 `waitingForRuntime` 初始化；`AgentMonitorRuntimeCoordinator` 调用真实 `openuu_agent_configure_host/status/grants/pending/accept/request/approve/reject/revoke/connect/disconnect` 与 r5 的 `openuu_agent_approve_coding_grant`；`OpenUUAppDelegate` 传入 `state.hostBridge`。r5 在已连接设备卡第二行新增“Coding 模式”按钮，点击后建立 `coding-mode:<uuid>` 订阅并等待 Host 授权；原远控断开、删除设备、全部断开或关闭监控时停止对应 Coding observer。
- r6 已接通 Codex 本地只读任务采集与线格式闭环：存在有效 active Host grant 时，`AgentMonitorRuntimeCoordinator` 启动 `AgentMonitorCodexCollector`；每次重建生成唯一 `codex-jsonl-<uuid>` streamID；断开、撤销或发送失败时停止 collector。collector 读取最近 Codex JSONL，采用 64 KiB 增量、不完整行缓冲、终态单调、超长 lifecycle 降级、64 条上限与 SHA-256 假名，仅映射 `running`、`completed`、`cancelled`；running 长期停滞映射为 stale/`stopped_unconfirmed`，不伪造 `waiting` 或 `failed`。
- Snapshot/Delta 严格编解码已接通：`openuu_agent_send_projection_snapshot_json` 对枚举、数量、安全标签与 64 KiB 限额做白名单校验并复用真实授权和有序 outbox；`openuu_agent_decode_projection_frame_json` 仅接受 tag 15/16 并严格解码 protobuf；Swift `AgentMonitorProjectionWire` 严格解析并映射 Delta notifications，preferred 授权按 `id+revision` 精确命中有效 observer/`hostToObserver`/`statusProjection` 且不得回退 Host 授权；通知按任务有效性、授权、revision 与可行动性过滤去重；撤销或订阅返回 `-6` 且存在已撤销 observer projection grant 时进入不可重试 `revoked` 态（撤销记录保留、不自动恢复、原远控不受影响，当前没有“解除撤销/重置授权”入口）。
- r6 本地 arm64 App 已完成干净全量编译链接、安装与 DMG/ZIP 核验，并保留 Liquid Glass 样式、26pt 连续圆角裁切/圆角外无直角、固定 620×680 设置面板、去蓝色焦点框、global outside-click monitor、fresh-pref 默认监控及 in-family 激活行为；r6 UI harness 与 16 组 Swift 逻辑断言通过。r4 的 13 项真实点击与 7 张截图仅作为历史 UI 基线，r5 远端自动授权报告与旧 Host 手动批准现场仅作为各自范围的有限现场。
- **残余生产缺口与风险**：Orca、Claude Code、Antigravity 仍无生产采集器；Codex app-server 只读协议（`thread/list`、`thread/read`、`thread/loaded/list`、`thread/turns/list` 与 `thread/status/changed`、`turn/started`、`turn/completed`）尚未接入，因此 JSONL 无法稳定提供 `waitingOnApproval`、`waitingOnUserInput`、`failed`；`host_generation` 固定为 1 且未持久化轮换；`AgentGrantStore` 为单运行时缓存，同配置目录多运行时不会跨实例刷新；审批持久化/install 后入队失败的原子性仍是残余风险。

因此 `SLICE` 的模拟逻辑、本机真实 JSONL 只读采样与本地 App 编译链接必须和双机真实任务数据闭环分开记录；`LIVE`、`ALL`、`STATUSQA`、`E2EQA` 与真实任务 UI 不能据此宣称通过。

## 5. 解除阻塞所需

1. 在用户提供的远端 Mac 安装最新 r6，复测两端 r6 由 Host 自动批准、无需人工点击的 Coding 模式，并运行真实 Codex 任务确认远端只读采集经 Snapshot/Delta 上行且本机面板出现任务（仅 `running/completed/cancelled` 与 stale/`stopped_unconfirmed`，不伪造 waiting/failed）；同时排查并定位 r5 报告中 `10:43:25` 的 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP`，并准备两台隔离测试 Mac（候选与固定上游/旧端对照）、受控网络与带标签中继计量；必要时受控 `mac_pair`/`wan`/`old_client`。
2. 为四个宿主提供受控测试账户、固定版本、受支持启动入口、只读观察能力和可触发各阶段状态的合成任务；禁止接入真实用户会话。为 Codex 接入已安装 app-server 的只读协议，将 `Thread.status.activeFlags` 映射为 `waitingOnApproval`/`waitingOnUserInput`、`Turn.status` 映射为 `inProgress/completed/failed/interrupted`，只上行状态枚举、时间、耗时与错误码，不上行正文、路径、标题、预览、工具参数/输出或错误消息文本。
3. 为 Orca、Claude Code、Antigravity 实现生产只读采集循环并纳入同一严格 Snapshot/Delta 投影与隐私白名单；不得以合成回放替代真实宿主覆盖。
4. 完整 Xcode 归档/导出、`x86_64-apple-darwin` Rust target 与 Developer ID/公证资源，用于正式 universal App 与发布；当前 r6 arm64 仅为本地 ad-hoc 测试包，正式 `PKG` 仍 `BLOCKED`。
5. 在 r6 双机任务投影与受控四来源链路完成后，执行 `LIVE`、`ALL`、`STATUSQA`、`E2EQA`、`COMPATQA` 与真实视觉/辅助功能验收，并关闭 `host_generation` 持久化轮换、多运行时授权缓存刷新及审批入队原子性残余风险。

在上述资源、生产采集/投影链路与真实验收完成前，`LIVE`、`ALL`、`STATUSQA`、`E2EQA` 与 `COMPATQA` 保持 `UNVERIFIED` 或 `BLOCKED`，不得用离线回放、合成夹具、本机只读采样、r5 远端自动授权现场、旧 Host 人工批准或本地 App 构建替代。
