# Agent Monitor · 多 Coding Agent 元数据采集方案（r11 调研与实施）

- 日期：2026-12-24（UTC）
- 状态：**用户五项已确认；r11 已全量实施并发布（2026-12-24），见 §9、§11**
- 范围：ZCode、MiniMax Code、Kimi Code、Cursor、DSH（DeepSeek Harness）、WorkBuddy、CodeBuddy、TRAE、T3 Code
- 方法：本机只读检查（仅目录/文件名/SQLite schema/字段名/枚举/计数）+ 官方仓库与文档静态核查。未读取、保存或输出任何提示词、会话正文、工具参数/输出、凭证或完整个人路径。

## 0. 一句话结论

九款工具没有统一的实时接口，但都能拆成三层获取：

1. **项目名/会话名**：优先读各工具自己的本地元数据（SQLite/JSON 的固定白名单列），不读正文；能拿到显式项目名/会话标题就显示，只有 `cwd` 时用项目根目录名或路径 basename。
2. **实时任务状态**：优先官方 Hooks/事件流；没有 Hook 的工具用只读 SQLite 状态列 + 活动时间 + 新鲜度校正；绝不由静默推断完成/失败。
3. **等待审批/等待输入**：只有部分工具能可靠给出（Kimi Code、DSH、CodeBuddy、TRAE、MiniMax 的 hook/事件；Cursor 无审批事件；ZCode 有 `PermissionRequest`）；拿不到就如实显示运行中/未知，不伪造 `waiting`。

建议在 OpenUU 内新增**多源采集框架 + 每工具独立只读 Adapter + 统一安全投影**，保留现有 Codex 采集器作为第一个 Adapter，按证据成熟度分三波接入。

## 1. 九工具调研总表

| 工具 | 本机/身份证据 | 项目名来源 | 会话名来源 | 任务状态来源 | 推荐采集面 | 置信度 |
|---|---|---|---|---|---|---|
| **ZCode** | `/Applications/ZCode.app`，bundle `dev.zcode.app`，4.2.1（build 4.2.1.11467） | `v2/db.sqlite.session.directory`；`v2/tasks-index.sqlite.projects/project_roots` | `session.title`、`tasks.cli_title` | Hooks 7 事件 + `cli/log/zcode-*.jsonl` 结构化事件；`tasks-index.task_status` 仅历史终态 | SQLite 元数据 + Hooks + 白名单日志降级 | 本机 schema 高；实时映射中高；跨版本中 |
| **MiniMax Code** | `/Applications/MiniMax Code.app`，`com.minimax.agent.cn`，3.1.27 | `local_runtime_projects.display_name` / `workspace_dir` basename | `local_runtime_sessions.title` | `local_runtime_sessions.status`、`terminal_outcome`、turn/queue/后台任务表；审批仅在内存，需事件补充 | SQLite 只读元数据 + Hooks/运行时事件 | 本机 schema 高；实时状态中（公开源码 0.8.5 与本机 3.1.27 有跨度） |
| **Kimi Code** | 本机未安装；官方 `MoonshotAI/kimi-code` | `session_index.jsonl.workDir/projectRoot`；`state.json.cwd` | `state.json.title`（兼容 `customTitle/isCustomTitle`） | Hooks：`TurnStarted`、`PermissionRequest`、`Stop`、`StopFailure`、`Interrupt`、`TaskStarted` 等；`state.lastTurnReason` 仅历史 | 显式启用的只读 Hooks 为主，`session_index.jsonl` + `state.json` 为辅 | 官方源码高；本机无证据 |
| **Cursor** | 本机实际路径 `/Applications/Grok Build.app`（Info.plist 名为 Cursor，3.35.19，`com.todesktop.230313mzl4w4u92`）；`~/.cursor`、`~/.grok` | Hooks `workspace_roots[]`；`composerHeaders.workspaceId`；`molten/sidebar-state.json`（未文档化） | `conversation-search.db.conversations.title`（hook 不带标题） | Hooks：`beforeSubmitPrompt`、`stop.status`、`sessionEnd.reason`；**无审批/等待输入事件** | 官方 Hooks + SQLite 白名单补全 | Hook schema 高；本地 SQLite 中；等待态无 |
| **DSH（DeepSeek Harness）** | 本机未安装；`deepseek-ai/deepseek-harness`，MIT，developer preview | Session header/`cwd`；投影缓存 `record.identity.cwd` | `sessionId`；缓存可能含 `titleInput` 提示词，默认不采 | 原生事件 `agent/status`、`agent/paused/resumed`、`approval/request`、`user-questions/request`、`turn/end`；Gateway RPC `session/state` 的 `pendingInput` | 首选 metadata-only 插件；次选认证 Gateway RPC；最后投影缓存冷读 | 官方源码高；本机无证据 |
| **WorkBuddy** | `/Applications/WorkBuddy.app`，`com.tencent.workbuddy.mac`，5.13.2 | `sessions.cwd`、`project_id` → `projects/workspaces/spaces` | `sessions.custom_title`（显式）优先，其次 `title` | `sessions.status`（`active/completed/...`）+ `last_activity_at` 新鲜度；实测 `active` 可遗留 19.5 天 | SQLite 只读元数据轮询 | 本机 schema 高；状态语义中（陈旧 active 必须 TTL 校正）；Hooks 未验证 |
| **CodeBuddy** | CLI；本机 `~/.codebuddy` 仅 skills/plugins，未见 sessions/projects（未安装/未使用） | 待真实 CLI 安装验证；`projects/` JSONL 元数据 | 待验证；`history.jsonl`/会话元数据 | OpenUU 自启会话可用 headless `stream-json`；用户会话用 Beta Hooks（v1.16+）：`UserPromptSubmit`、`PermissionRequest`、`Stop`、`StopFailure`、`SessionEnd` | OpenUU 自启走 stream-json；已有会话走 opt-in Hook + 严格 JSONL 元数据 | 官方文档中高（Hooks 为 Beta）；本机无证据 |
| **TRAE** | 本机残留 `~/.trae-cn`（IDE 1.0.33 元数据）、`~/Library/Application Support/Trae`，无应用本体 | Hooks `workspace_roots[]` / `cwd`；主库 `ModularData/ai-agent/database.db` 非明文 SQLite 不可直读 | Hook 无标题；`state.vscdb` 的 chat 键不能可靠提供会话列表 | Hooks：`SessionStart`、`UserPromptSubmit`、`Stop`、`Notification(permission_prompt/ask_user_question/document_review/browser_interaction/idle_prompt)`；无 `SessionEnd`/失败事件 | 官方只读 Hooks；不要扫描 `work/` | Hook schema 高；本机未运行验证；SOLO/TraeWork 未验证 |
| **T3 Code** | 本机未安装；`pingdotgg/t3code`，MIT，`t3.codes` | MCP `projectId` / `projection_projects.title/workspace_root` | `thread.title` | `thread.status`（idle/preparing/queued/starting/running/waiting/completed/interrupted/failed/cancelled/rolled_back）+ `waitingForInput` + `pendingRuntimeRequest.kind` | 只读 MCP（`/mcp`，Read only OAuth）优先，`t3 thread list --json` 次之，SQLite 仅降级 | 官方 schema 高；本机无证据；直接读库中（需版本门禁） |

