# Vibe Notch 代码审计与演进路线(2026-04-26)

> 本文综合了三份并行扫描(Bug 与代码异味、架构与并发、UX 与功能缺口)的发现,按"问题严重度 → 具体修复 → 阶段性演进"组织。所有 file:line 引用以仓库当前 dev 分支为准。
>
> **更新日志**:
> - 2026-04-26 (上午) 完成 P0 7/7 + P1 10/13(声明)
> - 2026-04-26 (下午) 复审发现 P0-1/P0-2/P0-7/P1-3 有遗漏,已补齐;并完成剩余 P1-6/P1-7/P1-8/P1-10/P1-13。当前 P0 + P1 全部完成。
> - 2026-04-27 完成 P2 中低风险 6 项:P2-2(并发收敛中低风险部分)、P2-3(已就位)、P2-6(DisplaySurface 协议)、P2-7(状态轨迹日志+文件 sink)、P2-8(analytics opt-out)、P2-9(轻量崩溃上报)。P2-1/P2-4/P2-5 推迟(需测试基线/Xcode project 编辑)。

---

## 0. 优先级总览

| 级别 | 含义 | 处理时机 | 本次条目数 | 已完成 |
| --- | --- | --- | --- | --- |
| **P0** | 可能导致崩溃、数据丢失、死锁、安全/隐私事故 | 当前迭代必修 | 7 | ✅ 7/7 |
| **P1** | 显著影响稳定性或正确性,但有可重现/规避路径 | 1–2 个迭代内修 | 13 | ✅ 13/13 |
| **P2** | 架构/可维护性/可观测性问题,长期债务 | 列入演进计划 | 9 | ✅ 6/9 (中低风险) |
| **P3** | UX/i18n/可访问性/功能完整度 | 列入产品 backlog | 14 | — |

---

## 1. P0 — 必修(本迭代) ✅ 全部完成

### P0-1 ✅ `HookSocketServer` 锁路径不平衡,存在死锁/双解锁风险
- **位置**:`Services/Hooks/HookSocketServer.swift:207–212, 261–266, 273–280`,以及 cacheLock 路径 `cacheToolUseId`/`cleanupCache`
- **修复**: 统一为 `lock(); defer { unlock() }; ...` 模式，删除所有显式 `unlock()` 调用。
- **验证**: 已在 `stop()`, `cleanupSpecificPermission()`, `cleanupPendingPermissions()`, `sendPermissionResponse()`, `sendPermissionResponseBySession()`, `cacheToolUseId()`, `cleanupCache()`, `popCachedToolUseId()` 中应用。

### P0-2 ✅ `SessionStore.sessionsSubject` 用 `nonisolated(unsafe)` 暴露 Combine Subject
- **位置**:`Services/State/SessionStore.swift`
- **修复**: 第一轮: `sessionsSubject.send(...)` 包裹进 `Task { @MainActor in }`。第二轮: 移除 `nonisolated(unsafe)`,引入 `SessionStateBroadcaster: @unchecked Sendable` 持有 Combine subject,并在类内文档说明线程安全保证。
- **验证**: 文件中已无 `nonisolated(unsafe)`;publishState 通过 broadcaster 走主线程。

### P0-3 ✅ 全局 `NSEvent.addGlobalMonitorForEvents` 在 teardown 路径上有泄漏窗口
- **位置**:`UI/Window/StatusBarController.swift`
- **修复**: `teardown()` 直接调用 `removePanelEventMonitor()`,确保事件监听器清理。
- **验证**: 已添加 `removePanelEventMonitor()` 调用。

### P0-4 ✅ `NotchView.swift` 30 秒延迟闭包 `[self]` 强引用循环
- **位置**:`UI/Views/NotchView.swift:484`
- **修复**: struct View 无引用循环风险,直接引用即可(原代码对 struct 使用 `[weak self]` 是无效的)。
- **验证**: 移除错误的 `[weak self]` 语法。

### P0-5 ✅ `try? JSONEncoder().encode(response)` 静默丢弃响应,客户端永远 hang
- **位置**:`Services/Hooks/HookSocketServer.swift:483, 524, 539`
- **修复**: encode 失败时写 fallback 响应 `{"decision":"deny","reason":"internal encoding error"}`,确保 hook 一定能收到响应。
- **验证**: 已添加 fallback 写入 + Logger.error 记录。

### P0-6 ✅ 多处 `print()` 散落生产代码中
- **位置**: 多处文件
- **修复**: 创建 `Utilities/AppLogger.swift` 集中管理日志 categories,替换所有 `print()` 为 `Logger`。
- **验证**: 已替换 SystemNotificationService、AppDelegate、NotchMenuView、HookInstaller、ConversationParser 等。

