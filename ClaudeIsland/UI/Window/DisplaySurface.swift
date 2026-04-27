//
//  DisplaySurface.swift
//  ClaudeIsland
//
//  Common lifecycle protocol for the two display modes (notch and status bar).
//  Adopted by NotchWindowController and StatusBarController so AppDelegate /
//  WindowManager can treat them interchangeably and so any future surface
//  (e.g., headless test harness, third display mode) has a clear contract.
//

import Foundation

/// A UI surface that owns a window or status bar item and observes
/// `SessionStore` state. Implementations must be safe to construct, call
/// `setup()` once, and later call `teardown()` exactly once. Conformers
/// decide their own actor isolation (today both controllers are main-thread
/// only by convention; `deinit` calls `teardown()`, so the protocol can't
/// require `@MainActor` without breaking that).
protocol DisplaySurface: AnyObject {
    /// Bring the surface online — register status item, show window, attach
    /// observers, etc. Called once after construction.
    func setup()

    /// Tear the surface down — remove status item, close window, detach
    /// observers, cancel timers. Must be idempotent: callers may invoke this
    /// from `deinit` *and* from explicit teardown paths (display mode switch,
    /// app termination) without crashing.
    func teardown()
}