## 2. 分工具关键细节

### 2.1 ZCode

- 数据：`~/.zcode/v2/db.sqlite`（`session` 351 行：`id/project_id/parent_id/directory/title/time_created/time_updated/time_archived/task_type/last_outcome`）；`~/.zcode/v2/tasks-index.sqlite`（`tasks`、`projects`、`project_roots`，`task_status` 仅 `completed/interrupted/error` 历史值）；`~/.zcode/cli/log/zcode-*.jsonl`（结构化事件 `turn.started/completed/failed`、`session.resumed`、`tool.permission.resolved`、`background_task.tracking.*` 等）。
- 实时：Hooks 事件 `SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PermissionRequest`、`PostToolUse`、`PostToolUseFailure`、`Stop`（无 `StopFailure`，失败/中断终态用日志或 DB `last_outcome` 补偿）。日志只按事件名+白名单字段读取，禁止读取自由文本与 tool context。
- 映射：`UserPromptSubmit` → `running`；`PermissionRequest` → `waiting_approval`；`Stop` → `completed`（需结合日志终态）；`turn.completed/failed` → 对应终态；`interrupted` → `cancelled`/`stopped_unconfirmed`；`task_status` 只用于历史/终态，不当作实时运行态。
- 坑：子会话 `subagent_child` 不能当独立顶层会话；`session_runtime_presence` 只有 1 行，不可作存活依据；V4 `conversation/<sessionId>` 是内部 stdio 协议，不依赖。

### 2.2 MiniMax Code

- 数据：`~/.minimax/v2/sqlite/runtime-state.sqlite`（约 291 MB，WAL）。白名单：`local_runtime_sessions`（`session_id/project_id/parent_session_id/agent_name/runtime/status/title/created_at_ms/updated_at_ms/archived/session_kind/session_type/visibility/workspace_dir/project_workspace_dir`，禁止 `record_json/error_message/extra_data_json`）、`local_runtime_projects`、`local_runtime_session_agent_state.terminal_outcome`、`local_runtime_turn_ingress`（状态/时间，禁止 `input_json`）、`local_runtime_queue_items`（禁止 `data_json`）、后台任务身份/类别/状态/时间列、`questionnaire_requests` 状态/时间列（禁止 `request_json/reply_payload`）。
- 状态规则（公开源码 `status.service.ts`）：会话状态 `idle | started | error | aborted | interrupted`；后台任务 `queued | running | stopping | succeeded | failed | canceled | lost`；`started` 或存在运行中后台工作 → `running`；待审批 → `waiting_approval`；待回答 → `waiting_answer`（异步问题只记待办，不必然阻塞）。**Pending permission 只在内存 approval service，未持久化**，DB 不能单独判断等待审批，必须配合 Hook/全局事件（`permission.ask/resolved`、`questionnaire.ask/dismiss/superseded`、`session.start/finish/error/abort`、`session.title_updated`）。
- 坑：`accepted` turn/`queued` 队列可能陈旧，需超时校正；`questionnaire_requests` 中 pending 可能已过期；日志 `runtime-*.log` 是 pino 纯文本且可能含正文，只作最后降级；TUI OSC 7501 不覆盖桌面端。

### 2.3 Kimi Code

