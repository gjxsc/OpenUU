# E2EQA / COST · 双机端到端与流量计量验收

- 任务：`E2EQA`（依赖 `STATUSQA`、`COMPATQA`、`ALL`、`CHANNEL`、`DIRECTONLY`、`SYNC`、`ENV`；覆盖 E2E01–E2E05、COST01–COST05）
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 候选标识：**r11 为当前私有预发布候选**，功能提交 `86b2afbc1787a80adb80b320169ae09fc598d105` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，tag `agent-monitor-r11` 指向该提交，并创建私有预发布 Release `agent-monitor-r11`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r11`，targetCommitish `86b2afbc1787a80adb80b320169ae09fc598d105`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`，publishedAt `2026-12-24T15:18:40Z`）。版本 `0.12.5` / build `1211`，本机 arm64 ad-hoc App/DMG/ZIP；GitHub assets 均验证 `uploaded`：DMG `OpenUU-AgentMonitor-LiquidGlass-arm64-r11.dmg` size `21245729` / digest `sha256:dd633e6bc3c9f2863767aa66c7efdf67654a047981d6a2702a1622afa4854ab7`、ZIP `OpenUU-AgentMonitor-LiquidGlass-arm64-r11.zip` size `18483589` / digest `sha256:03a9caea491d90ce9daaa7a37418c4ff127416e3443101d1fa8bdc718ac62fa6`、`SHA256SUMS.r11` size `224` / digest 与文件自身 SHA-256 均为 `a0374e429cc6af576d30e23bc2e5377067fbad85746713aad097d1a1519c6688`。本批 r11 文档同步随收口提交推送；r10（提交 `853f55e98041994ef31f92b9ac371db37bfcc370` / Release `agent-monitor-r10`）、r9（提交 `879775bede96c26103daa9aef39316a5b98326e2` / Release `agent-monitor-r9`）、r8（提交 `67f94d298cc085f96f30f5e58c82a69c5fa59ba9` / Release `agent-monitor-r8`）及更早提交、Release 与日志继续保留为历史证据；**r10 及更早包均已作废，仅作历史基线**。
- 环境：macOS 27.3 (26C62) arm64，Rust/Cargo 1.96.0；r11 arm64 App 已通过 CLT SDK 26.5 构建、安装、启动冒烟（`Build complete! (68.29秒)`；binary size `49218256` bytes；`build/OpenUU.app` 与 `/Applications/OpenUU.app` 二进制 SHA-256 均为 `04f2df172ca7f9086296db466b07d2bea064f6f31ae33ec9bcdbbea8ce7a1c92`；codesign 严格校验通过、arm64、24 个 Agent 导出符号；启动 pid `22839`，日志确认 `build=1211` / `runtime_started` / `approval_bridge_listening`；DMG `21245729` bytes SHA-256 `dd633e6b…` VALID、ZIP `18483589` bytes SHA-256 `03a9caea…` 与 `unzip -t` 无错）。用户远端只读报告提供 r5 自动授权链路 PASS（首连约 0.524s、重连约 0.059s）与任务投影缺口（`tasks=0` 等，且 `10:43:25` 出现未定位 `EXC_BREAKPOINT`）；旧 r4 Host 人工批准现场为历史。r6 安装后本机旧进程未退出已定位为“远端有任务、本地面板为空”的直接原因；仍缺两端 r11 隔离双机、受控 WAN/切网、真实中继计量、完整 Xcode/universal、真实 13 来源与真实 Hook/原远控/剪贴板/文件回归环境。
- 验收结论：**E2E01–E2E05 与 COST01–COST05 全部继续保持 `UNVERIFIED` / `BLOCKED`；尚无完整真实双机 E2E、真实中继计量或原功能回归通过记录，`MAC1` 仍未通过，`DIRECTONLY` 仍为 `BLOCKED`。** r11 新增证据仅为离线逻辑、SQLite/JSON/投影缓存夹具、Hook 隐私哨兵与本机配置安装/卸载测试、离屏 UI harness、本机 arm64 构建/安装/启动冒烟、打包及私有预发布 Release：Entry 21 组、Approval 7 组、LocalAdapters 1391/0、ExtendedAdapters 9/0、MultiSourceCollector 2/0（116 assertions）、Hook 13/0、collector 10/0、metadata 6/0、Rust 28/67/35/24、UI harness 16 状态均 620×680 且焦点模态通过、Hook CLI 合成输入 `hook_cli_exit=0/stdout_bytes=0/stderr_bytes=0`。上述证据**不包含**真实双机 13 来源、真实宿主打开/关闭后实时变化、真实 6 工具 Hook 触发与完整远程审批、真实双机 Coding 自动授权、真实任务投影或真实中继计量，不能作为任何 E2E/COST 场景通过；r10/r9/r8/r7/r6/r5 历史证据保持原边界。
- 脱敏声明：全部离线夹具和日志为合成/脱敏数据；未读取真实宿主会话、剪贴板、凭据、私钥或用户内容。

