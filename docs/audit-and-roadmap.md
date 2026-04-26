# Vibe Notch 代码审计与演进路线(2026-04-26)

> 本文综合了三份并行扫描(Bug 与代码异味、架构与并发、UX 与功能缺口)的发现,按"问题严重度 → 具体修复 → 阶段性演进"组织。所有 file:line 引用以仓库当前 dev 分支为准。
>
> 阅读顺序建议:1) 先看《优先级总览》定位风险;2) 按 P0 → P3 顺序处理具体条目;3) 末尾的演进路线给出多迭代节奏。

---

## 0. 优先级总览

| 级别 | 含义 | 处理时机 | 本次条目数 |
| --- | --- | --- | --- |
| **P0** | 可能导致崩溃、数据丢失、死锁、安全/隐私事故 | 当前迭代必修 | 7 |
| **P1** | 显著影响稳定性或正确性,但有可重现/规避路径 | 1–2 个迭代内修 | 13 |
| **P2** | 架构/可维护性/可观测性问题,长期债务 | 列入演进计划 | 9 |
| **P3** | UX/i18n/可访问性/功能完整度 | 列入产品 backlog | 14 |

---

## 1. P0 — 必修(本迭代)

### P0-1 `HookSocketServer` 锁路径不平衡,存在死锁/双解锁风险
- **位置**:`Services/Hooks/HookSocketServer.swift:207–212, 261–266, 273–280`
- **现象**:`pendingPermissions` 字典的访问混用 `defer { unlock() }` 与显式 `unlock()`;其中第 263 行在 `unlock()` **之前** 提前 return,锁仍被持有就退出。当下一个请求到达时获取该锁,直接死锁;此外不同分支再次调用 `unlock()` 形成双解锁(NSLock 双解锁会触发 abort)。
- **修复**:统一为 `lock(); defer { unlock() }; ...` 的模式,删除所有显式 `unlock()` 调用。或更彻底:把 `pendingPermissions` 移入一个 `actor`,完全消除锁。
- **验证**:压测同时打开 5 个 Claude Code 会话并连续触发 PermissionRequest,确认无 hang。

### P0-2 `SessionStore.sessionsSubject` 用 `nonisolated(unsafe)` 暴露 Combine Subject
- **位置**:`Services/State/SessionStore.swift`
- **现象**:`SessionStore` 是 actor,但 `CurrentValueSubject` 不 `Sendable`,通过 `nonisolated(unsafe)` 在 actor 之外被多线程读写;一旦有非主线程订阅或调用 `send()`,数据竞争未定义。
- **修复(短期)**:把 `sessionsSubject.send(...)` 全部包裹进 `MainActor.run { ... }`,并禁止 actor 外部直接访问该 subject;对外只暴露 `var sessions: [SessionState] async { get }` 与 `AsyncStream`/`AsyncChannel` 形式的事件流。
- **修复(根治)**:把 `sessionsSubject` 改为存于一个 `@MainActor` 包装类,SessionStore 用 `await uiBridge.publish(snapshot)` 的方式跨边界推送。

### P0-3 全局 `NSEvent.addGlobalMonitorForEvents` 在 teardown 路径上有泄漏窗口
- **位置**:`UI/Window/StatusBarController.swift`(`panelEventMonitor` 字段)
- **现象**:仅在 `hidePanel()` 中清理 panelEventMonitor;若 app 因任何路径(crash/quit-without-hide)直接 teardown,系统级全局监听器仍挂在 launchd 派生的进程上下文里直到进程退出 —— 多次 mode 切换会累计多份回调。
- **修复**:`teardown()` 调用 `removePanelEventMonitor()`(目前的 `hidePanel()` 内部已有,但 `teardown()` 没有保证 panel 处于显示态,因此要单独再调用一次)。
- **顺手**:同样的模式核查 `Core/EventMonitors.swift`(全局事件监听的总阀门)的所有 owner 类型,确保全部走 `defer/deinit` 清理。

### P0-4 `NotchView.swift` 30 秒延迟闭包 `[self]` 强引用循环
- **位置**:`UI/Views/NotchView.swift:484`
- **现象**:`DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [self] in ... }` 显式 `[self]` 而非 `[weak self]`;若 30 秒内 view 被 dealloc,闭包持有的 self 会延长其生命周期到 30 秒后,期间任何状态都已悬挂;最坏情况是访问已 detach 的 viewModel 触发 EXC_BAD_ACCESS。
- **修复**:`[weak self]` + `guard let self else { return }`。

### P0-5 `try? JSONEncoder().encode(response)` 静默丢弃响应,客户端永远 hang
- **位置**:`Services/Hooks/HookSocketServer.swift:483, 524, 539`
- **现象**:权限请求响应/错误响应通过 socket 写回 hook 进程;若 encode 失败(永远不会失败的 case 仍要兜底),`guard ... else { return }` 直接放弃,hook 那端的 Python 进程会一直阻塞读 socket,Claude Code 看上去就是"卡住了"。
- **修复**:encode 失败时写一条最小可用的 fallback 响应(例如 `b'{"decision":"deny","reason":"internal error"}\n'`)再 return,确保 hook 一定能 read 到完整一行。同时把失败本身用 `Logger` 记录下来。