- 数据：`$KIMI_CODE_HOME`（默认 `~/.kimi-code`）；`session_index.jsonl`（`sessionId/sessionDir/workDir` 可选 `projectRoot/clientKind/visibility[]`，删除为 `{sessionId, deleted:true}` tombstone，无标题/状态/时间）；会话目录 `state.json`（白名单 `id/version/title/titleKind/createdAt/updatedAt/archived/archivedAt/cwd/clientKind/visibility/lastTurnReason`；禁止 `lastPrompt/agents/snapshot/custom`）；派生 `database/session-index-v5.sqlite.session_summary`（可重建索引，可能降级；禁止 `last_prompt/extra`）。旧版 kimi-cli 目录为 `~/.kimi`。
- 实时 Hooks（`~/.kimi-code/config.toml` 的 `[[hooks]]`，`event/matcher/command/timeout`）：`SessionStart`、`SessionEnd`、`SessionHeartbeat`（每 60 秒）、`UserPromptSubmit`、`UserPromptQueued`、`TurnStarted`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure`、`PermissionRequest`、`PermissionResult`、`Stop`、`StopFailure`、`Interrupt`、`TaskStarted`、`SubagentStart/Stop`、`PreCompact/PostCompact`、`Notification`。
- 映射：`TurnStarted/UserPromptSubmit` → `running`；`PermissionRequest` → `waiting_approval`；`PermissionResult(approved)` → `running`；`TaskStarted(kind=question)` → 仅 **task 级** `waiting_input`；`Stop` → `completed`；`StopFailure` → `failed`；`Interrupt` → `interrupted`；`SessionEnd(exit)` → exited；`SessionEnd(archive)` → archived；`SessionHeartbeat` → alive/last activity。
- 隐私：Hook payload 无统一原始时间戳，统一记 `observed_at`；`Stop` 含 `response_text/transcript_path`、`StopFailure` 含错误文本、prompt 事件含正文，全部丢弃；只留事件名、身份、安全枚举与计数。

### 2.4 Cursor

- 本机发现：`/Applications/Grok Build.app` 的 Info.plist 仍是 `Cursor`（3.35.19，Anysphere Team `VDXQ22DGB9`，bundle `com.todesktop.230313mzl4w4u92`）；同时存在 `~/.cursor` 与 `~/.grok`。`https://cursor.com/docs/agent/hooks` 当前重定向到 `https://docs.grok.com/build/agents-window/hooks`。发现逻辑必须同时匹配 app 目录名、bundle ID、可执行名与两套用户目录，不能硬编码 `/Applications/Cursor.app`。
- 两套 hook surface：Agents Window 用 `.cursor/hooks.json` + camelCase 事件；Terminal UI 用 `.grok/hooks/*.json` + PascalCase 事件，官方说明不通用。
- 字段：公共 `conversation_id/generation_id/model/model_id/hook_event_name/cursor_version/workspace_roots/transcript_path`；丢弃 `prompt/attachments/text/tool_input/tool_output/transcript_path/user_email/model_params/last_assistant_message/error_message`。
- 状态映射：`sessionStart` → `loaded`；`beforeSubmitPrompt` → `running`；`preToolUse/postToolUse/postToolUseFailure/afterAgentResponse/afterAgentThought` → 运行心跳（`afterAgentResponse` 不是完成）；`stop.status` = `completed | aborted | error` 是最可靠终态；`sessionEnd.reason` = `completed | aborted | error | window_close | user_close`（后两者不判失败）。**没有等待审批/等待输入事件**，SQLite `hasBlockingPendingActions/status` 未文档化，不能冒充权威状态。
- 只读 SQLite 白名单：`~/.cursor/.../state.vscdb.composerHeaders`（`composerId/workspaceId/createdAt/lastUpdatedAt/isArchived/isSubagent/unifiedMode/type/forceMode`）；`conversation-search.db.conversations`（`id/title/source/scope/updated_at/is_archived`）。禁止整对象读取 `composerData:*`（含 `conversationMap/richText/text/blobEncryptionKey/...`）。
- Hook 风险：`preToolUse/beforeShellExecution/beforeMCPExecution/beforeReadFile` 等可能阻断操作；被动监控只注册 `sessionStart/beforeSubmitPrompt/stop/sessionEnd`（可选 subagent），不接管权限类事件。

### 2.5 DSH（DeepSeek Harness）

- 身份：`deepseek-ai/deepseek-harness`（MIT，TypeScript，developer preview，核查提交 `e018ed8b99eca2bef24dcd5299146e4e9ab002c4`）；`$DSH_HOME` 默认 `~/.dsh`；日志 `$DSH_HOME/sessions`（默认 `.jsonl.zstd`）；投影缓存 `$DSH_HOME/storages/session_projcache/sessions/<id>.json`。
- 推荐采集：① 宿主内 metadata-only Cordis 插件，监听 `agent/status`、`agent/paused/resumed`、`approval/request`、`user-questions/request`、`turn/end` 与 `userQuestions` 投影变化；② 官方认证 Gateway RPC：`session/list`、`session/state`、`session/projections`；③ 冷读 `session-query` header/projection 或经验证的投影缓存（校验 `version/record.identity/ver=2/schema`）。不自行解压全量 zstd 日志。
- 状态：live `agent/status=running` → `running`；`idle` 只表示当前空闲，不自动等于完成；`turn/end`：`completed→completed`、`error→failed`、`aborted→cancelled`、`max-tokens→limited`、`blocked→blocked`（归档会话唤醒前结束，不是通用 waitingInput）；`forked` 不是失败；冷读合成 `interrupted` 标 `stopped_unconfirmed`。
- 等待：`session/state.pendingInput` 是内存分类 `approval | question | other`（`approval/request → approval`、`user-questions/request → question`），重启清空；`userQuestions` 是持久投影但只覆盖带 `timeout` 的 `ask_user_question`，`open` 可支持实时 waitingInput，`continued` 是超时/恢复后的迟到可答问题，不应永久阻塞；`plan-review/approval intent` 不进入 `userQuestions`。审批必须来自实时 `pendingInput.includes('approval')`，不能从问题文本猜。
- 隐私：`session/list` 可能携带完整 `userQuestions` 问答；缓存可能含 `titleInput` 提示词；`queue/$events` 可能含正文、工具参数与 `host.home`。任何 RPC/缓存读取后必须立即裁剪为白名单 DTO，不写原对象/日志。Gateway 认证 Cookie/launch token/signing secret 全部禁止采集。

### 2.6 WorkBuddy

- 数据：`~/.workbuddy/workbuddy.db`（约 8.1 MB，20 表，`quick_check=ok`）；`sessions`（`id/cwd/title/custom_title/status/created_at/updated_at/last_activity_at/deleted_at/project_id/is_background_automation/...`，当前 `completed=80/active=1`，唯一 active 已陈旧约 19.5 天）；`workspaces(path,last_opened_at)`；`projects/`、`automation_runs`（`PENDING_REVIEW/ACCEPTED`）、`automation_runtime_state`、`tasks/`。
- 映射：`active` 且新鲜 + 实时活性证据 → `running`；超过复审阈值仍无进展 → `stopped_unconfirmed`（`stale=true`），不能一直显示运行中；`completed` → `completed`；未知枚举 → `unknown`；UI `Pending` 不等于可行动 `waiting_input`；`Planning` 无新鲜活动时保持 `loaded/unknown`；`automation_runs.PENDING_REVIEW` 是自动化复核，**不是审批态**；`message.status=completed|incomplete` 是消息提交状态，不是任务终态；只采 `deleted_at IS NULL`，`deleted_at=-1` 语义未验证，标覆盖缺口。
- 推荐：只读 SQLite 轮询为主（`mode=ro`、不加 `immutable=1`、保留 WAL 一致性、不复制库）；打包引擎虽有 hooks，但当前未配置、可阻塞/改写且缺审批覆盖，只作额外 opt-in 补强；不自动改 WorkBuddy 配置。`projects/*.jsonl` 含正文/推理/工具参数，只作严格流式元数据降级；`logs/`、`auth/`、`qimei`、`wbipc/endpoint.json` 禁止读取。

### 2.7 CodeBuddy

