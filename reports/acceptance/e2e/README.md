# E2EQA / COST · 双机端到端与流量计量验收

- 任务：`E2EQA`（依赖 `STATUSQA`、`COMPATQA`、`ALL`、`CHANNEL`、`DIRECTONLY`、`SYNC`、`ENV`；覆盖 E2E01–E2E05、COST01–COST05）
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 候选标识：**r8 为当前候选**，功能提交 `67f94d298cc085f96f30f5e58c82a69c5fa59ba9` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，并创建私有预发布 Release `agent-monitor-r8`（tag `agent-monitor-r8`，`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r8`，目标分支 `feat/agent-monitor-v0.6`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`）。版本 `0.12.5` / build `1208`，本机 arm64 ad-hoc App/DMG/ZIP；GitHub assets 已验证 `uploaded`：DMG size `20686993` / digest `sha256:a1399abe15e7206f59f63fb51a2fe76031edef6fc042d9f36133a9f0b2e96ca8`、ZIP size `18073430` / digest `sha256:c0a14473c41f5cdf89b6300ed11f7a3ae048175648752a5d3220d0cb91883d9d`、`SHA256SUMS.r8` size `222`。此前 r7 六份文档同步提交 `3fdf81ca018a52257cc4254d23065dfd1c3154ee` 亦已一并推送；本批 r8 文档同步随收口提交推送。r7 功能提交 `6ac58d3a86d03bb7674ba2b11a932e3a702517eb`、私有预发布 Release `agent-monitor-r7`、r6 提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09` 与 Release `agent-monitor-r6` 保留为历史证据。
- 环境：macOS 27.3 (26C62) arm64，Rust 1.96.0；r8 arm64 App 已通过 CLT SDK 26.5 构建、安装、启动冒烟（`Build complete! (50.17秒)`；`build/OpenUU.app` 与 `/Applications/OpenUU.app` 二进制 SHA-256 均为 `74ecbfd50f199b9b0ba9b72adc06d54ba1e9f8fcd986cbdf884b7ee1de0fc1e0`；r8 DMG 20M SHA-256 `a1399abe15e7206f59f63fb51a2fe76031edef6fc042d9f36133a9f0b2e96ca8` VALID，ZIP 17M SHA-256 `c0a14473c41f5cdf89b6300ed11f7a3ae048175648752a5d3220d0cb91883d9d`，`unzip -t` 无错）。用户远端只读报告提供 r5 自动授权链路 PASS（首连约 0.524s、重连约 0.059s）与任务投影缺口（`tasks=0` 等，且 `10:43:25` 出现未定位 `EXC_BREAKPOINT`）；旧 r4 Host 人工批准现场为历史。r6 安装后本机旧进程未退出已定位为“远端有任务、本地面板为空”的直接原因；仍缺两端 r8 隔离双机、受控 WAN/切网、真实中继计量、完整 Xcode/universal、真实四来源与原远控/剪贴板/文件回归环境。
- 验收结论：**E2E01–E2E05 与 COST01–COST05 全部 `UNVERIFIED` / `BLOCKED`；尚无完整真实双机 E2E、真实中继计量或原功能回归通过记录，`MAC1` 仍未通过。** r8 本地 Entry 19 组、Approval 7 组、collector 10 项、metadata 5 项、r8 Cargo 27/31/24、UI harness 12 状态、arm64 构建/安装/启动冒烟/打包及 Hook CLI 合成输入 `exit=0/stdout=0/stderr=0` 已执行；r6/r7 本地闭环与旧进程诊断保留为历史。上述证据均不包含两端 r8 真实打开/关闭各 Agent 后本地面板实时变化、真实双机 Coding 自动授权、真实 Codex `PermissionRequest` Hook 完整远程审批、真实任务投影、受控四来源或真实原功能回归，不能作为任何 E2E/COST 场景通过。
- 脱敏声明：全部离线夹具和日志为合成/脱敏数据；未读取真实宿主会话、剪贴板、凭据、私钥或用户内容。

## 1. 仅作非真实验收参考的离线证据

以下离线证据只能说明本机逻辑、策略/状态机或合成回放语义，**不能作为 E2E 或 COST 通过证据**；其他 Rust 回环/黄金/授权测试也不列为 E2E/COST 验收证据：

