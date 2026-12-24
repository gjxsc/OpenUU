# E2EQA / COST · 双机端到端与流量计量验收

- 任务：`E2EQA`（依赖 `STATUSQA`、`COMPATQA`、`ALL`、`CHANNEL`、`DIRECTONLY`、`SYNC`、`ENV`；覆盖 E2E01–E2E05、COST01–COST05）
- 固定基线：OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 候选提交：r6 功能提交 `38083fcc0fea0c617a0dca98e6cea8773305fa09`（分支 `feat/agent-monitor-v0.6`，已推送至私有仓库 `https://github.com/gjxsc/OpenUU`），并已创建私有预发布 Release `agent-monitor-r6`（`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r6`，含 r6 DMG、ZIP、`SHA256SUMS.r6`）；最新 **r6** 本地 ad-hoc arm64 App 与 DMG/ZIP 已构建、安装（0.12.5 / build 1206），无正式签名分发候选包；本次六份文档同步改动将在后续收口提交中推送
- 环境：macOS 27.3 (26C62) arm64，Rust 1.96.0；r6 arm64 App 已通过 CLT SDK 26.5 干净全量构建并安装（`Build complete! (75.22秒)`；`build/OpenUU.app` 与 `/Applications/OpenUU.app` 二进制 SHA-256 均为 `1bd681aef847532017a7b425cb8ed8346cefe58c35dafca9016de6c75bbc0719`；r6 DMG 19M SHA-256 `df8c26c0c9adc62021f4f2cd22f9b9f50778601bfed3f657ea225d9949e474c1`，ZIP 17M SHA-256 `b4a5ee9c2b38faf87e9ed9a75ce92505c43f671d0f1ff1a21f1f6faedeaccf0b`）。用户远端只读报告提供 r5 自动授权链路 PASS（首连约 0.524s、重连约 0.059s）与任务投影缺口（`tasks=0` 等，且 `10:43:25` 出现未定位 `EXC_BREAKPOINT`）；旧 r4 Host 人工批准现场为历史。仍缺两端 r6 隔离双机、受控 WAN/切网、真实中继计量、完整 Xcode/universal、受控四来源与原远控/剪贴板/文件回归环境
- 验收结论：**E2E01–E2E05 与 COST01–COST05 全部 `UNVERIFIED` / `BLOCKED`；尚无完整真实双机 E2E、真实中继计量或原功能回归通过记录。** r5 远端自动授权现场不包含真实任务投影（`tasks=0`）或完整双机 E2E；r6 已实现只读 Codex JSONL collector、Snapshot/Delta FFI 与 Swift 投影/通知/revoked 本地闭环（本机只读采样 23 tasks、healthy，独立测试通过），但 r6 双机端到端未实测，不能作为 E2E01–E2E05 任何完整场景通过。
- 脱敏声明：全部离线夹具和日志为合成/脱敏数据；未读取真实宿主会话、剪贴板、凭据、私钥或用户内容。

## 1. 仅作非真实验收参考的离线证据

以下三类离线证据只能说明策略/状态机/合成回放语义，**不能作为 E2E 或 COST 通过证据**；其他 Rust 回环/黄金/授权测试也不列为 E2E/COST 验收证据：