- 身份：CodeBuddy Code CLI（用户目录 `~/.codebuddy`，可被 `CODEBUDDY_CONFIG_DIR` 覆盖）；本机 PATH 无 `codebuddy/cbc`，`~/.codebuddy` 仅 skills/plugins/logs，无 sessions/projects → 当前应为 `NotInstalled/NoTrustedSource`，不得回退读 WorkBuddy 数据。
- 采集优先级：① OpenUU 自己启动的会话：headless `codebuddy -p --output-format stream-json`/SDK，只消费 `init`、`result`、后台任务状态与状态事件，`result.completed/failed/stopped` 为终态证据；② 用户已有会话：opt-in hooks 桥接 + 严格流式 JSONL 元数据（`projects/`）；③ 不默认接入需密码的 `--serve /api/v1/runs`。
- Hooks（Beta，v1.16+）：`UserPromptSubmit` → `running`；`PermissionRequest` → `waiting_approval`（需新鲜度/后续事件清理，不可永久等待）；`Stop` 在未知后台任务时只能 `stopped_unconfirmed`，确认无后台任务才 `completed`；`StopFailure` 按结构化失败类别映射 `failed/limited/cancelled`；`PostToolUseFailure` 只是工具失败，不结束任务；`SessionEnd` 不能直接当成功或失败；`Notification(permission_prompt)` 只是通知、`idle_prompt` 延迟约 60 秒，都不能驱动状态机。
- 隐私：hook stdin 可能含 `prompt/tool_input/tool_response/compact_summary/transcript_path`，桥接器只白名单提取 `hook_event_name/session_id/时间/安全枚举`，不序列化整条 stdin；`logs/`、credentials、plans/traces/teams 默认排除。

### 2.8 TRAE

- 本机现状：`~/.trae-cn`（`builtin/ide_version.json` IDE 1.0.33 残留，`hooks.json` 为 `{}`），`~/Library/Application Support/Trae`；无 TRAE/TRAE CN/SOLO app 与 CLI。`~/Library/Application Support/Trae/ModularData/ai-agent/database.db` 非明文 SQLite（1.7 MB + 4.8 MB WAL），不可直接读；`state.vscdb` 的 `currentAgentData_*` 是 agent 定义、`chat.ChatSessionStore.index` 是安装/权益状态，都不能当活动会话/运行状态；`~/.trae-cn/work/` 是可执行副本+附件+敏感文件，禁止扫描。
- Hooks 路径：CN 用户级 `~/.trae-cn/hooks.json`、国际版 `~/.trae/hooks.json`、项目级 `<project>/.trae/hooks.json`（兼容 Claude 配置路径，但 OpenUU 不写 Claude 配置）。公共字段 `session_id/cwd/hook_event_name/workspace_roots`；group 字段 `matcher/loop_limit/hooks[{type:command,command,timeout}]`。
- 事件与映射：`SessionStart` → `loaded`；`UserPromptSubmit` → `running`；`PreToolUse/PostToolUse` → 运行心跳（高噪声、默认不接）；`Stop` → 当前 query 完成/idle（不是会话结束，hook 内禁止输出 block）；`Notification.notification_type`：`permission_prompt→waiting_approval`、`ask_user_question→waiting_input`、`document_review→waiting_input`（review）、`browser_interaction→waiting_input`、`idle_prompt→completed/idle`。**无 `SessionEnd`、无 aborted/error 事件**：只能 TTL 到 `stale/unknown`，不得把静默当失败或完成。
- 安全：`SessionStart/UserPromptSubmit` stdout 会注入模型上下文，`PreToolUse` 可改权限，`Stop` 可阻止停止；被动 hook 必须 exit 0、stdout/stderr 为空，经本机受限 socket 回传白名单元数据。`Stop` 的 `last_assistant_message` 丢弃。
- SOLO/TraeWork：官方文档存在 SOLO→TraeWork，但 hooks 文档针对 TRAE IDE；企业文档注明 TraeWork/TRAE Plugin 尚未支持企业 hooks。独立 SOLO/TraeWork 加载本地 hooks 为 **UNVERIFIED**，不能先宣称支持。

### 2.9 T3 Code

- 身份：`pingdotgg/t3code`（MIT，T3 Tools Inc.，`https://t3.codes`，核查提交 `c97991e978595125d6743b9b67ca171e30fdb185`）；本机未安装。
- 推荐：① 只读 MCP `POST /mcp`（默认端口 3773，或 `https://<env>/mcp`），用户在 T3 授权页选 **Read only**（只授予 `AuthOrchestrationReadScope`，30 天有效可撤销）；`t3_thread_list` 支持 `projectId/allProjects/includeSubagents/statuses/titleContains/archived/settled/snoozed/cursor/limit≤100`；MCP events 可轮询/流式/webhook，但仅内存最近 1000 条、租约≤1 小时、服务停止即丢。② 本机 `t3 thread list --json` 读 live runtime state（需 T3 server 运行；默认单项目、不返回 subagent；CLI 会签发短时 full-access session，属高信任本机操作）。③ `~/.t3/userdata/statev2.sqlite` 仅降级：`projection_projects`、`orchestration_v2_projection_threads`、`..._runs`、`..._runtime_requests`、`..._provider_turns`、`..._metadata`；禁止 `messages/turn_items/events/payload_json`。
- 字段：`projectId→project.title/workspace_root`；`threadId/title/createdAt/updatedAt/latestRunId`；状态 `idle/preparing/queued/starting/running/waiting/completed/interrupted/failed/cancelled/rolled_back`；`waitingForInput=true` 等价 `pendingRuntimeRequest != null`，还需看 `blocking`（异步不阻塞）；pending request `kind`：`command/file-read/file-change/mcp-elicitation/permission/dynamic_tool_call/user_input/auth_refresh`，`permission`/`file-change`/`command` 等可映射审批类等待，`user_input` → waiting_input；`waiting` 也可能只是后台任务，不能一律 waiting_input。DB 无 thread `status` 列，直接读库只能近似，不能等价于 MCP/CLI。

## 3. 统一数据模型与状态机

### 3.1 来源标识（wire 名 / 显示名 / 启动识别）