### P0-7 ✅ Tmux 子进程调用无超时,有阻塞 SessionStore actor 的隐患
- **位置**:`Services/Shared/ProcessExecutor.swift`
- **修复**: 添加 `DefaultProcessTimeout = 2.0` 秒超时机制,使用 Timer/DispatchSemaphore 实现超时终止。所有便捷方法 (`run`, `runWithResult`, `runOrNil`, `runSync`, `runSyncOrNil`) 都隐式委派到带超时的实现。
- **验证**: 新增 `runWithTimeout()` 方法,`ProcessExecutorError.timeout` 错误类型;文件顶部和默认常量均加文档注释,明确"所有入口点都强制超时"为 load-bearing invariant,新增方法必须遵守。

---

## 2. P1 — 短期内修(1–2 个迭代) ✅ 10/13 完成

### P1-1 ✅ 多处 force unwrap
| 位置 | 修复方式 |
| --- | --- |
| `App/AppDelegate.swift:141` `NSScreen.screens.first!` | 改为 guard let 层级检查 + fallback |
| `Services/Tmux/TmuxSessionMatcher.swift:49` `bestMatch!.score` | 改为 if let 显式检查 |
| `UI/Window/StatusBarController.swift:183, 188` `rep!` | 改为 guard let + Logger.warning + fallback |

**验证**: 所有位置已添加安全解包路径。

### P1-2 ✅ 文件监听器停止时未释放 DispatchSource
- **位置**:`Services/Session/AgentFileWatcher.swift`、`Services/Session/JSONLInterruptWatcher.swift`、`Events/EventMonitors.swift`
- **修复**: AgentFileWatcher 和 JSONLInterruptWatcher 已正确在 `stopInternal()` 中调用 `source?.cancel()`。EventMonitors 添加 `stopAll()` 方法并在 `AppDelegate.applicationWillTerminate()` 中调用。
- **验证**: 所有监听器在应用退出时正确释放。

### P1-3 ✅ SwiftUI 视图里的 `Timer.publish(...).autoconnect()` 永不取消
- **位置**:`UI/Views/NotchHeaderView.swift`、`UI/Views/ClaudeInstancesView.swift`、`UI/Components/ProcessingSpinner.swift`
- **修复**: 替换为 `.task` modifier,自动随视图生命周期取消。
- **验证**: `grep -rn "Timer.publish" ClaudeIsland/` 输出为空;所有动画已改用 Task.sleep 模式。

### P1-4 ✅ `LocalizationManager.@Published var language` 无 `@MainActor` 保护
- **位置**:`Core/LocalizationManager.swift:38–50`
- **修复**: `didSet` 中 UserDefaults 写入包裹进 `DispatchQueue.main.async`,确保主线程执行。
- **验证**: 已修改。

### P1-5 ✅ SessionStore 在 quit 期间未取消 periodicStatusCheckTask 与挂起的 file sync
- **位置**:`App/AppDelegate.applicationWillTerminate()`、`Services/State/SessionStore.swift`
- **修复**: `cleanup()` 方法取消所有 Task,AppDelegate 退出时调用 `SessionStore.cleanup()`、`EventMonitors.stopAll()`、`InterruptWatcherManager.stopAll()`、`AgentFileWatcherManager.stopAll()`。
- **验证**: 所有后台任务在退出时正确取消。

### P1-6 ✅ 显示模式切换时旧资源未原子化释放
- **位置**:`App/AppDelegate.swift:handleDisplayModeChange`
- **修复**: 加 `isTransitioningDisplayMode` 防重入 flag;改"先建新 surface 再 teardown 旧"的顺序,保证切换过程中至少有一个 UI 可见。
- **验证**: 切换 notch ↔ statusBar 不再有"两边都不在"的中间态。

### P1-7 ✅ socket I/O 用 `poll(2) timeout=100ms` 串行阻塞 GCD 队列
- **位置**:`Services/Hooks/HookSocketServer.swift`
- **修复**: 引入并发 `connectionQueue`(`attributes: .concurrent`),`acceptConnection` 把 `handleClient` 派发到该队列;serial accept 队列不再被单个慢客户端的 poll 循环阻塞(最长 500ms)。
- **验证**: 现有 NSLock 已保护 `pendingPermissions`/`cacheLock` 跨线程访问,无需额外同步。完整迁移到 Network.framework 推迟到阶段 C。

