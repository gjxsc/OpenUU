# BASE · 固定基线与仓库清单

- 记录时间：2026-12-23T02:37:43Z
- 基线版本：OpenUU `v0.12.5`
- 固定提交：`7826422d14865a272b969886cd465189e5b8aa1e`
- 提交树：`cbbf85537fff5a5b1607ee376ea8b24cce20801e`
- 提交时间：2026-12-21T01:13:09-08:00
- 本地二开分支：`feat/agent-monitor-v0.6`（当前 `HEAD` 精确指向固定提交）
- 上游远端：`upstream = https://github.com/onekb/OpenUU.git`（完整历史和 tags 已保留）
- 固定 tag 核对：`v0.12.5` 为 annotated tag，指向提交 `46af98fdb407b6f0ce1cb289b50e75f9dfdc6556`；当前代码提交为 `7826422d14865a272b969886cd465189e5b8aa1e`

## 1. 工作区边界

- 开始前 `/Volumes/wjyp/yc/OpenUU/` 不存在，无既有用户修改可被覆盖。
- 仓库从官方地址全新克隆；未推送、未改写上游历史、未把默认分支直接当作基线。
- 默认克隆的本地 `main` 指向上游当时默认 HEAD（不是固定 v0.12.5）；实际工作与后续二开只使用 `feat/agent-monitor-v0.6`，固定基线始终以 `7826422d14865a272b969886cd465189e5b8aa1e` 为准。
- 除本任务新建的 `reports/` 文档外，未修改任何受版本控制的文件；未修改依赖、版本号、签名配置或产品行为。

## 2. 基线树

- Git 跟踪文件：525 个
- 跟踪文件总行数（`git ls-files -z | xargs -0 wc -l`）：311,878 行
- 顶层分布：

| 路径 | 跟踪文件数 | 作用 |
| --- | ---: | --- |
| `apps/` | 290 | macOS、Windows、Android、iOS、OHOS、Linux 原生/移动客户端与测试 |
| `crates/` | 77 | `openuu-core`、`openuu-cli`、`openuu-coord`，以及独立/排除的 Linux、Web、Linux 客户端 crate |
| `deploy/` | 69 | 协调服务、Iroh relay、STUN、Cloudflare Worker 与部署配置 |
| `scripts/` | 29 | 各平台构建、打包、版本同步、验证脚本 |
| `tools/` | 20 | NAT 实验、relay-bench 等验证工具 |
| `experiments/` | 14 | 上游实验代码/资料 |
| `docs/` | 6 | 上游文档与图片 |
| `.github/` | 6 | Issue 模板和 Linux/Windows 构建工作流 |
| `.signpath/` | 2 | Windows SignPath artifact 签名范围配置 |
| 根文件与 `proto/` | 12 | 工作区清单、许可证、隐私/签名政策、中英 README、CHANGELOG、VERSION、`openuu.proto` 等 |

根 `Cargo.toml` 工作区成员为 `crates/openuu-core`、`crates/openuu-cli`、`crates/openuu-coord`，版本统一为 `0.12.5`；`openuu-web` 与 `openuu-linux` 被列在 `exclude`。

## 3. 许可证、第三方声明与上游约定

- 根 `LICENSE` 为 MIT License，版权行 `Copyright (c) 2026 onekb`；根 `Cargo.toml` 声明 `license = "MIT"`。
- 仓库未发现独立命名的 `NOTICE`、`THIRD_PARTY_NOTICES`、`COPYING` 文件。依赖版本由 `Cargo.lock` 锁定；`scripts/build-macos.sh` 在显式启用 Tailscale 插件时才从生成的 `build/plugins/tailscale-<arch>-notices.txt` 复制 `Tailscale-Notices.txt`，该声明不是当前基线树内固定文件。
- `PRIVACY.md` 声明项目采用 MIT，且无账号、无分析/遥测、无广告或第三方跟踪 SDK。
- `CODE_SIGNING_POLICY.md` 记录 Windows GitHub Actions/SignPath Foundation 签名范围及审批要求；`.signpath/*.xml` 只覆盖 OpenUU 自有 Windows 可执行文件与安装器。
- 上游 `AGENTS.md` 要求：
  - 语义化版本维护，纯修复补丁号仅用奇数，版本变更统一走 `scripts/bump-version.sh`；
  - macOS 正式发布必须双架构，并使用组织 Developer ID、Hardened Runtime、可选公证与 stapling；
  - README 中英文同步，发布说明与 `CHANGELOG.md` 同时提供英文与简体中文；
  - 不修改 `openuu.1kb.ren` DNS 与 Cloudflare Worker 路由约束，不泄露签名/公证凭据；
  - 修改 Cloudflare Worker 静态资源时同步 cache-busting 参数并先执行 Wrangler dry-run。
- 本次只做本地开发候选，不发布、不推送、不改变应用身份/更新渠道；涉及版本或双语说明时遵循上述上游约定。

