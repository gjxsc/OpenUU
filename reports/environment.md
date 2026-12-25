# ENV · 环境核对

- 记录时间：2026-12-24T02:35:26Z
- 工作目录：`/Volumes/wjyp/yc/OpenUU`
- 基线：`v0.12.5`，提交 `7826422d14865a272b969886cd465189e5b8aa1e`
- 二开分支：`feat/agent-monitor-v0.6`
- 核对方式：重新执行版本查询、命令定位、离线 Rust/黄金测试、r5 arm64 macOS App 干净全量构建、本地安装与 DMG/ZIP 核验，复跑面板 UI harness 与 13 组独立 Swift 入口/运行时测试；并按用户提供的远端设备进行真实 OpenUU 远控连接与 Coding 模式现场观察（远端为旧 r4 Host，用户在其上手动批准订阅）；未启动真实 Agent 宿主，未读取真实 Agent 正文、剪贴板、凭据、私钥或用户会话，未查询 Keychain 身份。

## 1. 主机与隔离条件

| 项目 | 状态 | 实测结果 |
| --- | --- | --- |
| 当前宿主 | 可用 | `Mac-mini.local`，Apple M4 arm64，macOS 27.3（26C62），Darwin 27.3.0 |
| 磁盘空间 | 可用 | `/Volumes/wjyp/yc` 所在卷剩余约 515 GiB |
| 当前执行账户 | 可用但非专用测试账户 | `gjxsc`；未验证是否为隔离专用测试账户 |
| 第二台受控 Mac | 部分具备但非隔离 | 用户提供并连接了一台真实远端 Mac（设备列表显示已连接，OpenUU 原生远控经 Iroh 直连）；该机运行旧 r4 Host，不是隔离测试账户，也未安装 r5，不能用于两端 r5 自动批准或正式隔离升级验收 |
| 未修改官方旧端 `old_client` | 缺失 | 未发现隔离安装的官方 v0.12.5 客户端或构建 |
| 中继/切网/字节计量环境 | 待授权/待确认 | 未提供可切换局域网、公网直连、中继、受限网络的测试网络与带标签探针 |
| 原生图形环境证据 | 待实测 | `system_profiler` 仅报告内置 Apple M4 GPU，未验证显示器数量、刘海、Spaces 或全屏空间；不能据此宣称 GLASS 场景可用 |

## 2. 工具链

| 组件 | 状态 | 实测结果 | 对当前任务的影响 |
| --- | --- | --- | --- |
| Rust / Cargo | 可用 | `rustc 1.96.0`、`cargo 1.96.0`，`rustup` 默认 `stable-aarch64-apple-darwin`；r5 定向 `agent_channel_ffi` 20 passed、`--lib agent` 21 passed，release 静态库与 Swift App 构建通过 | 本机 arm64 Rust 构建和离线/回环测试已实测通过；r4 历史全量去重 `345 passed / 0 failed / 4 ignored` 保留作基线，r5 未重跑全部附带包，不混算成全量总数 |
| Rust 安装目标 | 不完整 | `rustup target list --installed` 仅 `aarch64-apple-darwin`；缺少 `x86_64-apple-darwin` 及 iOS/Android/OHOS 目标 | 可构建 arm64；`MACOS_ARCH=all` 与 x86_64/universal 产物仍受阻 |
| Swift / SwiftPM | 可用（需显式覆盖 CLT SDK） | `/usr/bin/swift` 与 `/usr/bin/swiftc` 为 Apple Swift 6.4.4；清空 `apps/macos/.build` 后以 `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk CLANG_MODULE_CACHE_PATH=/private/tmp/openuu-r5-build-clang-cache` 完整编译链接 arm64 Swift release App（r5 `Build complete! (48.99秒)`） | arm64 本地构建可用并已安装测试；默认 SwiftPM 行为、完整 Xcode 归档/导出与 x86_64 universal 不作通过声明 |
| Xcode / xcodebuild | 缺失 | `/Applications/Xcode*.app` 不存在；活动开发者目录为 `/Library/Developer/CommandLineTools`；`xcodebuild -version` 报需要 Xcode | 不依赖完整 Xcode 的 arm64 本地 App 构建已通过；正式 Xcode 归档、导出、Developer ID 签名与公证仍不可用 |
| C# / .NET / MSBuild | 缺失 | `dotnet`、`msbuild` 均未找到；未发现 `/usr/local/share/dotnet` 或 `$HOME/.dotnet` | Windows 原生客户端及其 Tailscale 测试无法在本机构建 |
| Go | 可用 | `go1.26.1 darwin/arm64` | `crates/openuu-core/tsnet` 集成测试前置满足；仍需真实测试环境与权限 |
| Node / npm / npx | 可用 | Node `v22.22.3`，npm `10.9.8` | 可用于仓库内 Node 脚本；不代表网络访问不受限 |
| Git / GitHub CLI | 可用 | Git `2.54.0`，gh `2.87.3` | 只用于本地仓库与后续受控验证，不推送 |
| GNU Make / Clang | 可用 | `/usr/bin/make`、Apple Clang 21.0.0 | 基础编译前置存在 |
| CMake / xcbeautify / SwiftFormat 等辅助工具 | 缺失 | `cmake`、`xcbeautify` 未找到 | 当前上游主路径未声明依赖它们，列为环境事实 |
| Android | 缺失 | `adb 1.0.41` 客户端存在，但 `/usr/bin/java` 实际无可运行 Java Runtime，`javac` 不可直接使用，`gradle` 未找到，`ANDROID_HOME`/`ANDROID_SDK_ROOT` 未设置且 `$HOME/Library/Android/sdk` 不存在 | Android APK 构建不可用；未执行 `adb devices`，不读取或假设已连接设备 |
| iOS / Mac Catalyst | 缺失 | 无完整 Xcode；Rust 仅安装 macOS aarch64 目标 | iOS/Catalyst 构建不可用 |
| OHOS | 缺失 | `hvigorw`、`hdc` 未找到，未发现 `/Applications/DevEco-Studio.app`，缺 OHOS Rust 目标 | OHOS 构建不可用 |
| Windows 11 / WSL 构建与测试机 | 缺失 | 无 Windows 宿主、MSVC、Inno Setup、.NET 8 或 Windows Tailscale 测试目标；`qemu-system-x86_64`、`multipass` 未找到；`docker` 客户端存在但未验证守护进程 | `WINSOURCE/WINUI/WINQA` 的编译与真机验收当前不可执行 |