| 来源 | 覆盖范围 | 结果 | 日志 | 不能证明什么 |
| --- | --- | --- | --- | --- |
| `agent-monitor` / `agent-harness-tests` 中的 `FakeNetwork` | 重复/乱序、缺口重建、重连对账、路径切换与策略暂停 | `agent-monitor 25 passed`；`agent-harness-tests 5 passed` | `reports/agent-monitor/tests/agent-monitor.log`、`agent-harness-tests.log` | 真实 OpenUU 选路、真实断网/切网、真实中继和真实双机 |
| `SendPolicy::FollowOpenuu/DirectOnly` 状态机 | 默认策略允许中继语义；仅中继/未知路径时暂停；直连恢复后 reconcile | 包含在上述 25+5 项及 `agent-slice-tests 2 passed` | 同上、`agent-slice-tests.log` | 发送时原子直连证明、`agent_business` 零中继计量、产品 `direct_only` 开关 |
| `agent-slice-tests` 合成首片 | Codex 回放 → 脱敏投影 → protobuf → `FakeNetwork` → SQLite observer → 通知去重 | `2 passed`（r4 历史基线） | `reports/agent-monitor/tests/agent-slice-tests.log` | 真实双机/四来源、真实系统通知、真实远控/剪贴板；r6 已接通 Codex JSONL collector→Snapshot/Delta FFI→Swift 投影/通知/revoked 本地闭环（本机采样、FFI 22、Swift 16、collector 9 通过），但切片与本地采样仍不能替代真实双机任务闭环 |

`DIRECTONLY` 产品开关当前为 `BLOCKED`：上游控制发送没有“只有确认直连才发送并报告实际路径”的原子原语；离线状态机不能替代该原语或计量。`follow_openuu` 仍是唯一启用策略。

## 2. E2E01–E2E05 逐项状态

权威场景定义见 `docs/ai/scenarios/e2e.md`。所有场景均要求同一候选、两台真实测试 Mac、受控账户/网络和脱敏证据。

| 场景 | 标题 | 状态 | 关键缺项 | 离线参考（非真实验收） |
| --- | --- | --- | --- | --- |
| E2E01 | 异地双 Mac 默认模式双来源与收起提醒 | `UNVERIFIED` | `mac_pair`/`wan`、真实 Codex + Orca 受控账户、实际路径/延迟采样、通知与徽标录屏 | `agent-slice-tests` 仅以合成 Codex 回放/去重/脱敏作非真实参考 |
| E2E02 | 端到端监控与原远控/剪贴板并存 | `UNVERIFIED` | `mac_pair`、真实原远控/剪贴板基线、真实四开关矩阵、性能采样 | `agent-slice-tests` 的假原远控槽位仅验证模拟隔离，不能代表真实远控/剪贴板 |
| E2E03 | 端到端复制/远控操作后切网与路径变化 | `UNVERIFIED` | 可切网络 `wan`、路径观测、真实剪贴板文本/图片与远控输入、重连时间线 | `FakeNetwork` 仅模拟重复/乱序与重连对账，无真实切网/路径证据 |
| E2E04 | 撤销监控后原授权与功能关闭对照 | `UNVERIFIED` | `mac_pair`、`old_client`/固定上游对照、真实原授权/远控/剪贴板/文件与重启后验证 | 无真实双机撤销/重启证据；离线撤销跨重连对账已 `PASS`（任意一端本地持久化 revoked 在 accepted `HelloAck` 后自动重放 `SubscriptionRevoke`，Host 由 active rev1 对账为 revoked rev2 并断开；核心通道/FFI 授权接线在本机回环与 SQLite 持久化测试中 `PASS`）；r6 App 已链接生产 FFI（`1bd681ae…`）并含三个 Agent 导出符号，Swift 对订阅 `-6` 且存在已撤销 observer grant 进入不可重试 `revoked` 态；但真实设备身份、r6 双机远程安装/自动授权+真实任务投影仍 `UNVERIFIED` |
| E2E05 | 双机默认/严格模式切换与不可直连兜底 | `UNVERIFIED` | 真实直连与仅中继双网、带标签中继计量、原远控/剪贴板并行、`direct_only` 产品开关（当前 `BLOCKED`） | `DirectOnly` 状态机只证明“路径未知/仅中继时不发送”的模拟语义，不证明真实路径隔离或零中继业务流量 |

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
4. 完整 Xcode/universal 归档、Orca/Claude/Antigravity 生产采集器与 Codex app-server 只读协议（含 waiting/failed 稳定来源）、两端 r6 真实双机远程安装/自动授权+真实任务投影、以及完整视觉/辅助功能/通知验收环境；r6 本地 arm64 App/DMG/ZIP 与 Codex JSONL→Snapshot/Delta FFI→Swift 本地闭环已存在（本机采样 PASS），但连同 r5 远端自动授权现场与旧 Host 手动批准观察均不替代这些真实验收条件。
5. 若开放 `direct_only`，先补足发送时原子直连证明原语并经独立复核；在此之前维持 `BLOCKED`。