## 1. 仅作非真实验收参考的离线证据

以下离线证据只能说明本机逻辑、策略/状态机或合成回放语义，**不能作为 E2E 或 COST 通过证据**；其他 Rust 回环/黄金/授权测试也不列为 E2E/COST 验收证据：

| 来源 | 覆盖范围 | 结果 | 日志 | 不能证明什么 |
| --- | --- | --- | --- | --- |
| r11 13 来源只读适配 / 多源采集 / 授权标题 / Hook 隐私与配置 / UI | 独立 Entry/Approval/LocalAdapters/ExtendedAdapters/MultiSourceCollector/Hook/collector/metadata 断言、Hook CLI 合成输入、16 状态 UI harness、r11 Cargo 定向与本机 arm64 构建/打包 | Entry 21 组、Approval 7 组、LocalAdapters 1391/0、ExtendedAdapters 9/0、MultiSourceCollector 2/0（116 assertions）、Hook 13/0、collector 10/0、metadata 6/0；Rust `agent-monitor --lib` 28/0、`agent-providers` 57 unit + 10 integration = 67/0、`openuu-core --lib agent` 35/0（182 filtered）、`agent_channel_ffi` 24/0；UI 16 状态均 620×680、焦点模态通过；Hook CLI `exit=0/stdout=0/stderr=0`、元数据 spool 与 `privacy_check=PASS`；build 68.29秒、binary `04f2df17…`、DMG/ZIP 与私有预发布 Release assets 核验通过 | `reports/agent-monitor/tests/*-r11.log`、`swift-agent-monitor-*.r11.log`、`codex-*-r11.log`、`macos-*-r11.log`、`github-release-r11-verify.log`、`build/dist/SHA256SUMS.r11` | 真实双机 13 来源、真实宿主启停同步、真实 6 工具 Hook 触发与远程审批、真实 Coding 自动授权、真实任务投影、真实中继计量、真实远程安装/升级或原远控/剪贴板/文件兼容；只证明离线夹具、SQLite/JSON/投影缓存、隐私哨兵、离屏 UI 与本机构建发布，不能作为任何 E2E/COST 通过证据 |
| r10 历史本地验证（已归档） | Entry/Approval/collector/metadata、任务“全部”与元数据就绪提示、14 状态 UI harness、arm64 构建与私有预发布 Release | Entry 20、Approval 7、collector 10、metadata 6、UI 14 状态、build 1210、binary `67840185…`、Release `agent-monitor-r10`；仅作历史基线 | `swift-agent-monitor-*.r10.log`、`codex-*-r10.log`、`agent-monitor-ui-harness.r10.log`、`macos-*-r10.log`、`github-release-r10-verify.log` | 真实双机、真实任务“全部”、重连后 `metadata.read` 重协商或任何 E2E/COST 验收 |
| `agent-monitor` / `agent-harness-tests` 中的 `FakeNetwork`（r4 历史） | 重复/乱序、缺口重建、重连对账、路径切换与策略暂停 | r4 历史：`agent-monitor 25 passed`；`agent-harness-tests 5 passed` | `reports/agent-monitor/tests/agent-monitor.log`、`agent-harness-tests.log` | 真实 OpenUU 选路、真实断网/切网、真实中继和真实双机 |
| `SendPolicy::FollowOpenuu/DirectOnly` 状态机 | 默认策略允许中继语义；仅中继/未知路径时暂停；直连恢复后 reconcile | 包含在上述 25+5 项及 `agent-slice-tests 2 passed` | 同上、`agent-slice-tests.log` | 发送时原子直连证明、`agent_business` 零中继计量、产品 `direct_only` 开关 |
| `agent-slice-tests` 合成首片 | Codex 回放 → 脱敏投影 → protobuf → `FakeNetwork` → SQLite observer → 通知去重 | `2 passed`（r4 历史基线） | `reports/agent-monitor/tests/agent-slice-tests.log` | 真实双机/四来源、真实系统通知、真实远控/剪贴板；r6 已接通 Codex JSONL collector→Snapshot/Delta FFI→Swift 投影/通知/revoked 本地闭环（本机采样、FFI 22、Swift 16、collector 9 通过），r7 通过 17 组 Swift、collector 9、5 状态 UI harness 与 21 条链路诊断，但切片与本地采样仍不能替代真实双机任务闭环 |