| wire source | 显示名 | 应用/CLI 识别线索 | 备注 |
|---|---|---|---|
| `zcode` | ZCode | `dev.zcode.app` | GUI + CLI 数据 |
| `minimax_code` | MiniMax Code | `com.minimax.agent.cn` | GUI |
| `kimi_code` | Kimi Code | CLI `kimi`；无 GUI app 本机证据 | CLI-only 先例 |
| `cursor` | Cursor | `com.todesktop.230313mzl4w4u92`（当前 app 路径 `/Applications/Grok Build.app`） | 兼容 `~/.cursor` 与 `~/.grok` |
| `deepseek_harness` | DeepSeek Harness | CLI `dsh`；`$DSH_HOME` | 解析别名 `dsh` |
| `workbuddy` | WorkBuddy | `com.tencent.workbuddy.mac` | GUI |
| `codebuddy` | CodeBuddy | CLI `codebuddy`/`cbc`；`~/.codebuddy` | CLI-only 先例 |
| `trae` | TRAE | 待真实安装确认 IDE/SOLO bundle ID | `~/.trae-cn` 为 CN 数据 |
| `t3_code` | T3 Code | app/CLI `t3`；`~/.t3` | CLI/MCP |

需要在 `crates/agent-monitor/src/model.rs` 的 `SourceKind`、`crates/agent-providers/src/model.rs`/`registry.rs`、`AgentMonitorPanelData.swift`、`AgentMonitorProjectionWireMapper` 同步扩展；新增每个来源的 grant scope 字符串（与 wire 名一致）。老版本 observer 应忽略未知 source，新版本 UI 不隐藏未知来源并显示“需升级宿主”。

### 3.2 状态模型

- **会话/任务状态**沿用现有 `Phase`：`loaded | running | waiting_approval | waiting_input | background | completed | failed | cancelled | limited | stopped_unconfirmed | unknown`。
- **后台子任务状态单独建模**（`queued | running | stopping | succeeded | failed | canceled | lost | unknown`），不得让子任务状态覆盖整个会话。M1 对 UI 仍只投影顶层 session/turn 任务；后台任务只用于“是否仍在运行”的判定和诊断。
- 通用规则：
  - 有明确审批事件才 `waiting_approval`（Kimi `PermissionRequest`、ZCode `PermissionRequest`、CodeBuddy `PermissionRequest`、TRAE `permission_prompt`、DSH `pendingInput=approval`、MiniMax `permission.ask`、T3 pending request 类别为主）。
  - 有明确提问事件才 `waiting_input`（DSH `open`/`pendingInput=question`、Kimi `TaskStarted(kind=question)` 的 task 级、TRAE `ask_user_question/document_review/browser_interaction`、T3 `user_input`、MiniMax `questionnaire` 新鲜项）。
  - `waiting` 含混时（T3）必须结合 `waitingForInput` 与 `blocking`；不清就 `running`/`unknown`，不能一律 `waiting_input`。
  - 工具失败不等于任务失败；`SessionEnd`/`Stop` 不等于成功（可能是取消或未知）；`afterAgentResponse`/`idle_prompt`/`message.status` 都不是终态。
  - 无终态事件时，超过 TTL → `stopped_unconfirmed`（`stale=true`）；终态保留 `terminalRetention` 后过期；绝不凭静默伪造 `completed/failed`。
  - 无原始事件时间戳时只写 `observed_at_ms`，不伪造源时间；时间展示标明“观测时间”。
  - 同一来源多处证据冲突：实时事件 > 状态 API > SQLite 状态列 > 历史字段；逐条带 `confidence` 与 `coverage`，UI 可解释。

### 3.3 项目名与会话名

- 项目名：显式项目名（`projects.display_name` / `project.title` / `tasks-index` 项目名）→ project root 最长匹配 → `cwd` basename。完整 `cwd/workspace_root` 只在宿主本地参与匹配，**不上行、不持久化**；仅上行已清洗的 `projectLabel`。
- 会话名：显式/自定义标题（如 `custom_title`、`isCustomTitle`、`titleKind=user`）优先；否则用工具自身显示标题（`title`）并在本地清洗、截断到 120 bytes；两者都无 → `会话 <短不透明 ID>`，不回退到首条 prompt 或消息正文。
- **隐私决策点**：自动标题可能由首条 prompt 生成（WorkBuddy `title`、Kimi `state.title`、MiniMax `title`、Cursor `conversations.title`、T3 `thread.title`）。方案建议：默认允许显示“工具 UI 已展示的标题字段”但只读该字段、不读生成它的内容，并在设置中提供“隐藏自动标题，仅显示显式标题/匿名别名”开关；如用户要求最严格边界，则默认只读显式标题。需确认后定默认值。

## 4. 架构设计

### 4.1 多源采集框架（Swift Host 侧）

- 新增 `AgentMonitorSourceRegistry`：按 `AgentMonitorSource` 管理 adapter；替代 `AgentMonitorRuntimeCoordinator` 中只持有单个 `AgentMonitorCodexCollector` 的结构。
- Adapter 协议：
  - `discover() -> SourceAvailability`：只检查安装/bundle/版本/路径存在性，不读内容；输出 `notInstalled / installedNotRunning / running / unsupportedVersion`（只用于 UI 展示与采集开关，不冒充运行状态）。
  - `capabilities() -> SourceCapabilities`：是否有 hooks / sqlite / protocol / 实时等待态 / 项目名 / 会话名 / 后台任务。
  - `poll(now) -> SourceSnapshot` 或由事件 broker 更新内部状态机后生成快照。
  - `health() -> SourceHealth`：`ok/degraded/offline/unsupported/unknown` + `coverage`（如 `sqlite-metadata+poll`、`hooks+sqlite-metadata`、`mcp-readonly`、`schema-mismatch:expected=3,got=4`）。
- 复用/抽取现有 Codex 的：`ProjectedRecord` 安全字段、`AgentMonitorSafeLabelValidation` 清洗、`maxVisibleRecords`/优先级排序、snapshot/delta 生成与健康变化触发逻辑。新增公共 `ReadOnlySQLite`（`mode=ro`、busy timeout、WAL-aware、固定查询、schema 版本/列存在性门禁）、`FileTailer`（有界行、offset/watermark、截断恢复）、`StatusNormalizer`（每源映射表 + TTL）。
- 合并：多 adapter 产出统一 `SourceTaskRecord[]`，按 `taskID` 去重、按现有优先级排序，生成 snapshot/delta（帧 15/16 不变）。每源独立失败隔离：某源 DB schema 漂移只降级该源，不拖垮 Codex/其他源。
- 轮询节奏：应用前台/最近活跃时 2–5 秒；后台/无活动 15–30 秒；SQLite 只读并在 WAL 忙时重试，不拷贝整库；对 291 MB 的 MiniMax DB 只做索引列固定查询。