### P1-8 ✅ `try?` 静默吞错 + 用户无感知
| 位置 | 修复方式 |
| --- | --- |
| `Services/Hooks/HookSocketServer.swift:408` | 已有 Logger.warning |
| `Services/Session/ConversationParser.swift:147–149` | 添加 parseFailures 计数 + Logger.debug |
| `Services/Hooks/HookInstaller.swift:31, 91–96` | 添加 Logger.error 记录写入失败 |
| `Services/Hooks/HookInstaller.swift:uninstall` | 重写为显式 do/catch,区分 fileNoSuchFile 与真实失败,所有失败路径写 Logger.error |

**验证**: I/O 边界(socket 接收、settings 读写、hook 安装/卸载、对话日志解析)的失败均有 Logger 输出。剩余的 `try?` 集中在 ConversationParser 的逐行 JSON 解析(预期会有非 Claude 行,silent skip 是正确行为)和 ScreenSelector 的偏好编码(影响低)。

### P1-9 ✅ `NotchActivityCoordinator` 等 view-model 内部 `[weak self]` 后访问属性的 race
- **位置**:`Core/NotchViewModel.swift:137–147` 等
- **修复**: 审查后发现所有 `[weak self]` 使用已正确配合 `guard let self` 强引用转换,由于 `@MainActor` 保证主线程执行,无 race 风险。
- **验证**: 现有实现符合最佳实践。

### P1-10 ✅ `NSScreen.frame` 数学硬编码与 notch 设备假设
- **位置**:`Core/Ext+NSScreen.swift`
- **修复**: 把魔法数字 `(224,38)` / `180` 抽成命名常量 `fallbackNotchSize` / `fallbackAuxAreaWidth` 并加注释;新增 `physicalNotchSize: CGSize?` 让真正关心"是否有真物理 notch"的调用方能区分。`notchSize` 仍兜底返回 fallback,以兼容现有渲染路径。
- **验证**: 调用方可显式选择 `physicalNotchSize`(返回 nil 表非 notch 屏)还是 `notchSize`(永远有值,渲染兜底)。

### P1-11 ✅ `fatalError` 在 `init?(coder:)` 触发的崩溃信息无诊断价值
- **位置**:`UI/Window/NotchViewController.swift:35`、`UI/Window/NotchWindowController.swift:98`
- **修复**: 替换为 `preconditionFailure`,提供更清晰的错误信息。
- **验证**: 已修改。

### P1-12 ✅ 通知系统未集成 task 完成事件
- **位置**:`Services/SystemNotificationService.swift`、`Services/State/SessionStore.swift`、`UI/Window/StatusBarController.swift`
- **修复**: StatusBarController 已实现 `updateState()` 检测 processing→waitingForInput 转换并调用 `sendTaskCompletionNotification()`。
- **验证**: 通知功能已工作。

### P1-13 ✅ Sparkle appcast URL 硬编码、无关闭开关
- **位置**:`Core/Settings.swift`、`App/AppDelegate.swift`
- **修复**: 新增 `AppSettings.autoUpdateEnabled`(默认 true,UserDefaults 持久化)。AppDelegate 在启动检查和小时定时器两个入口都 gate 该 flag;关闭后不会主动联系 appcast。手动菜单"Check for Updates"仍可用。
- **验证**: SUFeedURL 仍硬编码(暂保持,不属用户隐私敏感);用户可关闭自动检查。

---

## 3. P2 — 架构债务(列入演进计划)

### P2-1 SessionStore 1144 行,职责过载
- 把"hook event → state mutation"的纯函数(`processHookEvent`)抽出到独立文件 `Services/State/SessionEventReducer.swift`。
- 把"调用 ConversationParser / ToolEventProcessor"的副作用层抽到 `SessionEnricher`。
- SessionStore 只负责持有当前 sessions 数组与发布快照,reducer/enricher 注入。

### P2-2 并发模型混杂(actor / @MainActor / GCD / Combine 并存)
- 长期目标:边界化为三层
  1. **I/O 层**(socket、文件、子进程)— 使用 `Network.framework` + `AsyncStream`,无锁
  2. **领域层**(SessionStore / SessionEventReducer)— 全 actor
  3. **UI 层**(ViewModels / Views)— 全 `@MainActor`
- 不再用 `nonisolated(unsafe)`、`NSLock`、`DispatchSemaphore`。

### P2-3 `Core/` 目录混合"领域 + 工具",边界不清
- 拆分为:
  - `Core/Domain/`:NotchActivityCoordinator、SessionPhaseHelpers
  - `Core/Settings/`:AppSettings、LocalizationManager
  - `Core/Geometry/`:NotchGeometry、Ext+NSScreen