### P0-6 多处 `print()` 散落生产代码中
- **位置**:`Services/SystemNotificationService.swift:45, 49, 52, 54, 64, 66, 84, 85, 97, 99, 120` 等;`AppDelegate.swift` 部分启动路径
- **现象**:`print()` 在生产构建中走 stderr,既不进 Console.app、也不能按级别过滤,且会在用户侧 `Console` 里以"无来源"形式出现,看起来像 noise。
- **修复**:全部替换成 `import os.log` 的 `Logger(subsystem: "com.numbero.ClaudeIsland", category: "<area>")`。`SessionStore` 与 `HookSocketServer` 已经用 Logger,可直接复用 subsystem 字符串,新增 category 区分模块。
- **顺手**:加一个 `Utilities/AppLogger.swift` 集中所有 category 常量,杜绝随手 `print`。

### P0-7 Tmux 子进程调用无超时,有阻塞 SessionStore actor 的隐患
- **位置**:`Services/Tmux/TmuxController.swift`、`Services/Shared/ProcessExecutor.swift`、`Services/Shared/ProcessTreeBuilder.swift`(被 `SessionStore.processHookEvent` 内联调用)
- **现象**:`tmux list-panes` / `ps`-like 探测同步执行;若 SSH session 死掉、tmux 服务器 hang、僵尸子进程未回收,actor 会被卡住,所有后续 hook 事件全部排队。
- **修复**:把所有 `Process.run` 包成带超时的 wrapper(`DispatchSemaphore.wait(timeout:)` 或 `Task { try await ... }` + `Task.timeout(2.0)`);超时即 `terminate()` 并返回空结果。
- **顺手**:把 `ProcessExecutor.shared` 改成可注入的依赖,便于将来 mock。

---

## 2. P1 — 短期内修(1–2 个迭代)

### P1-1 多处 force unwrap
| 位置 | 风险 |
| --- | --- |
| `App/AppDelegate.swift:141` `NSScreen.screens.first!` | 笔记本盖合 + 外接显示器拔出瞬间数组可能为空 |
| `Services/Tmux/TmuxSessionMatcher.swift:49` `bestMatch!.score` | 在 nil-check 与解包之间存在窗口 |
| `UI/Window/StatusBarController.swift:183, 188` `rep!` | `bitmapImageRepForCachingDisplay` 在低内存下可能返回 nil |

**修复**:逐个换成 `guard let / if let`,失败路径用 Logger 记录并合理回退(例如 status icon 渲染失败用纯文本备选)。

### P1-2 文件监听器停止时未释放 DispatchSource
- **位置**:`Services/Session/AgentFileWatcher.swift`、`Services/Session/JSONLInterruptWatcher.swift`(被 `InterruptWatcherManager` 管理)
- **现象**:`InterruptWatcherManager.stopWatching()` 仅从字典移除引用,未调用 watcher 的 `stop()`;DispatchSource 没有 `cancel()`,文件描述符不释放。长时间运行后会撞 ulimit。
- **修复**:让 watcher 实现 `deinit { source?.cancel(); handle?.close() }`,并要求 manager 显式调用 `stop()` 之后再移除引用。

### P1-3 SwiftUI 视图里的 `Timer.publish(...).autoconnect()` 永不取消
- **位置**:`UI/Views/NotchHeaderView.swift:19`、`UI/Views/ClaudeInstancesView.swift:135`、`UI/Views/ChatView.swift:652`
- **现象**:autoconnect 的 publisher 只在 view 被订阅时才连接,但 SwiftUI 的 `.onReceive` 在视图重建时不会自动断开旧 publisher;频繁切换 view 会累积 timer。
- **修复**:把 timer 提到 `@StateObject` 的 ViewModel 里,显式 `Cancellable` 在 `deinit` 取消;或者用 `.task { for await _ in TimelineSchedule.periodic(...) { ... } }` SwiftUI 风格。

### P1-4 `LocalizationManager.@Published var language` 无 `@MainActor` 保护
- **位置**:`Core/LocalizationManager.swift:38–50`
- **现象**:`@Published` setter 可能从任何线程调用,SwiftUI 订阅在主线程接收,违反 `@Published` 的"在订阅同线程发布"约定,UI 偶发刷新错乱或 crash。
- **修复**:类标 `@MainActor`(`LocalizationManager` 是 UI 单例,合理),所有外部 set 强制走主线程。

### P1-5 SessionStore 在 quit 期间未取消 periodicStatusCheckTask 与挂起的 file sync
- **位置**:`App/AppDelegate.applicationWillTerminate()`、`Services/State/SessionStore.swift`
- **现象**:long-running `Task` 在 app quit 时未被 cancel,可能阻塞 graceful shutdown 数秒;启动器看上去"app 退不掉"。
- **修复**:`SessionStore.cleanup() async` 显式 cancel 所有 child task;`applicationWillTerminate` 调用之并 `await` 一个最多 1s 的 deadline。

