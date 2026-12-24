# Agent Monitor · 独立验收场景集

本目录是 [OpenUU 增量二开路线图](../../../../Agent-Monitor-OpenUU-v0.6-Roadmap.md) §6 的实现无关验收规格，对应任务图 `QA`。场景只描述前提、输入、步骤、可观察断言、失败条件和证据要求，不预设内部类型、函数名、日志文本或存储表结构。

## 1. 覆盖范围

| 文件 | 编号 | 数量 |
| --- | --- | ---: |
| [agent-status.md](./agent-status.md) | S01–S05、MON01–MON03 | 8 |
| [mac-entry-glass.md](./mac-entry-glass.md) | UI01–UI06、GLASS01–GLASS04 | 10 |
| [network-compat.md](./network-compat.md) | NET01–NET06 | 6 |
| [regression.md](./regression.md) | REG01–REG05 | 5 |
| [direct-only-cost.md](./direct-only-cost.md) | COST01–COST05 | 5 |
| [e2e.md](./e2e.md) | E2E01–E2E05 | 5 |
| [later-actions-windows-release.md](./later-actions-windows-release.md) | ACT01–ACT04、WIN01–WIN03、REL01–REL02 | 9 |
| 合计 |  | **48** |

`manifest.json` 给出机器可读的编号、分组、资源和是否为真实环境必需项；它与本目录文档一起变更。

## 2. 判定原则

1. **候选版本唯一。** 同一份验收报告只引用一个二开候选提交、一个构建标识和一组锁定依赖。固定基线为 OpenUU `v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`。
2. **实测与模拟分开。** 单元测试、回放、假网络和模拟时钟可以证明逻辑，但不得标成真实宿主、真实双机、真实毛玻璃、真实中继计量或官方旧端兼容通过。
3. **功能关闭是硬对照。** `UI01`、`NET01–NET06` 与 `REG01–REG05` 必须同时覆盖监控关闭和开启状态；关闭时对照固定上游，开启时也必须证明原功能未改变。
4. **默认允许中继。** `follow_openuu` 下 Agent 监控可跟随 OpenUU 经原中继传输，中继承载监控不是失败；不得为追求“纯直连”改变原远控、剪贴板、默认地址、升级或回退。
5. **严格直连口径限定于 Agent 业务。** `direct_only` 只允许在已认证且当前承载 Agent 帧的路径被证实为局域网或直连时发送监控数据。没有带标签计量时不得声称“Agent 中继业务转发为零”；信令、STUN、DNS、租约、探测和运维成本必须单列，不得宣称总成本为零。
6. **原功能优先。** 任一原远控、剪贴板、文件、身份、配对、设置、更新、Dock、菜单或权限回归都阻止该候选通过，即使新监控场景通过也不能抵消。
7. **未知不通过。** 无法确认的能力、路径、宿主版本、回调结果或资源缺失均记为未知或待实测，不能以推断、旧结果、模拟或“业务量小”代替。
8. **受控与脱敏。** 只使用专用测试账户、测试设备和虚构样本。不读取或提交真实会话正文、提示词、回复、命令、路径、剪贴板内容、凭据、私钥或签名材料；证据只保留安全别名、计数、枚举和时间戳。

## 3. 状态词汇

| 状态 | 使用条件 |
| --- | --- |
| `PASS` | 在声明环境对候选版本执行全部步骤，所有可观察断言成立，证据完整且已脱敏 |
| `FAIL` | 执行后任一断言失败、出现原功能回归、越权、数据泄露、误执行或不可读 |
| `UNVERIFIED` | 缺少指定资源、真实宿主、设备或授权，尚不能得出验收结论 |
| `BLOCKED` | 环境存在可定位障碍，已保留错误、命令和已完成的独立检查；障碍解除后必须重跑 |
| `NOT_APPLICABLE` | 仅用于明确可选的后续项，且团队决定本次不启用该能力（例如独立发布渠道）；不得用于核心 M1 场景 |

`SIMULATION_ONLY` 不是最终验收状态，只可写在逻辑验证小节；对应真实环境场景仍保持 `UNVERIFIED`，直至取得所需实测证据。

## 4. 资源代码

| 代码 | 含义 |
| --- | --- |
| `mac_build` | 隔离 macOS 14+ 构建环境，含 Rust、Swift、系统 SDK、锁定依赖；真实界面还需可用 GUI 会话 |
| `mac_pair` | 两台已授权 macOS 14+ 测试机与专用账户 |
| `mac_sign` | Apple 开发者签名与公证条件，或明确不具备的只读核对结果 |
| `old_client` | 未修改的官方 OpenUU v0.12.5 客户端或固定提交构建 |
| `wan` | 可切换局域网、公网直达、中继与切网的双机测试网络，可对中继流量分类计量 |
| `codex/orca/claude/agy` | 各自隔离的受控测试账户、宿主版本与可控会话 |
| `action_lab` | 允许对隔离会话执行无害原生动作并核对宿主回调的环境 |
| `win_build/win_pair/wsl` | 隔离 Windows 11 x64 构建环境、测试机与授权 WSL 发行版 |
| `release_channel` | 仅独立发布时需要的签名、更新清单与回滚位置 |

