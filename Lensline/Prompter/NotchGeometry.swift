import AppKit

/// Where the camera is on a display, and how big the notch is.
struct NotchGeometry {
    let screen: NSScreen
    let hasNotch: Bool
    /// Width of the camera housing. On displays without a notch: the width of the drawn pill.
    let notchWidth: CGFloat
    /// Height of the notch (or of the menu bar on displays without one).
    let notchHeight: CGFloat

    init(screen: NSScreen) {
        self.screen = screen
        let top = screen.safeAreaInsets.top
        if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            hasNotch = true
            notchWidth = max(screen.frame.width - left.width - right.width, 120)
            notchHeight = top
        } else {
            hasNotch = false
            notchWidth = 180
            notchHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
        }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// The display chosen in Settings. "auto" picks the built-in display with a notch,
    /// then the display with the menu bar.
    static func targetScreen(choice: String) -> NSScreen? {
        let screens = NSScreen.screens
        if choice != "auto", let id = UInt32(choice),
           let s = screens.first(where: { displayID(of: $0) == id }) {
            return s
        }
        if let notched = screens.first(where: { $0.safeAreaInsets.top > 0 }) { return notched }
        return screens.first ?? NSScreen.main
    }
}