`DIRECTONLY` 产品开关当前仍为 `BLOCKED`：上游控制发送没有“只有确认直连才发送并报告实际路径”的原子原语；r11 离线状态机与 13 来源测试不能替代该原语或实时路径/流量计量。`follow_openuu` 仍是唯一启用策略。

## 2. E2E01–E2E05 逐项状态

权威场景定义见 `docs/ai/scenarios/e2e.md`。所有场景均要求同一候选、两台真实测试 Mac、受控账户/网络和脱敏证据。

| 场景 | 标题 | 状态 | 关键缺项 | 离线参考（非真实验收） |
| --- | --- | --- | --- | --- |
| E2E01 | 异地双 Mac 默认模式双来源与收起提醒 | `UNVERIFIED` | `mac_pair`/`wan`、真实 Codex + Orca 受控账户、真实打开/关闭 Agent 的实时列表、实际路径/延迟采样、通知与徽标录屏 | r11 本地 13 来源适配、多源聚合/隔离与 UI harness 通过，但未连接真实双机运行列表、真实 Codex+Orca 账户、真实 13 来源、路径/延迟或通知/徽标录屏；r10/r9/r8 运行来源与层级证据仅为历史基线 |
| E2E02 | 端到端监控与原远控/剪贴板并存 | `UNVERIFIED` | `mac_pair`、真实原远控/剪贴板基线、真实四开关矩阵、6 工具 Hook 真实触发与 Coding 自动授权、性能采样 | r11 本地审批桥、Hook 配置备份/合并/卸载、隐私哨兵、16 状态 UI harness 与 App 启动不代表真实 Hook 触发、真实远控/剪贴板并存或真实 Coding 授权；r5 旧 Host 人工批准仅为历史 |
| E2E03 | 端到端复制/远控操作后切网与路径变化 | `UNVERIFIED` | 可切网络 `wan`、路径观测、真实剪贴板文本/图片与远控输入、重连时间线 | r11 未验证真实双机/切网列表同步或 Hook 事件重连；`FakeNetwork` 仅模拟重复/乱序与重连对账，无真实切网/路径证据 |
| E2E04 | 撤销监控后原授权与功能关闭对照 | `UNVERIFIED` | `mac_pair`、`old_client`/固定上游对照、真实原授权/远控/剪贴板/文件与重启后验证 | 无真实双机撤销/重启证据；r11 App 已链接生产 FFI（`04f2df17…`）并含 24 个 Agent 导出符号，本地测试覆盖 13 来源 wire、`native_action` 授权与 fail-closed 语义；真实设备身份、两端 r11 远程安装/自动授权/真实 Hook 与任务投影仍 `UNVERIFIED` |
| E2E05 | 双机默认/严格模式切换与不可直连兜底 | `UNVERIFIED` | 真实直连与仅中继双网、带标签中继计量、原远控/剪贴板并行、`direct_only` 产品开关（当前 `BLOCKED`） | r11 本地构建/测试不改变策略与计量边界；`DirectOnly` 状态机只证明“路径未知/仅中继时不发送”的模拟语义，不证明真实路径隔离或零中继业务流量 |