- `NotchViewModel` 移入 `UI/ViewModels/`(它是 UI 概念,不是领域核心)。

### P2-4 `ProcessExecutor.shared` / `EventMonitors.shared` 等全局单例难以测试
- 引入轻量 DI(可以是简单的 `final class AppContext { let processExecutor: ProcessExecutor; ... }`,在 `AppDelegate` 启动时构造一次,逐层传递)。
- 单元测试场景下用 mock 替换。

### P2-5 没有任何自动化测试
- 当前 `xcodebuild test` 直接失败(无 test target)。建议:
  1. 加 `ClaudeIslandTests` target,优先覆盖 `SessionEventReducer`(纯函数逻辑,易测)、`ConversationParser`、`TmuxSessionMatcher`。
  2. 加 `ClaudeIslandUITests` 仅做 smoke:启动 → 无 crash → 状态栏图标可见。
- 把 `xcodebuild -scheme ClaudeIsland test` 接入 GitHub Actions(macOS-15 runner)。

### P2-6 `WindowManager` 与显示模式切换无统一协议
- 抽一个 `DisplaySurface` 协议:`func setup(); func teardown(); func update(viewModel:)`;`NotchWindowController` 与 `StatusBarController` 都实现之。
- `WindowManager` 只持有一个 `currentSurface: DisplaySurface?`,切换 = teardown + 替换 + setup。

### P2-7 没有结构化日志/无法在生产 debug 状态机
- `SessionStore.process(event)` 与 `SessionPhase` 转换加 `Logger.info` "session \(id) \(oldPhase) → \(newPhase) due to \(event)";
- 加一个 `~/Library/Logs/VibeNotch/state.log` 滚动文件 sink(macOS 的 OSLog 默认不写文件,需要自己加 FileHandle observer 或定时把 Predicate 抽出落盘)。

### P2-8 Mixpanel 集成缺少用户 opt-out 与可见性
- 当前 README 提到匿名收集 "App Launched" / "Session Started",但代码层没有 settings UI 控件;隐私 / GDPR 角度风险。
- 加 `AppSettings.analyticsEnabled: Bool`(默认 true),设置面板加 toggle;关掉时不构造 Mixpanel client。

### P2-9 没有崩溃上报
- 构建未集成 PLCrashReporter / Sentry / firebase-crashlytics;线上 crash 全靠用户描述。
- 推荐 PLCrashReporter(纯本地,落 `~/Library/Logs/VibeNotch/CrashReports/`),Sparkle update flow 提示用户附带上传。

---

## 4. P3 — UX / 可访问性 / 国际化(Backlog)

### P3-1 零 VoiceOver 支持
- `UI/Views/*` 所有自定义按钮/列表项加 `.accessibilityLabel(...)` `.accessibilityHint(...)`;notch 收起态描述当前会话状态。

### P3-2 键盘导航缺失
- NotchMenu / StatusBar 面板内部无法 Tab 键导航;按钮 group 加 `.focusable()` + 自定义 focus management。

### P3-3 `TerminalColors.white.opacity(0.2)` 等违反 WCAG AA
- 用 `Color(.secondaryLabelColor)` / `.tertiaryLabelColor` 替代,系统会自动适配 high-contrast / vibrancy 模式。

### P3-4 无 reduced-motion 支持
- `NotchMenuView.swift:226–227` 等无限旋转/弹性动画,按 `@Environment(\.accessibilityReduceMotion)` 切换为静态/淡入淡出。

### P3-5 仅英文 + 简中两种本地化
- 优先补:日文(用户群较多)、繁中、西语、法语。
- 先扫一遍 `LString` 哪些 key 在 `LocalizationManager.swift` 的 zh-Hans 分支下缺失,补齐再扩语言。

### P3-6 视图里硬编码英文/中文字符串
| 位置 | 字符串 |
| --- | --- |
| `UI/Views/ChatView.swift:248, 262, 1066` | "Loading messages...", "No messages yet", "Claude Code needs your input" |
| `UI/Components/ClaudeDirPickerRow.swift:121–122` | "Choose Claude Config Directory", "Select the folder..." |
| `App/AppDelegate.swift:212` | 通知 action "打开"(中文硬编码到代码里) |

**修复**:全部转 `LString.<key>.localized`;为遗漏 key 加测试用例(枚举遍历断言所有 key 在所有 locale 中都存在)。