| 来源 | 覆盖范围 | 结果 | 日志 | 不能证明什么 |
| --- | --- | --- | --- | --- |
| r8 本机运行来源 / 审批 / 层级逻辑、Cargo 核心与 UI | 独立 Entry/Approval/collector/metadata 断言、r8 Cargo 定向、12 状态 UI harness、Hook CLI 合成输入与本地 arm64 构建/打包 | Entry 19 组、Approval 7 组、collector 10/0、metadata 5/0、`agent-monitor --lib` 27/0、`openuu-core --lib agent` 31/0（182 filtered）、`agent_channel_ffi` 24/0、UI 12 状态、CLI `exit=0/stdout=0/stderr=0`、build 50.17秒、DMG/ZIP 核验通过 | `reports/agent-monitor/tests/agent-monitor-r8.log`、`openuu-core-agent-lib-r8.log`、`agent_channel_ffi-r8.log`、其它 `*-r8.log`、`macos-app-launch.r8.log`、`macos-package-r8-verify.log` | 真实双机运行列表同步、真实 Coding 自动授权、真实 `PermissionRequest` Hook 远程审批、真实四来源、真实中继计量或原远控/剪贴板并存；仅可作为本地非真实验收参考 |
| `agent-monitor` / `agent-harness-tests` 中的 `FakeNetwork`（r4 历史） | 重复/乱序、缺口重建、重连对账、路径切换与策略暂停 | r4 历史：`agent-monitor 25 passed`；`agent-harness-tests 5 passed` | `reports/agent-monitor/tests/agent-monitor.log`、`agent-harness-tests.log` | 真实 OpenUU 选路、真实断网/切网、真实中继和真实双机 |
| `SendPolicy::FollowOpenuu/DirectOnly` 状态机 | 默认策略允许中继语义；仅中继/未知路径时暂停；直连恢复后 reconcile | 包含在上述 25+5 项及 `agent-slice-tests 2 passed` | 同上、`agent-slice-tests.log` | 发送时原子直连证明、`agent_business` 零中继计量、产品 `direct_only` 开关 |
| `agent-slice-tests` 合成首片 | Codex 回放 → 脱敏投影 → protobuf → `FakeNetwork` → SQLite observer → 通知去重 | `2 passed`（r4 历史基线） | `reports/agent-monitor/tests/agent-slice-tests.log` | 真实双机/四来源、真实系统通知、真实远控/剪贴板；r6 已接通 Codex JSONL collector→Snapshot/Delta FFI→Swift 投影/通知/revoked 本地闭环（本机采样、FFI 22、Swift 16、collector 9 通过），r7 通过 17 组 Swift、collector 9、5 状态 UI harness 与 21 条链路诊断，但切片与本地采样仍不能替代真实双机任务闭环 |

`DIRECTONLY` 产品开关当前为 `BLOCKED`：上游控制发送没有“只有确认直连才发送并报告实际路径”的原子原语；离线状态机不能替代该原语或计量。`follow_openuu` 仍是唯一启用策略。

## 2. E2E01–E2E05 逐项状态

权威场景定义见 `docs/ai/scenarios/e2e.md`。所有场景均要求同一候选、两台真实测试 Mac、受控账户/网络和脱敏证据。