### P1-6 显示模式切换时旧资源未原子化释放
- **位置**:`App/AppDelegate.swift`(handleSettings 变化路径)、`Services/Window/WindowManager.swift`
- **现象**:Notch → StatusBar 切换瞬间,若同步发生 screen change,可能 `setupNotchWindow()` 与 `hideNotchWindow()` 交错;此外 `EventMonitors.shared` 的全局监听在 StatusBar 模式下并不需要,但仍在跑。
- **修复**:抽一个 `DisplayModeCoordinator`,负责"先 teardown 旧模式,再 setup 新模式",中间禁用 ScreenObserver。EventMonitors 加 `setActive(_ active: Bool)`,StatusBar 模式下设 false。

### P1-7 socket I/O 用 `poll(2) timeout=100ms` 串行阻塞 GCD 队列
- **位置**:`Services/Hooks/HookSocketServer.swift:376–400`
- **现象**:在 GCD 队列里跑同步 `poll`;并发客户端多时,该队列变成串行瓶颈,主线程经由 GCD 的隐式 hop 也可能受牵连。
- **修复**:把 socket 接受循环改成 `DispatchSourceRead`(读就绪驱动)或基于 `Network.framework` 的 `NWListener`/`NWConnection`,本质上让内核做事件多路复用。

### P1-8 `try?` 静默吞错 + 用户无感知
| 位置 | 错误 |
| --- | --- |
| `Services/Hooks/HookSocketServer.swift:408` | hook event JSON decode 失败 |
| `Services/Session/ConversationParser.swift:147–149` | JSONL 行解析失败,直接 continue |
| `Services/Hooks/HookInstaller.swift:31, 91–96` | settings.json 写入失败 |

**修复**:全部改为捕获 + Logger.error 记录;入口侧引入一个 `IssueReporter`,把"配置失败"这类用户层问题冒泡到 UI(例如 NotchMenuView 加红色感叹号 + 详情面板)。

### P1-9 `NotchActivityCoordinator` 等 view-model 内部 `[weak self]` 后访问属性的 race
- **位置**:`Core/NotchViewModel.swift:137–147` 等
- **现象**:`[weak self]` 之后 `self?.property = ...` 在跨 actor 的 closure 里,不能保证读取/写入的原子性;若闭包派发在非主线程,@Published 触发 UI 更新进入未定义路径。
- **修复**:对 `NotchViewModel` 整体标 `@MainActor`,所有 closure 写法改为 `Task { @MainActor [weak self] in ... }`。

### P1-10 `NSScreen.frame` 数学硬编码与 notch 设备假设
- **位置**:`UI/Window/NotchWindow.swift:50` `level = .mainMenu + 3`、`Core/NotchGeometry.swift`
- **现象**:`NSWindow.Level + Int` 是合法但不公开稳定的算术;另外 NotchGeometry 的若干硬编码偏移量在新 Mac 型号(notch 高度变化)上可能失准。
- **修复**:把 `mainMenu + 3` 抽成命名常量(`StatusBarPanel` 已经有 `mainMenu + 1`,统一管理避免冲突);notch 几何参数从 `screen.safeAreaInsets`、`screen.auxiliaryTopLeftArea/auxiliaryTopRightArea` 推导(`Core/Ext+NSScreen.swift` 已有部分逻辑,扩展之)。

### P1-11 `fatalError` 在 `init?(coder:)` 触发的崩溃信息无诊断价值
- **位置**:`UI/Window/NotchViewController.swift:35`、`UI/Window/NotchWindowController.swift:98`
- **现象**:若有人误用 storyboard/Interface Builder 实例化,直接 fatalError,生产 crash log 看不到调用栈外的上下文。
- **修复**:替换成 `preconditionFailure("\(Self.self) does not support coder-based initialization; use init() instead.")`,至少给出类型名。

### P1-12 通知系统未集成 task 完成事件
- **位置**:`Services/SystemNotificationService.swift`、`Services/State/SessionStore.swift`
- **现象**:服务定义了 `sendTaskCompletionNotification()`,但只有 `NotificationTestRow` 测试按钮调用过;真实"会话变 ready"的状态转换没有触发通知 —— 这是用户最期待的功能之一。
- **修复**:在 `SessionStore` 处理 `Stop` / `processing → waitingForInput` 转换时调用之;同时尊重 `AppSettings.notificationSound` 与新增的"是否启用通知"开关。

### P1-13 Sparkle appcast URL 硬编码、无关闭开关
- **位置**:`Info.plist` `SUFeedURL = https://vibenotch.app/appcast.xml`、`AppDelegate.swift:105–112`
- **现象**:企业用户/离线环境无法替换 feed;一些用户希望关闭自动检查。每小时一次的强制检查不能关。
- **修复**:在设置中暴露"自动检查更新"开关(写入 `SUEnableAutomaticChecks`)和"自定义 feed URL"输入(写入 `SUFeedURL` user-defaults override,Sparkle 原生支持)。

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