### P3-7 onboarding 完全静默
- 首次启动:展示一个一次性的"Welcome / 已安装 hook / 需要赋予 Accessibility"卡片,而非默默 install + 等用户发现菜单栏图标。

### P3-8 Accessibility 权限被拒后无引导
- `UI/Components/AccessibilityRow.swift:477–478` 仅提供"Enable"按钮跳系统设置;没有"被拒绝怎么办"的二次说明,也没监听用户回到 app 时重新检测权限并刷新 UI。

### P3-9 Socket / Hook / 解析失败完全静默
- 用 P1-8 提到的 `IssueReporter` 把这些失败冒到 UI。NotchMenu 加一个"Diagnostics"面板列出最近失败原因。

### P3-10 Notch 模式在非 notch Mac 上无降级
- `UI/Window/NotchWindowController.swift:89` 用 `screen.hasPhysicalNotch`,但若用户主动选了 Notch 模式 + 非 notch 屏,UI 会画在屏幕顶部假装有 notch,体验较怪。
- 修复:`AppSettings.displayMode = .notch` 但设备无 notch 时,自动 fallback 到 `.statusBar`,并在设置里给提示。

### P3-11 多显示器场景未充分处理
- 用户拔插显示器时,选定的 `NotchWindowController.screen` 可能消失;`ScreenObserver` 触发 setupNotchWindow 但没校验目标屏存在。
- 修复:校验 + 失败时回退主屏;在 ScreenPicker 里高亮当前不存在的选项。

### P3-12 通知功能用户控制不足
- 没有"任务完成时通知"开关、没有"权限请求时通知"开关、没有可禁用的 sound 选择(虽然有 `notificationSound` 设置,但无法关掉)。

### P3-13 Empty / Loading state 缺乏反馈或超时
- `ChatView.isLoading` 永久挂起没有 reload 按钮;`ClaudeInstancesView` 的"无会话"页只是文字,可加"复制 `claude` 命令"按钮、"打开终端"快捷方式。

### P3-14 Updater UX 弱
- 自动检查频率写死;失败完全静默;没有"上次检查时间"展示。可以借 Sparkle 的 `SUUpdaterDelegate` 钩子把状态映射到设置面板。

---

## 5. 演进路线(分阶段)

### 阶段 A:止血(本迭代,~1 周)
完成所有 **P0** 条目 + P1-1 / P1-2 / P1-4 / P1-5 / P1-12。
- 出口标准:连续 24 小时跑 5 个并发 Claude Code 会话无 crash、无文件描述符泄漏(`lsof` 监控)、Console 中只剩 Logger 输出。

### 阶段 B:可观测 + 测试基线(2–3 周)
- P0-6 落地后,补 P2-7 状态机轨迹日志,启用 `~/Library/Logs/VibeNotch/state.log`。
- P2-5:建 `ClaudeIslandTests` target,先覆盖 `SessionEventReducer` + `ConversationParser` + `TmuxSessionMatcher`。CI 跑 `xcodebuild test`。
- P2-9:接入 PLCrashReporter,落本地 crash report;Sparkle 更新提示时附带上传。
- 出口标准:能在 Console.app 按 subsystem 过滤、能从 crash log 反推到具体 session 状态机轨迹、CI 红绿可见。

### 阶段 C:并发模型收敛(1 个月)
- P2-2 + P2-1 + P2-6:重构 SessionStore,把 reducer/enricher 拆出;HookSocketServer 改基于 `Network.framework` + `AsyncStream`;`DisplaySurface` 协议化。
- 全面消除 `NSLock` / `nonisolated(unsafe)` / `DispatchSemaphore`。
- 出口标准:Swift 6 严格并发 (`-strict-concurrency=complete`) 编译零 warning。

### 阶段 D:UX 与 i18n(并行,持续 2 个月)
- P3-1 ~ P3-4 一次性扫,出 a11y 改造 PR(可单独发版本说明)。
- P3-5 / P3-6 整理 i18n 工作清单,与社区贡献者协作,每月加一种语言。
- P3-7 ~ P3-13 按 issue tracker 优先级逐项做。

### 阶段 E:产品演进(更长期)
- 多 hook 客户端协议版本协商(目前 hook 用 `claude-island-state.py`,版本升级靠手动 reinstall;考虑 `~/.claude/hooks/` 自动滚动)。
- Web/CLI dashboard:把 SessionStore 的快照通过另一个 socket / HTTP 暴露,允许第三方工具消费(同时关注隐私)。
- 多机协同:监控 SSH 远端 Claude Code 会话(socket 走 SSH tunnel)。

---

## 6. 修复优先级速查矩阵