### 4.2 Hooks 桥接（ZCode / Kimi / Cursor / TRAE / CodeBuddy / MiniMax）

- 新增极简本机 hook helper（与 App 同签名/同 bundle 或内嵌可执行）：读取受限大小的 stdin → 仅提取白名单元数据 → 通过 `0700` 目录下的本机 Unix socket（或受保护追加文件）发给 OpenUU Host broker → **exit 0 且 stdout/stderr 为空**。不持远程 token、不联网、不写会话内容。
- 每个工具单独适配器解析它的 hook JSON；统一成 `SourceEvent { source, sessionID, turnID?, event, statusHint?, waitReason?, observedAtMs, safeID }`。
- 安装/卸载：设置页按来源展示“启用只读 Hook”按钮；用户明确同意后才备份并原子合并对应配置文件；提供一键卸载与还原备份；**默认不自动改第三方配置**。不碰 Claude 配置；不接管权限决策类 hook（Cursor preToolUse 等）；必要时只注册纯通知型事件。
- 安全：hook 命令短超时（例如 ≤2 秒）、有 loop 防护、错误静默退出 0；若工具会因 hook 输出改变行为（TRAE `Stop`/`SessionStart`、Cursor 权限类），只写空 stdout。

### 4.3 协议/API 采集（T3 / DSH）

- T3 Code：申请/引导用户在 T3 内授权**只读 MCP**；OpenUU 仅调用 `t3_thread_list` 与只读 events，不调用任何写/启动/停止工具；token 存 Keychain/本机安全存储，不写日志、不上行。MCP 不可用时降级 `t3 thread list --json`（需 T3 server 运行）；DB 仅显式降级并标 `coverage=sqlite-projection-approximate`。
- DSH：优先随附/引导安装 metadata-only Cordis 插件（输出白名单 DTO）；其次官方认证 Gateway RPC（只读 `session/list`、`session/state`、`session/projections`，立即裁剪）；不抓 Cookie/token。由于 DSH 为 developer preview，放在最后一波。

### 4.4 启动识别（“打开此应用”/已启动列表）

- GUI 类：现有 OpenUU 应用列表 + bundle ID 映射（ZCode、MiniMax Code、WorkBuddy、Cursor 当前 bundle ID、TRAE 待确认）；`is_installed_only=true` 仍忽略。
- CLI-only 类（Kimi Code、CodeBuddy、DSH、T3 CLI、ZCode CLI）：OpenUU 应用列表不会出现它们（运行在 Terminal 里）。建议：
  - 有活跃会话（hook 活跃心跳或最近 10–15 分钟内有状态变化）即视为“已检测到活跃会话”，显示在 Agent 列表并标注“活跃会话”；
  - 无活跃会话时不因“已安装 CLI”而显示为已启动；
  - 可选进程检测（`codebuddy`/`kimi`/`dsh`/`t3` 进程名）作为低置信度“已启动”提示，不单独判定任务状态。
- 需要用户确认 CLI-only 的“已启动”判定口径。

### 4.5 协议与授权扩展

- 扩展 `SourceKind`、能力位掩码/安全元数据协商版本号、项目/会话标签字段（沿用 `projectLabel/taskLabel`，新增可选 `sourceVersion`、`coverage` 已在协议内）；`metadata.read` 仍只控制安全标签外发。
- 新增每来源 scope 字符串；Coding 模式自动授权请求包含所有已启用来源 scope（兼容旧 Host：旧 Host 只认旧 scope，新 observer 看到缺失 scope 时显示“来源未授权/需升级 Host”，不伪造数据）。
- `source_health` 为新来源逐条上报，UI 来源页/健康诊断展示；任何 `unsupported/unknown` 都必须显式展示，不能静默为空。

### 4.6 UI/UX

- Agent 列表新增 9 个来源的图标/名称/状态；已启动判定按 4.4。
- 来源页按被控端展示已启动 agent 及采集健康徽标（采集正常 / 仅历史元数据 / 等待实时 Hook / 版本不兼容 / 未安装）。
- 任务层级保持现有“项目 → 会话 → 任务”与“全部/待处理/异常/运行中/已结束”分组；新来源共用同一树与亮点规则（查看消除已结束、处理消除待处理、进行中保留）。
- 空态/降级提示文案：如“已检测到 ZCode，但尚未启用只读采集”“MiniMax Code 数据源版本不兼容，请升级 OpenUU/Host”“Cursor 无等待审批事件，仅显示运行/结束状态”。不展示原始错误、路径或内容。
- 设置页新增“数据源与权限”：逐源开关、标题显示策略、Hook 安装/卸载、只读 MCP 授权状态、清除本地缓存。

## 5. 隐私、安全与授权

- 只读：不写第三方 DB、不修改会话、不发送 prompt、不批准/拒绝审批；M1 只显示状态，不提供新来源的远程审批/操作按钮。
- 允许采集：工具标识、版本、会话/任务不透明 ID、项目/会话安全标签、阶段枚举、等待原因、时间戳/耗时、模型 ID（可选）、错误码/状态码、来源健康、覆盖等级。
- 禁止采集：提示词、回复、推理、工具参数/输出、代码、命令、完整路径、`cwd` 原文、`transcript_path`、`titleInput`、`lastPrompt`、`last_assistant_message`、`error_message`、`user_email`、token/cookie/密码/私钥、原始日志/整库备份。
- 本地细粒度授权（建议，Swift 侧）：`local_sources.discover`（仅探测存在性）、`local_sources.<source>.read`（白名单元数据）、`hooks.observe`（接收 hook 事件）、`hooks.install`（修改第三方 hook 配置，需明确确认与回滚）。本地权限不隐含外发权限，外发仍需现有 `metadata.read`。
- Hook 数据在 Host 本地即裁剪为安全 DTO，再进入统一投影；任何原始 hook stdin、SQLite 行、RPC 响应不写日志/磁盘/错误信息。
- 测试必须含“哨兵泄漏”测试：夹具中放入哨兵 prompt/答案/命令/路径/Cookie/ticket，断言所有可序列化输出均不含这些值。