上述真实证据齐备前，本报告保持 `UNVERIFIED`，不将 FakeNetwork、direct-only 状态机或 slice 模拟结果标为 E2E/COST 验收通过。

残余约束：当前候选 `host_generation` 固定为 1（`AtomicU32::new(1)`），未实现持久化轮换；`AgentGrantStore` 仅单运行时缓存授权，同一配置目录多运行时共享的跨实例刷新未实现。上述离线撤销跨重连对账结果不代表真实代次轮换或多运行时一致性已通过。

## 5. r5 远端只读现场与旧 Host 观察（历史，不计为 E2E/COST 通过）

- **r5 远端自动授权链路（用户只读报告）**：远端 arm64 macOS 27.0（26A428）r5；DMG SHA 匹配 `cc8a…9119`、binary `337d…f195c`、`codesign --verify --deep --strict` 通过、`_openuu_agent_approve_coding_grant` 可见。首连 `10:39:43.077` `agent_monitor/connect` → `10:39:43.601` 写入 active grant（约 `0.524s`）；断线重连 `10:50:32.058` → `10:50:32.117` 自动更新 revision=3/active（约 `0.059s`）；未人工批准、无待审批/超时/失败；grant 为 `status_projection / host_to_observer / active`，scope 含 `status.read`、`codex`；远端 UI“本机被控：已开启”、Agent Monitor connected，并发远控 0 台/0 窗。`10:43:25` 出现 `bug_type=309 / EXC_BREAKPOINT / SIGTRAP` 诊断，连接短暂断开后重连并再次自动获授（根因未查清，保持 `UNVERIFIED`）。
- **r5 任务投影缺口（同一只读报告）**：远端 `codex-cli 0.172.0`、GUI `ChatGPT`（`com.openai.codex`）`26.1218.51550` build `48034`；真实非交互 Codex 会话成功退出（exit 0，约 `15.122s`），但 OpenUU `tasks=0 / events=0 / streams=0 / source_health=0 / notifications=0 / pending_outbox=0`；`state_5.sqlite` 32 threads、最近活跃 24h/1h/10min 为 `4/4/2`、无实时任务状态列；JSONL 可恢复 `task_started/task_complete/turn_aborted`；远端无可用 app-server listener、未发现 OpenUU/Codex hooks 配置。这是 r6 新增只读 Codex JSONL collector、Snapshot/Delta FFI 与 Swift 投影/通知/revoked 逻辑的原因。
- **旧 Host 人工批准现场（历史）**：2026-12-24 本机 r5 通过原生远控连接远端 Mac（Iroh 直连），远端旧 r4 Host 20 秒超时后由用户手动批准，设备卡变绿色“Coding 监控中”、面板“Host 已批准订阅…”，原远控保持在线；证据 `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` 与两张 `2026-12-24-r5-coding-*.png`。
- **不覆盖**：以上均不含 r6 双机端到端、受控 WAN/切网、带标签中继计量、真实四来源任务投影进入面板、真实剪贴板/文件回归或完整视觉/辅助功能；因此 `E2E01–E2E05`、`COST01–COST05` 全部继续保持 `UNVERIFIED` / `BLOCKED`。r6 本机真实 Codex JSONL 只读采样（23 tasks：22 completed / 1 running，`source_healthy=true`，`1.863s`，JSON 12813 bytes）单独记录，不等同 E2E/COST 通过。