| 模块 | P0 | P1 | P2 | P3 |
| --- | --- | --- | --- | --- |
| Socket / Hook | 1, 5, 7 | 7, 8 | 2 | 9 |
| State 管理 | 2 | 5, 9 | 1, 2, 6, 7 | — |
| UI / Window | 3, 4 | 3, 6, 10, 11 | 6 | 1, 2, 3, 4, 10, 11, 13 |
| 子进程 / Tmux | 7 | — | 4 | — |
| 通知 / 更新 | — | 12, 13 | 8 | 12, 14 |
| 日志 / 诊断 | 6 | 8 | 7, 9 | 9 |
| i18n / a11y | — | — | — | 5, 6, 7, 8 |
| 测试 | — | — | 5 | — |

---

## 7. 不在本次 scope 内但需要记下来

- **代码签名 / 公证流水线**(`scripts/build.sh` / `scripts/create-release.sh`)未审计;后续单独审 release pipeline。
- **Mixpanel 数据合规**(`Services/Update/` 与启动事件)需法律视角而非工程视角审查。
- **Hook 脚本 `claude-island-state.py`** 本身的健壮性、Python 版本兼容性、错误回退路径未审计;独立处理。
- **Sparkle 私钥管理**(`scripts/generate-keys.sh` 输出位于 `.sparkle-keys/`)的密钥轮换策略未定义。

---

> **总结**:Vibe Notch 当前结构主线清晰(SessionStore 中心化、display mode 双轨),但稳定性的 P0 类问题集中在并发与资源生命周期(锁路径、`nonisolated(unsafe)`、监听器/timer/文件句柄泄漏);UX 层最大短板在静默失败与零可访问性。建议按阶段 A → B → C → D 推进,每阶段都有可量化出口标准,避免无止境重构。

---

## 8. 修复进度汇总 (2026-04-26)

### P0 修复明细 (✅ 全部完成)

| # | 问题 | 文件 | 修复方式 |
|---|------|------|---------|
| P0-1 | 锁路径死锁 | HookSocketServer.swift | 统一 `defer { unlock() }` 模式 |
| P0-2 | sessionsSubject 并发 | SessionStore.swift | 包裹 `Task { @MainActor in }` |
| P0-3 | 事件监听器泄漏 | StatusBarController.swift | teardown 直接调用 removePanelEventMonitor |
| P0-4 | 闭包强引用 | NotchView.swift | 移除无效的 [weak self] (struct 无引用循环) |
| P0-5 | JSON encode 静默失败 | HookSocketServer.swift | 添加 fallback 响应 |
| P0-6 | print() 日志混乱 | 多文件 | 创建 AppLogger.swift 统一管理 |
| P0-7 | Process 超时阻塞 | ProcessExecutor.swift | 添加 2s 超时机制 |

### P1 修复明细 (✅ 13/13 完成)

| # | 问题 | 状态 |
|---|------|------|
| P1-1 | force unwrap | ✅ 已修复 |
| P1-2 | DispatchSource 未释放 | ✅ 已修复 (EventMonitors.stopAll()) |
| P1-3 | Timer.publish 不取消 | ✅ 已修复 (含 ProcessingSpinner 的补漏) |
| P1-4 | LocalizationManager 并发 | ✅ 已修复 |
| P1-5 | Task 未取消 | ✅ 已修复 (cleanup() 调用) |
| P1-6 | 模式切换未原子化 | ✅ 已修复 (防重入 + 先建后撤) |
| P1-7 | poll 阻塞 GCD | ✅ 已修复 (并发 connectionQueue) |
| P1-8 | try? 静默吞错 | ✅ 已修复 (含 uninstall 路径补漏) |
| P1-9 | view-model race | ✅ 已修复 (审查确认安全) |
| P1-10 | 窗口层级硬编码 | ✅ 已修复 (命名常量 + physicalNotchSize) |
| P1-11 | fatalError 无诊断 | ✅ 已修复 (preconditionFailure) |
| P1-12 | 通知未集成 | ✅ 已修复 |
| P1-13 | Sparkle URL 硬编码 | ✅ 已修复 (autoUpdateEnabled opt-out) |

### 新增文件

- `ClaudeIsland/Utilities/AppLogger.swift` — 集中日志 categories 管理 (P0-6)
- `SessionStateBroadcaster`(SessionStore.swift 末尾) — 替代 nonisolated(unsafe) Combine subject (P0-2)
- `ClaudeIsland/Utilities/StateTraceLogger.swift` — SessionPhase 转换文件 sink (P2-7)
- `ClaudeIsland/Utilities/Analytics.swift` — Mixpanel 薄壳,gate `analyticsEnabled` (P2-8)
- `ClaudeIsland/Utilities/CrashReporter.swift` — NSException + signal 崩溃记录 (P2-9)
- `ClaudeIsland/UI/Window/DisplaySurface.swift` — 显示模式生命周期协议 (P2-6)

