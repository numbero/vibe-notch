import AppKit
import IOKit
import os.log
import Sparkle
import SwiftUI
import UserNotifications

class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var windowManager: WindowManager?
    private var statusBarController: StatusBarController?
    private var notchViewModel: NotchViewModel?
    private var screenObserver: ScreenObserver?
    private var updateCheckTimer: Timer?
    private var displayModeObserver: NSObjectProtocol?

    static var shared: AppDelegate?
    let updater: SPUUpdater
    private let userDriver: NotchUserDriver

    var windowController: NotchWindowController? {
        windowManager?.windowController
    }

    override init() {
        userDriver = NotchUserDriver()
        updater = SPUUpdater(
            hostBundle: Bundle.main,
            applicationBundle: Bundle.main,
            userDriver: userDriver,
            delegate: nil
        )
        super.init()
        AppDelegate.shared = self

        do {
            try updater.start()
        } catch {
            AppLogger.updates.error("Failed to start Sparkle updater: \(error.localizedDescription, privacy: .public)")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Install crash handlers as early as possible so we still capture
        // failures during the rest of startup (Mixpanel init, hook install,
        // etc.). Reports land in ~/Library/Logs/VibeNotch/CrashReports/.
        CrashReporter.install()

        if !ensureSingleInstance() {
            NSApplication.shared.terminate(nil)
            return
        }

        let distinctId = getOrCreateDistinctId()
        Analytics.bootstrapIfEnabled(
            token: "49814c1436104ed108f3fc4735228496",
            distinctId: distinctId
        )

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let osVersion = Foundation.ProcessInfo.processInfo.operatingSystemVersionString

        Analytics.registerSuperProperties([
            "app_version": version,
            "build_number": build,
            "macos_version": osVersion
        ])

        fetchAndRegisterClaudeVersion()

        Analytics.setPeopleProperties([
            "app_version": version,
            "build_number": build,
            "macos_version": osVersion
        ])

        Analytics.track("App Launched")
        Analytics.flush()

        // Set up notification center delegate for foreground notifications
        UNUserNotificationCenter.current().delegate = self
        Task {
            // Register notification categories
            await registerNotificationCategories()
            await SystemNotificationService.shared.requestAuthorization()
        }

        HookInstaller.installIfNeeded()
        NSApplication.shared.setActivationPolicy(.accessory)

        // Initialize window manager and status bar controller
        windowManager = WindowManager()

        // Set up UI based on current display mode setting
        setupUIForCurrentMode()

        // Observe display mode changes
        displayModeObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Check if display mode changed
            self?.handleDisplayModeChange()
        }

        screenObserver = ScreenObserver { [weak self] in
            self?.handleScreenChange()
        }

        // Honour the user's opt-out for auto updates. Manual "Check for
        // Updates" through the menu still works regardless of this flag.
        if AppSettings.autoUpdateEnabled {
            if updater.canCheckForUpdates {
                updater.checkForUpdates()
            }

            updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
                guard AppSettings.autoUpdateEnabled,
                      let updater = self?.updater,
                      updater.canCheckForUpdates else { return }
                updater.checkForUpdates()
            }
        } else {
            AppLogger.updates.info("Auto-update disabled by user setting")
        }
    }

    private func setupUIForCurrentMode() {
        let mode = AppSettings.displayMode

        switch mode {
        case .notch:
            _ = windowManager?.setupNotchWindow()
            statusBarController?.teardown()

        case .statusBar:
            windowManager?.hideNotchWindow()
            // Create a shared view model for status bar
            if let controller = windowManager?.windowController {
                notchViewModel = controller.viewModel
                statusBarController = StatusBarController(viewModel: controller.viewModel)
            } else {
                // Create placeholder view model for status bar only
                let placeholderVM = createPlaceholderViewModel()
                notchViewModel = placeholderVM
                statusBarController = StatusBarController(viewModel: placeholderVM)
            }
            statusBarController?.setup()
        }
    }

    private func createPlaceholderViewModel() -> NotchViewModel {
        // Create a minimal view model for status bar mode without notch geometry
        // Safely get a screen with fallback
        let screen: NSScreen
        if let mainScreen = NSScreen.main {
            screen = mainScreen
        } else if let firstScreen = NSScreen.screens.first {
            screen = firstScreen
        } else {
            // Extreme fallback: create a dummy screen frame (should never happen in practice)
            AppLogger.ui.warning("No screens available, using fallback geometry")
            return NotchViewModel(
                deviceNotchRect: CGRect(x: 0, y: 0, width: 200, height: 32),
                screenRect: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                windowHeight: 750,
                hasPhysicalNotch: false
            )
        }
        let screenFrame = screen.frame
        let notchSize = screen.notchSize

        let deviceNotchRect = CGRect(
            x: (screenFrame.width - notchSize.width) / 2,
            y: 0,
            width: notchSize.width,
            height: notchSize.height
        )

        return NotchViewModel(
            deviceNotchRect: deviceNotchRect,
            screenRect: screenFrame,
            windowHeight: 750,
            hasPhysicalNotch: screen.hasPhysicalNotch
        )
    }

    private var lastDisplayMode: DisplayMode = AppSettings.displayMode
    private var isTransitioningDisplayMode = false

    private func handleDisplayModeChange() {
        // UserDefaults.didChangeNotification fires for every key change. Only
        // act when the display mode itself actually flipped, and never while a
        // previous transition is still mid-flight (prevents partial UI state
        // when defaults churn during teardown/setup).
        let newMode = AppSettings.displayMode
        guard newMode != lastDisplayMode, !isTransitioningDisplayMode else { return }
        isTransitioningDisplayMode = true
        lastDisplayMode = newMode
        defer { isTransitioningDisplayMode = false }

        // Strategy: bring up the new surface BEFORE tearing down the old one,
        // so there's always at least one UI surface visible during the swap.
        switch newMode {
        case .notch:
            // 1. Show notch window first.
            windowManager?.showNotchWindow()
            // 2. Then teardown status bar.
            statusBarController?.teardown()
            statusBarController = nil

        case .statusBar:
            // 1. Build & install the new status bar controller first.
            let newController: StatusBarController
            if let vm = notchViewModel {
                newController = StatusBarController(viewModel: vm)
            } else if let controller = windowManager?.windowController {
                newController = StatusBarController(viewModel: controller.viewModel)
            } else {
                newController = StatusBarController(viewModel: createPlaceholderViewModel())
            }
            newController.setup()
            statusBarController = newController
            // 2. Then hide the notch window.
            windowManager?.hideNotchWindow()
        }
    }

    private func handleScreenChange() {
        // Only handle screen changes in notch mode
        if AppSettings.displayMode == .notch {
            _ = windowManager?.setupNotchWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Analytics.flush()
        updateCheckTimer?.invalidate()
        screenObserver = nil
        statusBarController?.teardown()

        // Stop all event monitors
        EventMonitors.shared.stopAll()

        // Stop all file watchers
        Task { @MainActor in
            InterruptWatcherManager.shared.stopAll()
            AgentFileWatcherManager.shared.stopAll()
        }

        // Cleanup SessionStore tasks with timeout
        Task {
            // Wait up to 1 second for cleanup
            _ = await withTimeout(seconds: 1.0) {
                await SessionStore.shared.cleanup()
            }
        }

        if let observer = displayModeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Execute an async task with a timeout
    private func withTimeout<T>(seconds: TimeInterval, operation: @escaping () async -> T) async -> T? {
        return await withCheckedContinuation { continuation in
            let task = Task {
                let result = await operation()
                continuation.resume(returning: result)
            }

            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if !task.isCancelled {
                    task.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Register notification categories for alert-style notifications
    private func registerNotificationCategories() async {
        // Create action for "Open" button
        let openAction = UNNotificationAction(
            identifier: "OPEN_ACTION",
            title: "打开",
            options: [.foreground]
        )

        // Create category for task completion notifications
        let taskCompleteCategory = UNNotificationCategory(
            identifier: "TASK_COMPLETE",
            actions: [openAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        // Register categories
        UNUserNotificationCenter.current().setNotificationCategories([taskCompleteCategory])
        AppLogger.notifications.info("Notification categories registered")
    }

    /// Allow notifications to be shown when app is in foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show notification banner, play sound, and show badge even when app is in foreground
        // Using .alert ensures it behaves like an alert notification
        completionHandler([.alert, .sound, .badge])
    }

    /// Handle notification tap
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // Bring app to front when user taps notification
        NSApplication.shared.activate(ignoringOtherApps: true)
        completionHandler()
    }

    private func getOrCreateDistinctId() -> String {
        let key = "mixpanel_distinct_id"

        if let existingId = UserDefaults.standard.string(forKey: key) {
            return existingId
        }

        let platformExpert = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPlatformExpertDevice")
        )
        defer { IOObjectRelease(platformExpert) }

        if let uuid = IORegistryEntryCreateCFProperty(
            platformExpert,
            kIOPlatformUUIDKey as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? String {
            UserDefaults.standard.set(uuid, forKey: key)
            return uuid
        }

        let newId = UUID().uuidString
        UserDefaults.standard.set(newId, forKey: key)
        return newId
    }

    private func fetchAndRegisterClaudeVersion() {
        let claudeProjectsDir = ClaudePaths.projectsDir

        guard let projectDirs = try? FileManager.default.contentsOfDirectory(
            at: claudeProjectsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        var latestFile: URL?
        var latestDate: Date?

        for projectDir in projectDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: projectDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: .skipsHiddenFiles
            ) else { continue }

            for file in files where file.pathExtension == "jsonl" && !file.lastPathComponent.hasPrefix("agent-") {
                if let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
                   let modDate = attrs.contentModificationDate {
                    if latestDate == nil || modDate > latestDate! {
                        latestDate = modDate
                        latestFile = file
                    }
                }
            }
        }

        guard let jsonlFile = latestFile,
              let handle = FileHandle(forReadingAtPath: jsonlFile.path) else { return }
        defer { try? handle.close() }

        let data = handle.readData(ofLength: 8192)
        guard let content = String(data: data, encoding: .utf8) else { return }

        for line in content.components(separatedBy: .newlines) where !line.isEmpty {
            guard let lineData = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let version = json["version"] as? String else { continue }

            Analytics.registerSuperProperties(["claude_code_version": version])
            Analytics.setPeopleProperties(["claude_code_version": version])
            return
        }
    }

    private func ensureSingleInstance() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.farouqaldori.ClaudeIsland"
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bundleID
        }

        if runningApps.count > 1 {
            if let existingApp = runningApps.first(where: { $0.processIdentifier != getpid() }) {
                existingApp.activate()
            }
            return false
        }

        return true
    }
}