## 3. COST01–COST05 逐项状态

权威场景定义见 `docs/ai/scenarios/direct-only-cost.md`。没有带标签中继/代理计量与原始导出，不得声称 `agent_business` 中继字节为零。

| 场景 | 标题 | 状态 | 关键缺项 | 结论边界 |
| --- | --- | --- | --- | --- |
| COST01 | 默认 `follow_openuu` 在仅中继网络同步 | `UNVERIFIED` | `mac_pair`/`wan`、可审计中继计量点、真实原远控基线、类型化字节分账 | `follow_openuu` 策略仅离线 `PASS`；默认模式经真实中继与字节守恒未验证 |
| COST02 | 严格直连在有直连网络正常同步 | `BLOCKED` / `UNVERIFIED` | 真实直连双机、带标签计量、可发送的 `direct_only` 原语 | 产品开关保持 `BLOCKED`；无真实严格直连业务与零中继证据 |
| COST03 | 严格直连仅中继可用，随后恢复直连 | `BLOCKED` / `UNVERIFIED` | 可从仅中继切回直连的 `wan`、计量探针、真实 `direct_only` 路径 | 离线状态机不能替代真实暂停/恢复与计量；无零转发声明 |
| COST04 | 直连切换至中继或未知路径时立即停发 | `BLOCKED` / `UNVERIFIED` | 可制造路径降级的网络、高频事件、边界帧审计与计量 | 离线 downgrade 测试仅为策略逻辑，不是真实边界帧证明 |
| COST05 | 中继与基础设施独立计量审计 | `UNVERIFIED` | 受控探针部署/规则、原始导出 SHA-256、分方向/分类对账、基础设施分账与独立复核 | `agent_business`、`original_features`、协调/STUN/租约未真实分账，不能推断总成本为零 |

## 4. 失败条件与解除阻塞

任何真实场景若出现两任务合并/缺失、旧完成重提醒、切网后旧内容/旧通知重放、撤销失效、原远控/剪贴板/文件回归、毛玻璃不可读、无计量却宣称零中继、或 `direct_only` 假开关，均应判失败并阻止交付。

解除阻塞至少需要：

1. 两台隔离测试 Mac（候选同版本）与未修改官方 v0.12.5 旧端/固定上游对照。
2. 可切换 LAN/公网直连/仅中继/未知路径的受控网络，以及按帧分类、带标签的中继或代理计量点。
3. r11 的 13 来源受控账户/版本记录与可触发指定状态的无害任务：除既有 Codex/Orca/Claude/Antigravity 外，覆盖 ZCode、MiniMax Code、Kimi Code、Cursor、DSH、WorkBuddy、CodeBuddy、TRAE、T3 Code；记录真实原生接口或 SQLite/JSON/投影缓存只读降级、CLI-only 15 分钟活跃规则及真实 waiting/failed 来源边界。
4. 完整 Xcode/universal 归档、两端 r11 **完全退出旧进程并重开**（确认 build 1211）后的真实双机远程安装/13 来源实时列表同步/6 工具 Hook 安装与真实触发/授权标题与隐藏标题/未授权不读取标题列/Coding 自动授权+真实任务投影+完整远程审批，以及完整视觉/辅助功能/通知与旧端回归环境；r11 本地 arm64 App/DMG/ZIP、Entry 21/Approval 7/LocalAdapters 1391/ExtendedAdapters 9/MultiSourceCollector 2/Hook 13/collector 10/metadata 6、Rust 28/67/35/24、UI harness 16 状态与 Hook CLI 合成输入冒烟已存在，r10/r9/r8/r7/r6 本地闭环、旧进程诊断与 r5 远端现场均保留为历史，不替代这些真实验收条件。
5. 若开放 `direct_only`，先补足发送时原子直连证明原语并经独立复核；在此之前维持 `BLOCKED`。

上述真实证据齐备前，本报告保持 `UNVERIFIED`，不将 FakeNetwork、direct-only 状态机或 slice 模拟结果标为 E2E/COST 验收通过。