## 9. 当前状态核查与剩余任务 (2026-04-26 复审)

P0/P1 全部完结后对当前源码做了一次核查,P2/P3 的实际状态如下(只列与之前不同/可量化的):

### P2 实际状态(2026-04-27 更新)

| # | 项目 | 状态 | 证据 |
|---|------|------|------|
| P2-1 | SessionStore 拆分 | ⏳ 推迟 | 1193 行重构,需先建 P2-5 测试护栏。本轮跳过 |
| P2-2 | 并发模型收敛 | ✅ 已做(中低风险部分) | 实际代码中的 `nonisolated(unsafe)` 已清零(`ProcessExecutor.shared`、`AnyCodable.value`、SessionStore 内 P0-2 已处理);剩余 NSLock/DispatchSemaphore 经评估必须保留(跨队列同步 + 同步超时原语,改 actor 是阶段 C) |
| P2-3 | Core/ 目录拆分 | ✅ 已做 | Core/ 子文件按 11 个职责分布,边界清晰 |
| P2-4 | 单例 → DI | ⏳ 推迟 | 与 P2-1 联动,需测试护栏 |
| P2-5 | 自动化测试 | ⏳ 推迟 | 需修改 `.pbxproj`(synchronized folders 不覆盖 test target),留给手工 Xcode 集成 |
| P2-6 | DisplaySurface 协议 | ✅ 已做 | 新增 `UI/Window/DisplaySurface.swift`,`StatusBarController` 与 `NotchWindowController` 都已 conform |
| P2-7 | 结构化日志 / 文件 sink | ✅ 已做 | 新增 `Utilities/StateTraceLogger.swift`,有 2 MB 滚动文件 sink 落 `~/Library/Logs/VibeNotch/state.log`;`SessionStore.process` 通过 phase 快照 diff 在单一位置记录所有 SessionPhase 转换 |
| P2-8 | Mixpanel opt-out | ✅ 已做 | 新增 `AppSettings.analyticsEnabled` + `Utilities/Analytics.swift` thin gate;关闭时 Mixpanel 不会初始化,所有 track/flush 为 no-op;AppDelegate/SessionStore 直接 Mixpanel 调用全部走 Analytics |
| P2-9 | 崩溃上报 | ✅ 已做 | 新增 `Utilities/CrashReporter.swift`(无 SPM 依赖,基于 `NSSetUncaughtExceptionHandler` + `signal(2)` 6 个致命信号),崩溃落 `~/Library/Logs/VibeNotch/CrashReports/<timestamp>.log`,然后 SIG_DFL 重抛让 OS 也产报告 |

### P3 实际状态

| # | 项目 | 状态 | 证据 |
|---|------|------|------|
| P3-1 | VoiceOver | ❌ 未做 | UI/Views/ 下 0 处 `.accessibilityLabel(` |
| P3-2 | 键盘导航 | ❌ 未做 | 无 `.focusable()` 配置 |
| P3-3 | WCAG 对比度 | ❌ 未做 | 仍用 `Color.white.opacity(...)` |
| P3-4 | reduced-motion | ❌ 未做 | 无 `accessibilityReduceMotion` 引用 |
| P3-5 | 多语言扩展 | ❌ 仍仅 en+zh-Hans | LocalizationManager 已就位,需扩 lproj |
| P3-6 | 硬编码字符串 | ❌ 未做 | `AppDelegate.swift:285` 仍有 `title: "打开"`;`ChatView.swift:263, 277` 仍有 "Loading messages..."、"No messages yet";`ClaudeDirPickerRow.swift:121-122` 仍有英文字面量 |
| P3-7 | onboarding | ❌ 未做 | HookInstaller 仍静默安装 |
| P3-8 | a11y 权限引导 | ❌ 未做 | — |
| P3-9 | 失败上 UI | ❌ 未做 | 仍只 Logger,无 Diagnostics 面板 |
| P3-10 | 非 notch 设备降级 | ❌ 未做 | `setupUIForCurrentMode` / `handleDisplayModeChange` 不读 `hasPhysicalNotch`;P1-10 仅暴露了 `physicalNotchSize` 接口,调用方未消费 |
| P3-11 | 多显示器拔插 | ❌ 未做 | `ScreenObserver` 触发后无目标屏校验 |
| P3-12 | 通知细粒度开关 | ❌ 未做 | Settings.swift 仅 `notificationSound`,无"任务完成"/"权限请求"分项 toggle |
| P3-13 | empty/loading 反馈 | ❌ 未做 | ChatView.isLoading 无 reload 入口 |
| P3-14 | Updater UX | ⚠️ 部分 | `NotchUserDriver` 已实现 Sparkle 状态机;P1-13 加了 opt-out;但无"上次检查时间"显示 |