| 场景 | 标题 | 状态 | 关键缺项 | 离线参考（非真实验收） |
| --- | --- | --- | --- | --- |
| E2E01 | 异地双 Mac 默认模式双来源与收起提醒 | `UNVERIFIED` | `mac_pair`/`wan`、真实 Codex + Orca 受控账户、真实打开/关闭 Agent 的实时列表、实际路径/延迟采样、通知与徽标录屏 | r8 本地运行来源识别与多来源/层级/UI 状态通过；未连接真实双机运行列表、真实 Codex+Orca 账户、路径/延迟或通知/徽标录屏 |
| E2E02 | 端到端监控与原远控/剪贴板并存 | `UNVERIFIED` | `mac_pair`、真实原远控/剪贴板基线、真实四开关矩阵、Coding 自动授权与性能采样 | r8 本地审批桥/UI harness 与 App 启动不代表真实远控/剪贴板并存；r5 旧 Host 人工批准仅为历史 |
| E2E03 | 端到端复制/远控操作后切网与路径变化 | `UNVERIFIED` | 可切网络 `wan`、路径观测、真实剪贴板文本/图片与远控输入、重连时间线 | r8 未验证真实双机/切网列表同步；`FakeNetwork` 仅模拟重复/乱序与重连对账，无真实切网/路径证据 |
| E2E04 | 撤销监控后原授权与功能关闭对照 | `UNVERIFIED` | `mac_pair`、`old_client`/固定上游对照、真实原授权/远控/剪贴板/文件与重启后验证 | 无真实双机撤销/重启证据；r8 App 已链接生产 FFI（`74ecbfd5…`）并含审批/授权导出符号，本地测试覆盖 `native_action` 授权与 fail-closed 语义；真实设备身份、两端 r8 远程安装/自动授权/真实任务投影仍 `UNVERIFIED` |
| E2E05 | 双机默认/严格模式切换与不可直连兜底 | `UNVERIFIED` | 真实直连与仅中继双网、带标签中继计量、原远控/剪贴板并行、`direct_only` 产品开关（当前 `BLOCKED`） | r8 本地构建/测试不改变策略与计量边界；`DirectOnly` 状态机只证明“路径未知/仅中继时不发送”的模拟语义，不证明真实路径隔离或零中继业务流量 |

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
3. 真实 Codex/Orca/Claude Code/Antigravity 受控账户、版本记录和可触发指定状态的无害任务。
4. 完整 Xcode/universal 归档、Orca/Claude/Antigravity 生产采集器与 Codex app-server 只读协议（含 waiting/failed 稳定来源）、两端 r8 **完全退出旧进程并重开**后的真实双机远程安装/打开关闭 Agent 实时列表同步/Coding 自动授权+真实任务投影、真实 Codex `PermissionRequest` Hook 完整远程审批、以及完整视觉/辅助功能/通知验收环境；r8 本地 arm64 App/DMG/ZIP、Entry 19/Approval 7/collector 10/metadata 5/Cargo 27/31/24/UI harness 12 状态与 CLI 合成输入冒烟已存在，r6/r7 本地闭环与旧进程诊断保留为历史，但连同 r5 远端自动授权现场与旧 Host 手动批准观察均不替代这些真实验收条件。
5. 若开放 `direct_only`，先补足发送时原子直连证明原语并经独立复核；在此之前维持 `BLOCKED`。

上述真实证据齐备前，本报告保持 `UNVERIFIED`，不将 FakeNetwork、direct-only 状态机或 slice 模拟结果标为 E2E/COST 验收通过。

残余约束：当前候选 `host_generation` 固定为 1（`AtomicU32::new(1)`），未实现持久化轮换；`AgentGrantStore` 仅单运行时缓存授权，同一配置目录多运行时共享的跨实例刷新未实现。上述离线撤销跨重连对账结果不代表真实代次轮换或多运行时一致性已通过。

## 5. r8 候选验证与边界（不计为 E2E/COST 通过）

