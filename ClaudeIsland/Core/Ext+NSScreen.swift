//
//  Ext+NSScreen.swift
//  ClaudeIsland
//
//  Extensions for NSScreen to detect notch and built-in display
//

import AppKit

extension NSScreen {
    /// Reference dimensions for the M1/M2 14" MacBook Pro notch. Used as a
    /// last-resort fallback when querying live geometry fails. Treat these as
    /// "looks roughly right on a typical MacBook" — never as ground truth.
    private static let fallbackNotchSize = CGSize(width: 224, height: 38)
    private static let fallbackAuxAreaWidth: CGFloat = 180

    /// The actual notch geometry when the display has a camera housing,
    /// nil otherwise. Prefer this over `notchSize` when the caller cares
    /// whether the notch is real (e.g., to skip notch-only UI).
    var physicalNotchSize: CGSize? {
        guard safeAreaInsets.top > 0 else { return nil }

        let notchHeight = safeAreaInsets.top
        let fullWidth = frame.width
        let leftPadding = auxiliaryTopLeftArea?.width ?? 0
        let rightPadding = auxiliaryTopRightArea?.width ?? 0

        guard leftPadding > 0, rightPadding > 0 else {
            // Auxiliary areas not yet populated (can happen mid-screen-change).
            // Fall back to a width that *fits* under the notch so we don't
            // collide with the camera housing.
            return CGSize(width: Self.fallbackAuxAreaWidth, height: notchHeight)
        }

        // +4 to match boring.notch's calculation for proper alignment
        let notchWidth = fullWidth - leftPadding - rightPadding + 4
        return CGSize(width: notchWidth, height: notchHeight)
    }

    /// Notch size with a non-notch fallback. Used by the notch UI which
    /// always needs a CGSize to render against — on non-notch displays this
    /// produces a "simulated" notch shape at the top of the screen.
    var notchSize: CGSize {
        physicalNotchSize ?? Self.fallbackNotchSize
    }

    /// Whether this is the built-in display
    var isBuiltinDisplay: Bool {
        guard let screenNumber = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return false
        }
        return CGDisplayIsBuiltin(screenNumber) != 0
    }

    /// The built-in display (with notch on newer MacBooks)
    static var builtin: NSScreen? {
        if let builtin = screens.first(where: { $0.isBuiltinDisplay }) {
            return builtin
        }
        return NSScreen.main
    }

    /// Whether this screen has a physical notch (camera housing)
    var hasPhysicalNotch: Bool {
        safeAreaInsets.top > 0
    }
}
