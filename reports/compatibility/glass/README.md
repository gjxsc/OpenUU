# Liquid Glass 面板实机视觉与交互证据（2026-12-24）

- 候选：`feat/agent-monitor-v0.6` + 未提交工作树（基线 `7826422d14865a272b969886cd465189e5b8aa1e`），最新为 **r5**；r4 截图为保留的 UI 基线，r3、r2 与 r1 产物均为历史
- 安装包：`/Applications/OpenUU.app`，arm64 thin，ad-hoc 签名；r5 二进制 SHA-256 `337de6f0f111d7ecbbd8e3be30f4d8e0646f9fee9827b6aa80222246fb5f195c`（与 `build/OpenUU.app` 及 r5 DMG/ZIP 内 App 一致）；r4 历史二进制 `72e7eaaa…`
- 环境：macOS 27.3（26C62）arm64；系统浅色外观；截图分辨率 1920×1080；截图中后方窗口为 OpenUU 主窗口（`layer=0`）与 ChatGPT/Codex 窗口
- 当前验证范围：r5 沿用 r4 面板的 Liquid Glass 样式、固定 620×680、监控面板设置/开关/完成/确认取消/来源详情可点击且不拉长、按钮点击后无蓝色焦点框、面板内点击保持、外部点击关闭与状态项开关；r5 重新通过 UI harness 与 13 组 Swift 逻辑测试。r5 只按用户要求在主窗口设备卡第二行新增 Coding 模式入口（不进面板、不改导航/侧栏），并在真实远控中观察到旧 Host 手动批准后设备卡变为“Coding 监控中”、面板提示“Host 已批准订阅…”且原远控仍在线。
- 历史证据：2026-12-23 的 r3 圆角裁切截图与四步点击序列、2026-12-24 的 r4 7 张截图与点击转录保留为历史/UI 基线记录；r4 二进制已由 r5 取代，不作为当前二进制证据

## r4 历史 UI 基线截图与交互转录（r5 面板样式与布局未改）

| 文件 | 内容 |
| --- | --- |
| `2026-12-24-r4-panel-open.png` | r4 全屏截图：干净偏好启动后 Agent 面板为 620×680，玻璃圆角外无矩形 backing |
| `2026-12-24-r4-settings-open.png` | 点击齿轮打开“监控面板设置”：面板保持 620×680，设置卡片完整可见可点击（修复 r3 点击齿轮后拉长到 2409px 的缺陷） |
| `2026-12-24-r4-settings-toggle.png` | 设置卡片内点击“左键打开原菜单”开关：开关切换为开启；面板保持 620×680，无蓝色焦点框 |
| `2026-12-24-r4-after-settings-done.png` | 开关恢复关闭并点击“完成”：设置层关闭，面板保持 620×680 |
| `2026-12-24-r4-confirmation.png` | 再次打开设置并点击“关闭 Agent 监控…”：确认卡片完整显示；面板保持 620×680 |
| `2026-12-24-r4-after-cancel.png` | 点击确认卡片“取消”：返回监控面板设置；面板保持 620×680 |
| `2026-12-24-r4-source-detail.png` | 来源页点击“查看来源详情”：来源详情弹层完整显示；面板保持 620×680 |
| `r4-ui-acceptance-evidence.txt` | r4 已安装 App 完整真实鼠标点击转录：13 项断言通过（初始/设置/开关/完成/确认/取消/来源详情/内部点击/外部点击/状态项开/关），含窗口列表与 front app；r5 未重跑整套真实点击，但同布局 UI harness/13 组逻辑断言复跑通过 |

## r5 Coding 模式真实现场截图（非面板外观回归）

| 文件 | 内容 |
| --- | --- |
| `reports/agent-monitor/coding-mode/2026-12-24-r5-coding-waiting-host.png` | 本机 r5 原生远控已连接远端（Iroh 直连），设备卡第二行显示旧 Host 超时后的“重试 Coding 模式”和超时说明；面板为该轮更早前打开 |
| `reports/agent-monitor/coding-mode/2026-12-24-r5-coding-active-manual-approval.png` | 用户在旧 r4 Host 手动批准订阅后，设备卡第二行变绿色“Coding 监控中”，Agent 面板显示“Host 已批准订阅：观察端授权已写入本机授权库。”，原远控仍为“操控中 · Iroh 直连” |
| `reports/agent-monitor/coding-mode/r5-coding-mode-evidence.txt` | 现场步骤与证据边界转录；仅证明旧 Host 人工批准路径，两端 r5 自动批准仍未实测 |

## 历史截图与转录（r3 / r2 / r1，仅作历史）

| 文件 | 内容 |
| --- | --- |
| `2026-12-23-liquid-glass-panel-rounded-r3.png` | 历史 r3 全屏截图（已被 r4/r5 取代）：26pt 圆角裁切已生效，但 r3 点击齿轮会拉长面板且有蓝色焦点框，不作为当前候选证据 |
| `2026-12-23-liquid-glass-panel-rounded-r3-corner.png` | 历史 r3 角部放大：确认圆角外无方形底色，玻璃边缘连续 |
| `r3-window-list.txt` | 历史 r3 窗口层级：Agent panel `layer=3`、OpenUU 主窗口 `layer=0` |
| `r3-outside-click-evidence.txt` | 历史 r3 outside-click 前后窗口列表：点击面板外后 Agent 面板消失，front app 仍为 ChatGPT |
| `r3-interaction-evidence.txt` | 历史 r3 真实点击序列：状态项打开/面板内保持/ChatGPT 外部点击收起/状态项再次切换关闭 |
| `2026-12-23-liquid-glass-panel-over-main-r2.png` | 历史 r2 全屏截图，已被 r3/r4/r5 取代；不作为当前二进制证据 |
| `r2-window-list.txt` | 历史 r2 窗口层级证据，已被 r3/r4/r5 取代 |
| `2026-12-23-liquid-glass-panel-light.png` | 历史 r1 全屏截图，仅保留早期玻璃外观记录 |
| `2026-12-23-liquid-glass-panel-light-crop.png` | 历史 r1 面板区域放大：用于观察早期截图中后方文字模糊折射、26pt 圆角与玻璃边缘高光 |
| `2026-12-23-liquid-glass-api-probe-light.png` | 独立 API 探针（非产品界面）：左 SwiftUI `glassEffect(.regular.interactive())`，右 `NSGlassEffectView`，在彩色渐变窗口之上验证真实透底/折射 |