## 3. 签名、公证与受控宿主

| 资源 | 状态 | 实测结果 |
| --- | --- | --- |
| macOS Developer ID / Notary | 待授权/待验证 | `.env.local` 不存在；未发现 `OPENUU_*`、`APPLE_*`、`NOTAR*` 等环境变量；按边界未查询 Keychain，故不能断言证书缺失或可用 |
| macOS 双架构发布前置 | 部分具备 | 最新 r5 arm64 本地 App 已构建、安装到 `/Applications/OpenUU.app` 并打包为 r5 DMG/ZIP（`build/OpenUU.app` 与安装版 bin SHA-256 均为 `337de6f0f111d7ecbbd8e3be30f4d8e0646f9fee9827b6aa80222246fb5f195c`，thin arm64、ad-hoc 签名；DMG SHA-256 `cc8a576e4c1a7e01817eaa6ae28a6514b6017544a22759764e3acafc0e019119`，ZIP SHA-256 `c3807696e24fe5f16fd3538ea93ce7b62fd2f06f9168631f458254764603e951`）；仍缺 x86_64 Rust 目标、正式签名/公证与两端 r5 隔离双机环境 |
| Windows SignPath | 待授权 | 仓库包含 `.signpath` 配置与 GitHub Actions 流程，但本机无可用 Windows 构建、证书或签名审批上下文 |
| Android 发布签名 | 待授权/缺失 | Android 构建链已不可用，且未提供发布签名环境变量；不读取任何真实 keystore |
| 受控 Codex 宿主 | 部分可用/待确认 | 当前运行环境本身是 Codex CLI；未验证可触发“运行、等待、结束”的可控测试账户、可选观察接口及脱敏证据采集 |
| Orca / Claude Code / Antigravity | 已安装但未授权检查会话 | `/Applications` 可见 `Orca.app`、`Claude.app`、`Antigravity.app`；未启动、未读取用户会话、未核对版本或受控测试入口，三者均不当作已具备真实验收条件 |
| 两台受控 Mac 与真实远控/剪贴板回归 | 部分具备但不足以正式验收 | 已通过用户提供的远端 Mac 建立一次真实远控连接并观察旧 Host 人工批准 Coding 订阅；尚未建立两端 r5、隔离升级、真实剪贴板/文件/输入回归与可切换网络测试 |

## 4. 无设备时仍可推进的工程任务