场景内“缺资源状态”若未特别说明，均为 `UNVERIFIED`，并记录缺失资源代码；不得因缺资源把场景改成通过。

## 5. 统一证据信封

每个实际运行生成一个脱敏 JSON 对象，可汇总为数组；文件置于任务指定 `reports/` 下。示例：

```json
{
  "case_id": "S04",
  "candidate": {
    "base_commit": "7826422d14865a272b969886cd465189e5b8aa1e",
    "secondary_commit": "<full sha>",
    "version": "<candidate version>",
    "build_id": "<build identifier>"
  },
  "environment": {
    "kind": "real_pair | real_host | simulator | upstream_control",
    "hosts": ["macOS <version>/<arch>", "..."],
    "resources_used": ["mac_pair", "codex"],
    "resources_missing": []
  },
  "execution": {
    "started_at_utc": "<RFC3339>",
    "finished_at_utc": "<RFC3339>",
    "clock_note": "UTC wall clock; monotonic offsets where applicable",
    "commands": ["<redacted reproducible command>"],
    "fixture_ids": ["<fictional fixture>"]
  },
  "status": "PASS | FAIL | UNVERIFIED | BLOCKED | NOT_APPLICABLE",
  "observed": {
    "events": [],
    "counts": {},
    "latencies_ms": {"event_to_store": [], "event_to_notification": []},
    "path_and_bytes": {
      "agent_direct": null,
      "agent_relay": null,
      "original_remote_relay": null,
      "coordination_stun_dns_lease_ops": null
    }
  },
  "assertions": [
    {"id": "A1", "expected": "<observable>", "actual": "<observable>", "result": "PASS"}
  ],
  "artifacts": [
    {"kind": "screenshot | trace | capture | log | metrics", "path": "<path>", "sha256": "<digest>"}
  ],
  "privacy_review": {
    "no_agent_body": true,
    "no_clipboard_body": true,
    "no_secret_or_private_key": true,
    "notes": "<redaction performed>"
  },
  "failures": [],
  "missing_resources": [],
  "next_check": "<needed rerun or independent work>"
}
```

不适用字段填 `null`，不要用 `0` 冒充未计量。延迟记录原始样本并同时报告样本数 `N`、缺失数、P50、最近秩 P95、最大值和超预算数；不得把轮询发现延迟、通知展示延迟混成“事件处理延迟”。字节数注明计数器位置、采样窗口、方向、标签规则与误差。

## 6. 每项证据最低要求

- **监控场景：** 虚构输入、候选版本、期望序列、实际序列、去重计数、终态证据、延迟样本和脱敏产物。
- **界面与毛玻璃：** 亮/暗与复杂背景的可复现桌面、截图、材质/透明度设置、对比度测量或人工复核记录、键盘焦点路径和 VoiceOver 输出摘要。
- **原功能回归：** 固定上游对照结果、同候选监控关闭/开启结果、原始命令或手工步骤、通过计数、基线既有失败单列。
- **网络与成本：** 实际路径证据、能力开关、计数器读数、Agent 与非 Agent 流量分账、协调/STUN/租约/运维单列，以及路径切换时间线。
- **后续动作：** 宿主/启动模式/动作支持矩阵、范围与期限、幂等键、回调原文摘要（脱敏）、是否送达/执行、未知与重启行为。
- **平台与发布：** 构建版本、签名证书类别但不含私钥、安装/升级/回滚、官方并存、撤销不复活、权限拒绝和产物敏感值扫描。

## 7. 覆盖审计规则

完成 `QA` 时以下条件必须同时成立：

1. 48 个编号均有独立条目，字段包含前提、输入、步骤、断言、失败条件、资源及缺资源状态。
2. 所有监控条目将 Agent 断言与 OpenUU 原功能断言分栏。
3. `COST*` 均同时记录 Agent 业务中继字节与信令/探测/租约/运维成本。
4. `GLASS*` 均覆盖真实系统材质、亮暗复杂度、辅助功能、键盘、VoiceOver、多屏/Spaces 与锁屏。
5. `NET06`、`UI01`、`REG04` 和 `E2E04` 均明确固定上游/官方旧端对照与监控关闭行为。
6. `ACT*`、`WIN*`、`REL*` 未被提升为 M1 阻断项；未启用能力必须显示未知、隐藏或关闭，不能伪造通过。

维护时先改路线图和任务图来源，再同步对应场景与 `manifest.json`；不得为了让候选通过而降低断言。