残余约束：当前候选 `host_generation` 固定为 1（`AtomicU32::new(1)`），未实现持久化轮换；`AgentGrantStore` 仅单运行时缓存授权，同一配置目录多运行时共享的跨实例刷新未实现。上述离线撤销跨重连对账结果不代表真实代次轮换或多运行时一致性已通过。

## 5. r11 当前候选验证与边界（不计为 E2E/COST 通过；r10/r9 历史保留）

- **发布状态**：r11 功能提交 `86b2afbc1787a80adb80b320169ae09fc598d105` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，tag `agent-monitor-r11` 指向该提交，并创建私有预发布 Release `agent-monitor-r11`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r11`，targetCommitish `86b2afbc1787a80adb80b320169ae09fc598d105`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`，publishedAt `2026-12-24T15:18:40Z`）；GitHub assets 均验证 `uploaded`：DMG `OpenUU-AgentMonitor-LiquidGlass-arm64-r11.dmg` size `21245729` / digest `sha256:dd633e6bc3c9f2863767aa66c7efdf67654a047981d6a2702a1622afa4854ab7`、ZIP `OpenUU-AgentMonitor-LiquidGlass-arm64-r11.zip` size `18483589` / digest `sha256:03a9caea491d90ce9daaa7a37418c4ff127416e3443101d1fa8bdc718ac62fa6`、`SHA256SUMS.r11` size `224` / digest 与文件自身 SHA-256 均为 `a0374e429cc6af576d30e23bc2e5377067fbad85746713aad097d1a1519c6688`。版本 `0.12.5` / build `1211`，本机 arm64 ad-hoc 产物；本批 r11 文档同步随收口提交推送，r10/r9/r8/r7/r6 提交、Release 与历史证据保持原样。
- **13 来源与只读降级**：13 来源固定顺序 `codex, orca, claude, antigravity, zcode, minimax_code, kimi_code, cursor, deepseek_harness, workbuddy, codebuddy, trae, t3_code`，source mask `0x1FFF`、scope 32；新增 ZCode、MiniMax Code、Kimi Code、Cursor、DSH、WorkBuddy、CodeBuddy、TRAE、T3 Code 共 9 个只读 Adapter。多源采集器每 2 秒聚合、隔离单源失败；采用原生优先与 SQLite/JSON/投影缓存内部只读降级；CLI-only 工具按最近 15 分钟活跃会话显示“已启动（活跃会话）”；敏感正文、提示词、路径、工具输入输出、凭证不外传。
- **授权标题边界**：工具 UI 仅在显式授权后读取并显示标题，同时提供“隐藏会话标题”开关；未授权或隐藏时不读取/不求值标题列，只使用显式命名。`LocalAdapters` 以 poisoned generated title column 证明 SQLite 求值会失败、以默认 VFS open sentinel 确认 Cursor 在未授权/隐藏时不打开 `conversation-search.db`，授权后才执行正常读取。该边界是夹具级隐私回归，不代表真实宿主标题/隐藏开关已完成双机验收。
- **6 工具 Hook 与隐私哨兵**：ZCode `~/.zcode/cli/config.json`、MiniMax `~/.minimax/hooks.json`、Kimi `~/.kimi-code/config.toml`、Cursor `~/.cursor/hooks.json`、TRAE CN `~/.trae-cn/hooks.json`、CodeBuddy `~/.codebuddy/settings.json`；仅在 UI 显式确认后自动备份/合并/幂等安装/卸载还原，不修改 Claude/Codex。`--agent-monitor-hook <source>` 静默退出 0，经字节级白名单扫描并以有界元数据 spool 输出脱敏事件；Hook 单元测试证明第三方条目保留/ID 幂等/异常回滚与隐私丢弃，但不证明真实宿主会按约定触发 Hook。
- **本地验证**：Entry **21 组**、Approval **7 组**、LocalAdapters **1391/0**、ExtendedAdapters **9/0**、MultiSourceCollector **2/0（116 assertions）**、Hook **13/0**、Codex Collector **10/0**、Metadata **6/0**；UI harness **16 状态**均 620×680 且焦点模态断言通过；Hook CLI 合成输入 `hook_cli_exit=0/stdout_bytes=0/stderr_bytes=0/spool_exists=true/privacy_check=PASS`；Swift debug `Build complete! (4.91秒)`、`git diff --check` 通过。Rust：`agent-monitor --lib` **28/0**、`agent-providers` **57 unit + 10 integration = 67/0**、`openuu-core --lib agent` **35/0（182 filtered）**、`agent_channel_ffi` **24/0**；`cargo fmt --check` 因 `rustfmt` 未安装未执行。arm64 App `Build complete! (68.29秒)`，binary size `49218256` bytes、SHA-256 `04f2df172ca7f9086296db466b07d2bea064f6f31ae33ec9bcdbbea8ce7a1c92`，安装版与 `build/OpenUU.app` 一致；codesign 严格校验通过、arm64、24 个 Agent 导出符号；pid `22839` 启动日志确认 `build=1211` / `runtime_started` / `approval_bridge_listening`；DMG `21245729` bytes `dd633e6b…` VALID、ZIP `18483589` bytes `03a9caea…` `unzip -t` 无错，包内版本/签名/符号/二进制一致，`SHA256SUMS.r11` 校验 OK。证据见 `reports/agent-monitor/tests/*-r11.log`、`swift-agent-monitor-*.r11.log`、`codex-*-r11.log`、`macos-*-r11.log`、`github-release-r11-verify.log`、`build/dist/SHA256SUMS.r11`。
- **r10 历史证据**：提交 `853f55e98041994ef31f92b9ac371db37bfcc370`、Release `agent-monitor-r10`（publishedAt `2026-12-24T10:36:15Z`）、build 1210 / binary `67840185…`，DMG `20852430` bytes `5aa0659a…`、ZIP `18150219` bytes `a7d99702…`、`SHA256SUMS.r10` digest `0e46e6b1…`，assets 均 `uploaded`；Entry 20 / Approval 7 / collector 10 / metadata 6 / UI 14 状态。该轮增加任务“全部”、按 Host+Agent 范围计数与安全元数据就绪提示；**r10 及更早包已作废，仅作历史基线**。
- **r9 历史证据**：提交 `879775bede96c26103daa9aef39316a5b98326e2`、Release `agent-monitor-r9`（publishedAt `2026-12-24T09:43:03Z`）、build 1209，Entry 20 / Approval 7 / collector 10 / metadata 6 / UI 13 状态；该轮修复项目/会话名解析、项目→会话→任务层级与四类远控快捷按钮，仅作历史基线。
- **不计为 E2E/COST 通过的边界**：上述 r11 证据仅为离线逻辑、SQLite/JSON/投影缓存夹具、标题读取边界与 Hook 隐私哨兵、Hook 配置安装/卸载测试、离屏 UI、Hook CLI 合成输入、本机 arm64 构建/安装冒烟、打包与私有预发布 Release；**不代表真实双机 13 来源、真实宿主打开/关闭后实时变化、真实 6 工具 Hook 触发、真实远程审批、真实双机 Coding 自动授权、真实任务投影、真实中继/带标签计量、真实 WAN/切网、真实远程安装/升级/回滚、旧端互操作或原远控/剪贴板/文件/输入回归通过**。`E2E01–E2E05` 与 `COST01–COST05` 全部继续保持 `UNVERIFIED` / `BLOCKED`，`DIRECTONLY` 仍 `BLOCKED`。