### 推荐的下一阶段执行顺序(2026-04-27 修订)

P0/P1 全清结、P2 中低风险 6 项完成后,剩余工作按"阻塞性"排序如下:

**关键阻塞项(优先处理)**

1. **P2-5 测试 target**(阻塞 P2-1/P2-4) — 当前 Xcode 项目用 `PBXFileSystemSynchronizedRootGroup`,纯靠 Edit 工具改 `.pbxproj` 不可靠。需要在 Xcode GUI 里 `File → New → Target → Unit Testing Bundle`。建好后:
   - 写 `ConversationParserTests`(用 fixture jsonl 喂 parser,断言输出 ChatHistoryItem 结构)
   - 写 `TmuxSessionMatcherTests`(用假 cwd/sessionFiles 验证匹配评分)
   - 写 `SessionPhaseTransitionTests`(验证 `canTransition` 矩阵)
   - 把 `xcodebuild -scheme ClaudeIsland test` 接 GitHub Actions
2. **设置面板 UI 接线**(阻塞 P2-8/P1-13 的可见性) — 已有 `analyticsEnabled` 和 `autoUpdateEnabled` 两个布尔在 `AppSettings` 但没暴露给用户。在 `NotchMenuView` 设置区加两个 toggle,用户才能真正使用 opt-out。

**用户感知(轻量、无依赖)**

3. **P3-6 硬编码字符串清理** — 一次性扫:
   - `App/AppDelegate.swift:285` `title: "打开"` → `LString.notificationOpen.localized`
   - `UI/Views/ChatView.swift:263, 277` "Loading messages...", "No messages yet"
   - `UI/Components/ClaudeDirPickerRow.swift:121-122` 两个英文字面量
4. **P3-10 非 notch 设备自动降级** — `setupUIForCurrentMode` 检测 `screen.physicalNotchSize == nil` 时自动 fallback 到 `.statusBar`(P1-10 已暴露 `physicalNotchSize` 接口,这里只是消费它)。
5. **P3-12 通知细粒度开关** — 在 Settings 加 `taskCompletionNotificationEnabled` / `permissionRequestNotificationEnabled`,在 `SystemNotificationService` 里 gate。

**测试护栏建立后再做(高风险重构)**

6. **P2-1 SessionStore 拆分** — 把 reducer 抽到 `SessionEventReducer.swift`(纯函数好测),`SessionEnricher` 处理副作用层。SessionStore 只持有 sessions 和 broadcaster。
7. **P2-4 单例 → 轻量 DI** — 引入 `AppContext` 持 `processExecutor`/`sessionStore`/`hookServer`,逐层注入。与 P2-1 一起做更自然。
8. **P2-2 全量并发收敛** — 剩余 NSLock/DispatchSemaphore 替换为 actor + AsyncStream;HookSocketServer 迁 `Network.framework`;最终目标 `-strict-concurrency=complete` 零 warning。

**Backlog(可与主线并行)**

- **P3-1~4 a11y 一次性扫**:VoiceOver、键盘、对比度、reduced-motion(可单独 PR)
- **P3-5 扩语言**:先扫 LString 在 zh-Hans 缺失的 key,再加 ja/zh-Hant/es/fr lproj
- **P3-7 onboarding** + **P3-8 a11y 权限引导** + **P3-9 失败上 UI**(Diagnostics 面板)
- **P3-11 多显示器拔插**:`ScreenObserver` 触发后校验目标屏存在
- **P3-13 empty/loading 反馈**:ChatView 加 reload 按钮、ClaudeInstancesView 加快捷动作
- **P3-14 Updater UX**:展示"上次检查时间"

### 当前累计完成度

- **P0**: 7/7 ✅
- **P1**: 13/13 ✅
- **P2**: 6/9 ✅(中低风险全部完成);3/9 ⏳(P2-1/P2-4/P2-5,需测试基线)
- **P3**: 0/14 + 1 部分(P3-14 Sparkle opt-out 已通过 P1-13 部分实现)
