//
//  AppLogger.swift
//  ClaudeIsland
//
//  Centralized logging categories for the app
//

import os.log

/// App-wide logging subsystem and categories
struct AppLogger {
    /// App subsystem identifier
    static let subsystem = "com.numbero.ClaudeIsland"

    // MARK: - Categories

    /// Hook socket server events
    static let hooks = Logger(subsystem: subsystem, category: "Hooks")

    /// Session state management
    static let sessions = Logger(subsystem: subsystem, category: "Sessions")

    /// UI and window management
    static let ui = Logger(subsystem: subsystem, category: "UI")

    /// System notifications
    static let notifications = Logger(subsystem: subsystem, category: "Notifications")

    /// File watching and parsing
    static let files = Logger(subsystem: subsystem, category: "Files")

    /// Tmux integration
    static let tmux = Logger(subsystem: subsystem, category: "Tmux")

    /// App lifecycle and startup
    static let app = Logger(subsystem: subsystem, category: "App")

    /// Updates and Sparkle
    static let updates = Logger(subsystem: subsystem, category: "Updates")

    /// Settings and preferences
    static let settings = Logger(subsystem: subsystem, category: "Settings")

    /// Accessibility
    static let accessibility = Logger(subsystem: subsystem, category: "Accessibility")
}