## r4 已确认（仅限已记录的单机截图与点击）

- **设置面板不再拉长**：r3 真实复现点击齿轮后 `Agent Monitor` 窗口由 680px 被撑到 2409px，设置卡片被推到屏幕外。r4 在 `AgentMonitorPanelController` 中固定宿主布局所有权：`hosting.sizingOptions = []`、`hosting.frame = 620×680`、`autoresizingMask = [.width, .height]`，`NSPanel` 尺寸不再随 SwiftUI overlay 拟合高度变化。r4 已安装 App 的真实点击确认初始/设置/开关/完成/确认/取消/来源详情全程保持 620×680，且设置卡片、开关、关闭监控与来源详情关闭按钮均可点击。
- **按钮点击后无蓝色焦点框**：新增 `AgentMonitorInputModality`（`AgentMonitorPanelComponents.swift`）区分指针与键盘模态；本地事件监视器在鼠标按下时调用 `recordPointerInteraction()`，仅在 Tab/方向键等焦点导航键调用 `recordKeyDown(keyCode:)` 才启用键盘模态；根视图应用 `.focusEffectDisabled(!inputModality.showsKeyboardFocus)`，自定义可聚焦控件仅在键盘模态显示焦点环。r3 中点击静音/齿轮后残留的蓝色焦点外框在 r4 截图中不再出现；开关、分段标签、筛选按钮点击后也无蓝色焦点框。Tab/方向键的键盘焦点视觉仍保留（由 UI harness 断言模态逻辑）。
- **圆角与 Liquid Glass（继承 r3 修复）**：`AgentMonitorPanelRootView` 以 `RoundedRectangle(cornerRadius: 26, style: .continuous)` 裁剪全部内容；`NSHostingView` layer 设置 clear background、`cornerRadius=26`、continuous `cornerCurve` 与 `masksToBounds=true`。r4 截图中玻璃圆角外无矩形 backing。macOS 26+ 使用真实 `glassEffect(.regular.interactive())`；r3 全屏/角部截图用于圆角外观补充，历史 r1 近景与独立 API 探针保留为折射/玻璃高光证据。
- **outside-click 策略与 monitor（继承 r3）**：`AgentMonitorPanelController` 在面板可见时安装 global mouse-down monitor（left/right/other mouseDown），保留 local event monitor；`AgentMonitorPanelLifecyclePolicy.shouldDismissForGlobalOutsideClick` 忽略面板 frame 内与状态项 6pt padding hit rect 的点击，其余外部点击收起。r4 实测：点击面板内空白保持打开；点击已在前台的 ChatGPT 窗口外部（300,600）后面板关闭、front app 为 ChatGPT；随后左键状态项（1237,13）重新打开面板且 ChatGPT 保持前台，再次点击状态项关闭。
- **历史 r2/r3 行为保留**：fresh install 默认启用监控；显式保存 false 时恢复上游 `NSStatusItem.menu`；OpenUUProxy 子进程（`ren.onekb.openuu.dockproxy.*`）/同进程/OpenUU 激活视为 in-family，使用 `orderFrontRegardless` 保持浮动且不抢 key focus；未改回 `didResignKey` 自动收起。最低版本/降低透明度仍回退真实 `NSVisualEffectView`，锁屏使用不透明隐私遮蔽。
- **Liquid Glass 实现**：macOS 26+ 面板使用 `glassEffect(_:in:)`、`.regular.interactive()` 与 26pt continuous 圆角；根视图默认 7% 自适应轻染色，内部卡片为 42%/68% 半透明表面；降低透明度、锁屏与 macOS 26 以下回退真实 `NSVisualEffectView`/不透明系统窗口背景，源码与独立断言覆盖该分支。

## 仍未验证（`UNVERIFIED` / 需人工）

- 两端均安装 r5 后的自动批准、原生菜单/连接/升级/回滚行为；当前 real dual-end 观察仅覆盖本机 r5 + 远端旧 r4 的人工批准路径，报告保持 `UNVERIFIED`，`MAC1` 未通过。
- global monitor 在未测试应用、窗口类型、多屏/Spaces、权限变化、异常事件顺序或持续点击下的行为；不将本次单机序列外推为全面交互验收。
- 亮/暗高细节壁纸、深色模式、多显示器/刘海/Spaces、不同缩放与色彩配置。
- 降低透明度、增强对比度、减少动态效果真实开关下的截屏与对比度测量。
- VoiceOver、完整键盘 Tab 人工遍历、输入法、状态项右键菜单与未测试应用中的状态项行为。

因此 `GLASS01–GLASS04` 整体仍为 `UNVERIFIED`；r4 的固定尺寸、设置/确认/来源详情可点击与去蓝色焦点框截图只覆盖已记录单机浅色场景，r5 的 UI harness/逻辑断言与真实远控手动批准证据不构成完整视觉/辅助功能、两端 r5 自动批准或正式双机验收通过。