## 6. r7 根因诊断与本地修复（历史，不计为 E2E/COST 通过）

- **根因定位**：r6 安装后旧 OpenUU 进程 PID `40722`（启于 `2026-12-24 02:17:51 GMT`）未退出；r6 binary mtime `04:14:40 GMT`、安装约 `04:15:03 GMT`。旧进程处理了 `05:47` 连接与自动授权，但没有 r6 投影解码器与 collector；SQLite `tasks=0` 不能单独证明未收到投影，任务状态保存在 `AgentMonitorPanelModel` 内存中。
- **链路诊断**：21 条 collector records 经 Rust FFI Host/Observer 往返 → tag15 解码 → Swift `ProjectionWireCodec/ProjectionWireMapper` → `PanelModel.apply`，未发现确定性投影缺陷。
- **r7 修复**：新增 `AgentMonitorBundleFreshness`（记录可执行文件路径、mtime、size、inode；运行中发现安装包被替换时显示持久重启提示并仅记录一次 `bundle_replaced_requires_restart`）；删除过期投影缺口文案并按断开/就绪/首帧状态显示准确空态；`AGENT` 日志仅固定阶段码/frame tag/任务数/字节数，无设备/授权 ID、路径、正文或提示词，重复错误限频。r7 不改变投影采集、FFI 编解码或授权主链路。
- **r7 本地验证**：Swift 17 组（含真实文件替换探测）、collector 9 passed、UI harness 5 状态（含 `observer ready empty`，均 620×680）、`run_golden.sh` 退出 0；r7 arm64 App `Build complete! (75.66秒)`（0.12.5 / build 1207，binary `3119c58d…`、DMG `ce959a4d…`、ZIP `51c78e0a…`）已安装、重开并核验，启动日志确认 `build=1207` 与 `runtime_started`。
- **边界**：以上均为本机诊断/逻辑/构建/打包证据，不含两端 r7 双机端到端、受控 WAN/切网、带标签中继计量、真实四来源任务投影进入面板、真实剪贴板/文件回归或完整视觉/辅助功能；因此 `E2E01–E2E05`、`COST01–COST05` 全部继续保持 `UNVERIFIED` / `BLOCKED`。