## 4. 既有构建与测试入口（静态清点，尚未执行）

| 平台/层次 | 上游入口与发现 | 运行前置 |
| --- | --- | --- |
| Rust 工作区 | `cargo test` / `cargo check`；`openuu-core` 内静态发现 187 个 `#[test]`/`#[tokio::test]`，`openuu-coord` 1 个，`openuu-cli` 0 个；模块覆盖 protocol、ffi、transport、wan、identity、updater、webrtc、discovery、tailscale、relay rate、video queue 等 | Rust 工具链与依赖缓存；部分网络/Tailscale 测试需额外特性或环境 |
| 原版连接验证 | README：`cargo test -p openuu-core --lib -- wan:: webrtc`；可选 `public_stun_health -- --ignored --nocapture`（会访问外部 STUN，不属于离线测试）；`cargo test --release --manifest-path tools/relay-bench/Cargo.toml --test direct_upgrade` | 公网测试需受控网络与授权；直连升级 bench 依赖本机 relay-bench 环境 |
| macOS | `scripts/build-macos.sh`；`apps/macos/Package.swift` 声明 macOS 14+、`OpenUUApp` 与链接 `libopenuu_core.a`；`apps/macos/Tests/` 有 8 个独立 Swift 测试/验证源文件；脚本入口包括 `scripts/test-session-link.sh`、`scripts/test-injected-key-flags.sh`、`scripts/test-tailscale-provider.sh` | 固定 core 静态库、Swift/Xcode 工具链、`MACOS_ARCH` 所需 Rust 目标；完整 GUI/GLASS 回归另需真实桌面与辅助功能环境 |
| Windows | `scripts/build-windows.ps1`、`apps/windows/OpenUU.sln`、`apps/windows/TailscaleTests`、`scripts/test-tailscale-plugin.ps1`、`.github/workflows/build-windows.yml` | Windows x64、.NET 8、MSVC、Go、Inno Setup；签名需独立审批，不在本机授权范围 |
| Linux | `scripts/build-linux.sh`、`scripts/verify-linux-e2e.sh`、`crates/openuu-linux`（独立清单） | Linux 或 OrbStack 隔离 VM、GTK4/GStreamer/PipeWire/X11/Wayland/打包工具 |
| iOS/Catalyst | `scripts/build-ios.sh`、`scripts/build-catalyst-core.sh`、`apps/ios/OpenUUMobile.xcodeproj` | 完整 Xcode、对应 Rust targets、TEAM/BUNDLE 配置；仅受控归档，不上传 |
| Android | `scripts/build-android.sh`、`scripts/verify-android-e2e.sh` | `$HOME/Library/Android/sdk`、NDK、JDK、Gradle、Rust Android targets 与测试设备 |
| OHOS | `scripts/build-ohos.sh`、`scripts/verify-ohos-e2e.sh`、`apps/ohos/` | DevEco Studio/SDK、hvigorw/hdc、OHOS Rust 目标与签名工具 |
| Web | `scripts/build-web.sh`、`crates/openuu-web`（独立清单） | Web/Emscripten 或对应脚本前置；不属于 M1 首版阻塞项 |

上述数量只证明入口存在，不代表测试已通过；`BUILD` 需要分别记录实际命令、退出码、原始日志和上游既有失败。

## 5. 与二开相关的上游冻结面（BASE 核对）

- 协议源头为 `proto/openuu.proto`，已存在 `handshake`、剪贴板、通知、远控、文件等原消息；二开必须只增独立 Agent 命名空间，保持原字段语义与黄金字节。
- 传输与路径选择集中在 `crates/openuu-core/src/transport*`、`wan*`、`ffi.rs`；FFI 头为 `crates/openuu-core/include/openuu_core.h`。
- macOS 新面板入口涉及原 `MenuBarAndDockCoordinator` 与 `Tests/MenuBarAndDockTests.swift`；新面板必须放独立目录，不改 `SidebarTab` 或 `WorkspaceMainView`。
- 更新路径位于 `crates/openuu-core/src/updater.rs` 与客户端 updater；身份/地址配置位于 `identity.rs`、`discovery.rs` 等，均属于冻结回归面。
- 当前尚无 `agent-monitor`、`agent-providers`、`agent-hook`、`AgentMonitorPanel` 或 `docs/ai` 实现；后续均为增量新增并需通过 `GOLDEN`/`COMPATQA` 对照。

## 6. 基线阶段尚未证明的事项

- 尚未运行任何构建或测试，因此不声明上游基线全绿。
- 尚未记录协议黄金字节、原菜单/Dock 行为、原网络选路/回退、远控、剪贴板、身份与更新的 GOLDEN 证据；这些属于后续 `BUILD` 与 `GOLDEN`。
- 当前没有真实双机、中继字节计量、旧端或签名资源；缺少的资源必须在进展与验收报告中保持待实测。