## 6. 分阶段实施路线

> **执行记录（2026-12-24）**：用户随后明确“全量做”并确认五项口径，原 r11/r12/r13 三波计划合并为 r11 一次交付，9 个新增工具与 6 个 Hook 来源均已实现；以下保留原始分波方案作为历史规划，实际完成范围、测试与未验证项见 §11。

### Phase 0（本轮，已完成文档）

- 产出：本调研与方案文档；9 工具数据源、字段、状态映射、实时方案、置信度与风险；本机只读证据（ZCode/MiniMax/WorkBuddy/Cursor/TRAE 残留）。
- 不写代码、不改第三方配置、不启动任何未授权应用。

### Phase 1（r11）：框架 + 本机证据最成熟的三款（ZCode / MiniMax Code / WorkBuddy）+ Cursor

- 内容：多源采集框架与 adapter 协议；Codex 接入新框架但行为零回归；新增 4 个 SourceKind/scope/wire/UI 映射；ZCode（SQLite + hooks + log 降级）、MiniMax（SQLite 白名单 + 状态推导 + 新鲜度）、WorkBuddy（SQLite 白名单 + 陈旧 active 校正）；Cursor 先落 Hooks + SQLite 白名单（本机已安装但 hook 未配置，真实验证需用户授权启用）。
- 验收：现有 Codex Entry 20 组/Collector 10 组/Metadata 6 组/Approval 7 组/UI harness 14 状态全部保持；新增各 adapter 夹具测试、schema 漂移、陈旧状态、隐私哨兵测试；本机真实数据只读核验（不启动应用、不写配置）；两端 r11 实测真实任务显示仍需用户验收。

### Phase 2（r12）：TRAE（IDE）/ CodeBuddy CLI + Hook 安装器

- 内容：Hooks broker + 安装/卸载/备份 UI；TRAE IDE（`~/.trae-cn`、`~/.trae`、项目 `.trae/hooks.json`）与 CodeBuddy CLI（stream-json/opt-in hooks + JSONL 元数据）；SOLO/TraeWork、CodeBuddy 未安装场景按 `unsupported/notInstalled` 诚实标注；健康页展示 Hook 安装状态。
- 验收：TRAE IDE 真实 hook 触发（需用户在装有 TRAE 的机器启用）、CodeBuddy v1.16+ 触发；无 EventEnd/失败事件的 TTL 降级测试；hook 空 stdout/不阻断回归；隐私哨兵测试。

### Phase 3（r13）：Kimi Code / T3 Code / DSH

- 内容：Kimi Code hooks + `session_index.jsonl`/`state.json`；T3 Code 只读 MCP（OAuth Read only）+ `t3 thread list --json` + DB 降级；DSH metadata-only 插件/Gateway RPC/投影缓存降级（developer preview，标注实验性）。
- 验收：需要在真实安装 Kimi/DSH/T3 的机器验证；在此之前只做 schema/fixture/静态核查，不宣称支持已完成。

### 每个阶段的共同交付

- Host Adapter 实现 + Rust `SourceKind`/`agent-providers` 注册 + Swift UI 映射 + 夹具/单测 + 隐私/陈旧状态测试 + rN 本机 arm64 构建/安装冒烟/Release 文档更新（沿用 r10 流程）。
- 明确区分：本机夹具/只读实库验证 (`PASS`) vs 真实双机/真实应用运行态验收 (`UNVERIFIED`)。

## 7. 测试与验收清单

1. **快照/夹具**：每源合法 schema 夹具、未知枚举、缺列/多列、坏 JSONL 行、截断行、空标题、超长标题、恶意 Unicode/控制字符。
2. **状态机**：每源事件序列回放；审批出现/解除；后台任务不覆盖主会话；TTL 过期转 `stopped_unconfirmed`；终态保留过期；不伪造完成/失败。
3. **反例**：WorkBuddy 陈旧 `active` 不显示 Running；`automation_runs.PENDING_REVIEW` 不显示审批；Cursor 无等待态不猜；TRAE 静默不判失败；CodeBuddy `PostToolUseFailure`/`Notification` 不结束任务；DSH `continued` 不永久阻塞、冷行不推断完成；MiniMax 过期 `queued/accepted` 校正。
4. **隐私**：所有采集/投影/日志/错误路径哨兵测试；禁止 `SELECT *` 与正文列（代码评审 + 静态 grep 门禁）。
5. **只读与锁**：WAL 模式下只读连接一致性；busy 重试；schema 漂移降级；大库（MiniMax 291 MB）查询耗时预算。
6. **权限**：新 scope 授权请求/拒绝/旧 Host 兼容；`metadata.read` 缺失时匿名别名；Hook 安装需确认、可卸载还原。
7. **回归**：Codex 全量测试、UI 14 状态（扩展新来源状态）、现有任务分组/亮点/远程快捷按钮不回归。
8. **真机验收（用户）**：两端 rN 安装后打开各应用/发起真实会话，确认项目名/会话名/状态变化/全部筛选/来源健康与权限提示。

## 8. 主要风险与未验证项

- 多数 IDE/桌面端数据格式为内部私有 schema，版本升级可能变化 → 必须每源版本门禁 + schema hash + 降级，不猜字段。
- Cursor 品牌/surface 迁移（当前本机 Cursor 3.35.19 落在 `/Applications/Grok Build.app`，并有两套 hook surface）→ 发现与适配需版本分支。
- TRAE 主数据库非明文、SOLO/TraeWork hooks 未验证；`~/.trae-cn/work` 敏感，绝不扫描。
- MiniMax 审批态只在内存，公开源码版本（0.8.5）与本机桌面（3.1.27）存在跨度；DB 状态不能单独作为实时真相。
- WorkBuddy `active` 可长期遗留；自动化复核状态不是审批。
- CodeBuddy hooks 为 Beta（v1.16+）且本机未安装；Kimi/DSH/T3 本机未安装，只有官方源码/文档证据。
- T3 迁移频繁（181 个迁移）；直接读 SQLite 不等于服务端状态；只读 MCP 需要用户授权与运行中的 server。
- DSH 为 developer preview，插件/Gateway 认证链路未真机验证。
- CLI-only 工具无法靠 OpenUU 应用列表识别“已打开”，需接受活跃会话口径或增加进程检测。
- 自动标题可能由 prompt 派生 → 采用标题策略开关/显式标题优先；默认值待用户确认。
- 被动 Hook 若输出不当可能阻断/影响第三方工具 → hook helper 必须 0 退出无输出、短超时，不接管权限类事件。