## 7. r5 远端只读现场与旧 Host 观察（历史，不计为 E2E/COST 通过）

- **r5 远端自动授权链路（用户只读报告）**：远端 arm64 macOS 27.0（26A428）r5；DMG SHA 匹配 `cc8a…9119`、binary `337d…f195c`、`codesign --verify --deep --strict` 通过、`_openuu_agent_approve_coding_grant` 可见。首连 `10:39:43.077` `agent_monitor/connect` → `10:39:43.601` 写入 active grant（约 `0.524s`）；断线重连 `10:50:32.058` → `10:50:32.117` 自动更新 revision=3/active（约 `0.059s`）；未人工批准、无待审批/超时/失败；grant 为 `status_projection / host_to_observer / active`，scope 含 `status.read`、`codex`；远端 UI“本机被控：已开启”、Agent Monitor connected，并发远控 0 台/0 窗。`10:43:25` 出现 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 诊断，连接短暂断开后重连并再次自动获授（根因未查清，保持 `UNVERIFIED`）。
- **r5 任务投影缺口（同一只读报告）**：远端 `codex-cli 0.172.0`、GUI `ChatGPT`（`com.openai.codex`）`26.1218.51550` build `48034`；真实非交互 Codex 会话成功退出（exit 0，约 `15.122s`），但 OpenUU `tasks=0 / events=0 / streams=0 / source_health=0 / notifications=0 / pending_outbox=0`；`state_5.sqlite` 32 threads、最近活跃 24h/1h/10min 为 `4/4/2`、无实时任务状态列；JSONL 可恢复 `task_started/task_complete/turn_aborted`；远端无可用 app-server listener、未发现 OpenUU/Codex hooks 配置。这是 r6 新增只读 Codex JSONL collector、Snapshot/Delta FFI 与 Swift 投影/通知/revoked 逻辑的原因。
- **旧 Host 人工批准现场（历史）**：2026-12-24 本机 r5 通过原生远控连接远端 Mac（Iroh 直连），远端旧 r4 Host 20 秒超时后由用户手动批准，设备卡变绿色“Coding 监控中”、面板“Host 已批准订阅…”，原远控保持在线；证据 `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` 与两张 `2026-12-24-r5-coding-*.png`。
- **不覆盖**：以上均不含 r6/r7/r8/r9/r10/r11 双机端到端、受控 WAN/切网、带标签中继计量、真实 13 来源任务投影进入面板、真实剪贴板/文件回归或完整视觉/辅助功能；因此 `E2E01–E2E05`、`COST01–COST05` 全部继续保持 `UNVERIFIED` / `BLOCKED`。r6 本机真实 Codex JSONL 只读采样（23 tasks：22 completed / 1 running，`source_healthy=true`，`1.863s`，JSON 12813 bytes）单独记录，不等同 E2E/COST 通过。
