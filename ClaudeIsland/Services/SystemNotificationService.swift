//
//  SystemNotificationService.swift
//  ClaudeIsland
//
//  Sends macOS system notifications when Claude Code tasks complete
//

import Foundation
import os.log
import UserNotifications

/// Manages system notifications for task completion events
actor SystemNotificationService {
    static let shared = SystemNotificationService()

    private var lastNotificationTime: Date?
    private let minNotificationInterval: TimeInterval = 3.0 // Minimum seconds between notifications

    private init() {}

    // MARK: - Authorization

    /// Request notification authorization from the user
    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            AppLogger.notifications.info("Notification authorization granted: \(granted)")
            return granted
        } catch {
            AppLogger.notifications.error("Notification authorization error: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Check if notifications are authorized
    func checkAuthorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    // MARK: - Sending Notifications

    /// Send a notification when a Claude task completes
    func sendTaskCompletionNotification(sessionTitle: String? = nil) async {
        AppLogger.notifications.debug("Sending task completion notification")

        // Check authorization
        let status = await checkAuthorizationStatus()
        AppLogger.notifications.debug("Authorization status: \(status.rawValue)")

        if status != .authorized && status != .provisional {
            AppLogger.notifications.info("Not authorized, requesting authorization...")
            let authorized = await requestAuthorization()
            if !authorized {
                AppLogger.notifications.warning("Notifications not authorized, skipping notification")
                return
            }
        }

        // Throttle notifications - don't send too frequently
        if let lastTime = lastNotificationTime {
            let elapsed = Date().timeIntervalSince(lastTime)
            if elapsed < minNotificationInterval {
                AppLogger.notifications.debug("Throttled, skipping notification (elapsed: \(elapsed)s)")
                return
            }
        }
        lastNotificationTime = Date()

        // Create notification content with alert style
        let content = UNMutableNotificationContent()
        content.title = LocalizationManager.shared.localizedString(for: LString.taskComplete)
        content.body = sessionTitle ?? LocalizationManager.shared.localizedString(for: LString.claudeReadyForInput)
        content.sound = .defaultCritical  // 使用更强调的声音
        content.categoryIdentifier = "TASK_COMPLETE"  // 设置类别标识符

        // Use notification sound from settings if configured
        if let soundName = AppSettings.notificationSound.soundName {
            content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: "\(soundName).aiff"))
        }

        AppLogger.notifications.debug("Notification title: \(content.title, privacy: .public)")
        AppLogger.notifications.debug("Notification body: \(content.body, privacy: .public)")

        // Create trigger (immediate delivery)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)

        // Create request
        let requestId = "claude-task-complete-\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: requestId, content: content, trigger: trigger)

        // Send notification
        do {
            try await UNUserNotificationCenter.current().add(request)
            AppLogger.notifications.info("Task completion notification sent successfully")
        } catch {
            AppLogger.notifications.error("Failed to send notification: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Send a notification for permission request
    func sendPermissionRequestNotification(toolName: String) async {
        let status = await checkAuthorizationStatus()
        if status != .authorized && status != .provisional {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = LocalizationManager.shared.localizedString(for: LString.permissionRequired)
        content.body = "\(toolName) " + LocalizationManager.shared.localizedString(for: LString.needsYourApproval)
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        let requestId = "claude-permission-\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: requestId, content: content, trigger: trigger)

        try? await UNUserNotificationCenter.current().add(request)
        AppLogger.notifications.info("Permission notification sent for tool: \(toolName, privacy: .public)")
    }
}