## 9. 用户已确认的决策（2026-12-24；r11 按此实施）

1. **实现范围**：全量做 9 个新增工具（ZCode、MiniMax Code、Kimi Code、Cursor、DSH、WorkBuddy、CodeBuddy、TRAE、T3 Code），不按原三波延后。
2. **标题策略**：由用户在 OpenUU 内显式授权后读取各工具 UI 显示标题字段（可能由首条 prompt 自动生成，但只读标题字段，不读正文/提示词/工具输入输出/凭证/完整路径），并提供“隐藏会话标题”开关；未授权或隐藏时降级只显示用户显式命名标题。
3. **Hook 安装方式**：允许 OpenUU 在用户逐项显式确认后自动备份、原子合并写入各工具只读 Hook 配置，提供卸载还原并保留第三方配置；不修改 Claude/Codex 配置。
4. **CLI-only 口径**：接受“最近 15 分钟存在活跃会话 → 显示为已启动（活跃会话）”，仅安装 CLI 不算。
5. **数据源优先级与能力范围**：原生优先 + 内部只读降级；健康、覆盖与置信度如实上报；拿不到等待审批/失败状态时如实显示，不伪造。

## 10. 参考来源

- ZCode：https://github.com/zai-org/ZCode 、https://github.com/zai-org/ZCode/blob/main/docs/zcode-protocol.md 、https://github.com/zai-org/zcode-plugins/blob/main/docs/PLUGIN_DEVELOPMENT.md
- MiniMax Code：https://github.com/MiniMax-AI/minimax-code 、https://github.com/MiniMax-AI/minimax-code/blob/main/docs/hooks.md 、https://github.com/MiniMax-AI/minimax-code/blob/main/docs/architecture.md
- Kimi Code：https://github.com/MoonshotAI/kimi-code 、https://github.com/MoonshotAI/kimi-code/blob/main/docs/en/configuration/data-locations.md 、https://github.com/MoonshotAI/kimi-code/blob/main/docs/en/customization/hooks.md
- Cursor：https://docs.grok.com/build/agents-window/hooks （`https://cursor.com/docs/agent/hooks` 当前重定向）
- DSH / DeepSeek Harness：https://github.com/deepseek-ai/deepseek-harness
- T3 Code：https://github.com/pingdotgg/t3code 、https://t3.codes
- TRAE：官方 TRAE/Trae AI 文档（hooks 事件 schema 经文档核验）；本机 `~/.trae-cn` 数据路径证据
- WorkBuddy / CodeBuddy：官方产品文档 + 本机安装 bundle/数据库 schema 证据（WorkBuddy 5.13.2；CodeBuddy CLI 文档）

## 11. r11 实施与验收状态（2026-12-24 UTC）

- **已实现**：13 来源固定顺序 `codex, orca, claude, antigravity, zcode, minimax_code, kimi_code, cursor, deepseek_harness, workbuddy, codebuddy, trae, t3_code`；source mask `0x1FFF`、scope 上限 32；9 个新增只读 Adapter 与 `AgentMonitorMultiSourceCollector`（每 2 秒聚合、单源失败隔离、健康/覆盖/置信度上报）；GUI 工具按 OpenUU 运行应用列表判定，CLI-only 工具按最近 15 分钟活跃会话显示“已启动（活跃会话）”。
- **Hook 配置与桥接**：6 个来源的只读 Hook 安装器支持 UI 逐项确认、备份、原子合并、幂等、卸载还原与第三方配置保留（ZCode、MiniMax Code、Kimi Code、Cursor、TRAE CN、CodeBuddy）；`--agent-monitor-hook <source>` 固定静默退出 0，顶层字节级白名单扫描，来源感知状态映射，身份在本地→Hook→过期回退中保持稳定。
- **标题授权与隐私**：新增“读取工具显示标题”显式授权与“隐藏会话标题”开关；未授权或隐藏时不打开/不求值标题列，仅显示用户显式命名标题；不传输正文、提示词、工具输入输出、凭证或完整路径。SQLite authorizer 与隐私哨兵测试覆盖读取边界。
- **验证（本地/离线，非真实端到端）**：Entry 21 组、Approval 7 组、LocalAdapters 1391/0、ExtendedAdapters 9/0、MultiSourceCollector 2/0（116 assertions）、Hook 13/0、Codex Collector 10/0、Metadata 6/0；UI harness 16 状态均 620×680 且焦点模态通过；Rust 最新 `agent-monitor --lib` 28、`agent-providers` 67（57 unit + 10 integration）、`openuu-core --lib agent` 35（182 filtered）、`agent_channel_ffi` 24，均 0 failed；arm64 App `0.12.5 / build 1211`、binary SHA-256 `04f2df172ca7f9086296db466b07d2bea064f6f31ae33ec9bcdbbea8ce7a1c92`，本机安装/签名/24 个 Agent 符号/启动冒烟/打包校验通过；私有预发布 Release `agent-monitor-r11`（功能提交 `86b2afbc1787a80adb80b320169ae09fc598d105`，`https://github.com/gjxsc/OpenUU/releases/tag/agent-monitor-r11`）。
- **未验证 / 边界**：真实隔离双机、真实 9 工具与 6 Hook 运行态触发、真实厂商版本/schema、真实远程审批、真实标题显示与任务面板、真实中继计量、正式 Developer ID/公证、universal、完整视觉/辅助功能、旧端互操作、远程安装/升级/回滚仍为 `UNVERIFIED` 或 `BLOCKED`；证据见 `docs/ai/progress.md` §1.0-r11 与 `reports/agent-monitor/tests/*r11.log`。