- **发布状态**：r8 功能提交 `67f94d298cc085f96f30f5e58c82a69c5fa59ba9` 已推送至私有仓库 `https://github.com/gjxsc/OpenUU` 的 `feat/agent-monitor-v0.6`，并创建私有预发布 Release `agent-monitor-r8`（tag `agent-monitor-r8`，`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r8`，目标分支 `feat/agent-monitor-v0.6`；仓库 `isPrivate=true`，Release `isPrerelease=true`、`isDraft=false`）；GitHub assets 已验证 `uploaded`：DMG size `20686993` / digest `sha256:a1399abe15e7206f59f63fb51a2fe76031edef6fc042d9f36133a9f0b2e96ca8`、ZIP size `18073430` / digest `sha256:c0a14473c41f5cdf89b6300ed11f7a3ae048175648752a5d3220d0cb91883d9d`、`SHA256SUMS.r8` size `222`。版本 `0.12.5` / build `1208`，本机 arm64 ad-hoc 产物；本批 r8 文档同步随收口提交推送。r7/r6 的提交、Release 与现场证据保持为历史。
- **运行来源与层级**：r8 以 OpenUU 运行应用列表识别启动中的 Codex、Claude、Claude Magpie、Orca、Antigravity（真实 bundle 精确 ID/限定前缀，Claude 变体匹配收窄），`is_installed_only=true` 忽略；Host 以递增 token 防迟到旧列表覆盖，Observer 按 `sessionID→remoteDeviceID` 校验并忽略旧会话/不匹配设备，断线或换设备时清理来源与宿主映射。运行中无任务 Agent 仍显示、来源页只列运行中 Agent；“被控主机 → Agent → 任务”层级显示待处理黄点、进行中绿点、已结束红点，查看已结束任务消除红点、处理完待处理任务消除黄点。
- **审批与元数据**：审批帧 tag21 `ApprovalRequest` / tag22 `ApprovalDecision` / tag23 `ApprovalResult` / tag24 `ApprovalWithdraw`，独立 `native_action`（`approval.read`/`approval.decide`、方向与 TTL 校验）与 FFI/Swift 桥；Hook 输入上限 64 KiB，命令类不传命令文本/参数/URL/文件名/路径、仅传固定安全摘要，权限类仅固定摘要，其他工具仅校验后的工具名，文件修改类仅目标数量与固定说明，不写库/日志/面板历史。无有效授权、未显式单次确认、过期、冲突、重复或非 `applied` 回执全部 fail-closed，无决定时保留 Codex 原流程；批准 `native_action` 时安装保留第三方条目的托管 Hook，FFI 失败回滚本次新增。Codex 安全元数据只读查询并拒绝路径/URL/控制字符，仅在显式 `metadata.read` scope 进入投影（最小隐私例外见 `docs/ai/agent-monitor-boundary.md` §13）。
- **本地验证**：Entry 19 组、Approval 7 组、collector 10/0、metadata 5/0、UI harness 12 状态均通过，状态保持 620×680 且焦点模态断言通过；`--agent-approval-hook` 合成输入 `exit=0/stdout=0/stderr=0`（仅本机 CLI 冒烟，无归档日志路径）；arm64 App `Build complete! (50.17秒)`，安装版与 `build/OpenUU.app` binary SHA-256 均为 `74ecbfd50f199b9b0ba9b72adc06d54ba1e9f8fcd986cbdf884b7ee1de0fc1e0`，codesign 有效并含 7 个审批/授权导出符号，启动日志确认 `build=1208` / `runtime_started` / `approval_bridge_listening`；DMG 20M `a1399abe…` VALID、ZIP 17M `c0a14473…` `unzip -t` 无错，包内版本/签名/符号与安装版一致。r8 Cargo 原始日志已归档：`agent-monitor --lib` **27 passed / 0 failed**、`openuu-core --lib agent` **31 passed / 0 failed（182 filtered）**、`agent_channel_ffi` **24 passed / 0 failed**（含审批帧解码、审批桥单次使用/native grant 回环与 `native_action` 授权），见 `reports/agent-monitor/tests/agent-monitor-r8.log`、`openuu-core-agent-lib-r8.log`、`agent_channel_ffi-r8.log`；r6 22/21 仅作历史基线；Rust release staticlib 随 arm64 App 编译链接成功。
- **不计为 E2E/COST 通过的边界**：上述均为本机逻辑、离屏布局、合成输入、构建与打包证据，不含两端 r8 真实打开/关闭各 Agent 后本地面板与来源页实时变化、真实双机 Coding 模式自动授权、真实 Codex `PermissionRequest` Hook 完整远程审批、真实四来源任务投影进入面板、真实中继/带标签计量、真实 WAN/切网、旧端或原远控/剪贴板/文件/输入回归。`E2E01–E2E05` 与 `COST01–COST05` 全部继续保持 `UNVERIFIED` / `BLOCKED`。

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
- **不覆盖**：以上均不含 r6/r7/r8 双机端到端、受控 WAN/切网、带标签中继计量、真实四来源任务投影进入面板、真实剪贴板/文件回归或完整视觉/辅助功能；因此 `E2E01–E2E05`、`COST01–COST05` 全部继续保持 `UNVERIFIED` / `BLOCKED`。r6 本机真实 Codex JSONL 只读采样（23 tasks：22 completed / 1 running，`source_healthy=true`，`1.863s`，JSON 12813 bytes）单独记录，不等同 E2E/COST 通过。