- 文档与边界：`SPEC`、`QA`、场景索引与证据模板。
- r5 定向离线/回环回归：`agent_channel_ffi` `20 passed`（含 4 个新增 coding grant 集成测试）、`openuu-core --lib agent` `21 passed`；独立 Swift 13 组断言通过；`bash tests/compat/run_golden.sh` 退出码 0。r4 历史全量（lib 199 / FFI 16 / golden 7 / 其他包 123）仅作基线保留。
- 独立 Rust 代码：`WIRE` 的消息/能力协商单元测试，`GRANT` 授权状态机，`STATE` 轮次/脱敏/SQLite/通知决策，`HARNESS` 虚拟时钟与假网络，`CODEX/ORCA/CLAUDE/AGY/HOOK` 的只读适配器与回放测试。
- 传输逻辑验证：可在本机使用上游真实类型的测试替身验证独立逻辑会话、默认策略与 `direct_only` 状态机；真实中继字节计量、切网和双机证据必须保留待实测。
- 原生面板与服务接线：最新 r5 arm64 App 已清空 `apps/macos/.build` 后以 CLT SDK 26.5 与 fresh module cache 干净全量编译链接并本地安装，`AgentMonitorEntryController` 使用 `waitingForRuntime`，`AgentMonitorRuntimeCoordinator` 调用真实 FFI；r5 在已连接设备列表卡片第二行增加 Coding 模式入口，并按用户明确要求对 `WorkspaceMainView` 作最小接线例外（不改 `SidebarTab`、导航或第二状态图标，详见 `docs/ai/agent-monitor-boundary.md` §12）；Host 自动批准仅通过新 FFI `openuu_agent_approve_coding_grant` 在同设备 HostInbound Viewer 与 pending 均匹配时复用真实 `GrantEngine`，否则保留人工批准。`SystemGlassBackground.swift` 在 macOS 26+ 使用真实 SwiftUI Liquid Glass `glassEffect(.regular.interactive())`，旧系统/降低透明度回退 `NSVisualEffectView`；r4 的指针/键盘模态隔离蓝色焦点框、`hosting.sizingOptions = []` 固定 620×680、26pt continuous 双层圆角裁切、global outside-click monitor、fresh-pref 默认监控与 in-family 激活行为均保留。r5 UI harness 四场景通过；r4 的 13 项真实点击断言与 7 张截图作为历史 UI 基线保留（`reports/compatibility/glass/2026-12-24-r4-*.png`）。真实双机现场：本机 r5 原生远控连接远端 Mac（Iroh 直连），点击 Coding 模式后进入等待 Host 授权；远端为旧 r4 Host，20 秒超时后由用户手动批准，本机设备卡变为绿色“Coding 监控中”，面板显示“Host 已批准订阅…”，原远控仍在线（`reports/agent-monitor/coding-mode/`）。两端 r5 的自动批准双机路径尚未验证，真实任务界面与生产投影仍缺失；未测应用/窗口/多屏交互、深色/壁纸/多屏视觉与辅助功能仍待实测。
- 可复现构建文档、协议黄金样例、上游回归测试清单与打包脚本审计。

## 5. 当前阻断与结论

1. 本机缺少完整 Xcode、x86_64 Rust 目标、Developer ID/公证与隔离升级环境；`BUILD` 对离线 Rust 与 arm64 macOS App 构建/安装为 `PASS`，但完整正式 Xcode 归档/导出、x86_64 universal、签名/公证、升级与回滚仍 `BLOCKED`。
2. 缺少 .NET 8、Windows/WSL 宿主和 Windows 工具链，Windows 路线全部无法本地构建或验收。
3. 缺少两端 r5 的隔离双机、远程安装环境、旧端、中继/切网、中继字节计量和签名资源；r4/r5 固定尺寸/去焦点框 UI harness、r4 截图与 13 项点击断言仅为单机浅色证据，未测应用/窗口/多屏 global monitor 行为不能外推。虽然已观察一次真实远控连接与旧 Host 人工批准 Coding 订阅，但两端 r5 自动批准、真实双机远程安装/升级、严格直连零中继业务流量、原远控/剪贴板/文件回归和真实宿主覆盖仍标待实测，不能用本机证据或单次手动批准替代。
4. 仓库网络克隆已在受控审批下成功；普通沙箱网络曾因本机代理不可达失败，后续在线依赖获取可能需要明确授权。
5. 本地 r5 构建、安装与分发副本证据见 `reports/agent-monitor/tests/macos-app-build.log`、`macos-app-install.log`、`macos-app-verification.log`、`macos-dmg-r5-verify.log`、`macos-zip-r5-verify.log`、`macos-agent-monitor-entry-tests.log`、`macos-agent-monitor-panel-ui-harness.log`、`agent_channel_ffi.log`、`openuu-core-agent-lib.log`、`run_golden.log`、`reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt`（及两张 r5 截图）。r4 历史证据以 `*.r4.log`、`reports/compatibility/glass/r4-ui-acceptance-evidence.txt` 与 `2026-12-24-r4-*.png` 保留；r4 及更早产物仅作历史。构建/安装/已测单机窗口与旧 Host 人工批准证据不等于两端 r5 自动批准、真实任务投影、完整双机/原功能回归或完整视觉验收，也不构成正式发布包。
