import AppKit

/// Keeps the window where you put it, while its content changes size and from one launch to the next.
final class Placement: NSObject {
    private static let key = "barPosition"
    private let window: NSWindow
    private let defaults: UserDefaults
    /// Where you put the window, which a resize may have had to move it away from for a while.
    private var home = CGRect.null
    /// The frame the last resize left the window in. Any other frame means it has been moved since.
    private var left = CGRect.null
    private var resizing = false

    /// Puts the window where you last had it, or at the top middle of the main display if you never
    /// moved it or that display is gone.
    init(_ window: NSWindow, width: CGFloat, defaults: UserDefaults = .standard) {
        self.window = window
        self.defaults = defaults
        super.init()
        let saved = defaults.string(forKey: Self.key).map(NSRectFromString)
        let spot = saved.map { NSPoint(x: ($0.midX - width / 2).rounded(), y: $0.maxY) }
        if let saved, let spot, Self.reachable(spot, width: width) {
            window.setFrameTopLeftPoint(spot)
            home = saved
            left = window.frame
        } else if let visible = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: visible.midX - width / 2, y: visible.maxY - 8))
        }
        NotificationCenter.default.addObserver(self, selector: #selector(moved),
                                               name: NSWindow.didMoveNotification, object: window)
    }

    /// Fits the window to its content. The top stays put, and so does the middle, or the left edge
    /// while the corner is being dragged.
    func resize(to size: CGSize, byCorner: Bool) {
        // The display under the top edge. window.screen can name a neighbour the window only
        // overlaps, and keeping inside that one would move it.
        let visible = (Self.screen(under: window.frame) ?? window.screen)?.visibleFrame
        let frame = frame(fitting: size, on: visible, byCorner: byCorner)
        resizing = true
        window.setFrame(frame, display: true)
        resizing = false
        left = window.frame
        if byCorner {  // dragging the corner is you placing it
            home = left
            remember()
        }
    }

    /// The window is only pushed back onto the screen while it is bigger than when you put it there,
    /// so the new part, such as the Allow button, can be reached. Parking it past an edge is fine.
    private func frame(fitting size: CGSize, on visible: CGRect?, byCorner: Bool) -> CGRect {
        home = placed
        var frame = CGRect(x: byCorner ? home.minX : (home.midX - size.width / 2).rounded(),
                           y: home.maxY - size.height, width: size.width, height: size.height)
        if let visible {
            if size.width > home.width {
                frame.origin.x = max(min(frame.origin.x, visible.maxX - size.width), visible.minX)
            }
            if size.height > home.height { frame.origin.y = max(frame.origin.y, visible.minY) }
        }
        return frame
    }

    private var placed: CGRect { window.frame == left ? home : window.frame }

    /// A resize moving the window is not you moving it.
    @objc private func moved() {
        if !resizing { remember() }
    }

    private func remember() { defaults.set(NSStringFromRect(placed), forKey: Self.key) }

    /// Whether enough of the top row would be on a display to take hold of.
    private static func reachable(_ topLeft: NSPoint, width: CGFloat) -> Bool {
        let row = CGRect(x: topLeft.x, y: topLeft.y - 40, width: width, height: 40)
        return NSScreen.screens.contains { $0.frame.intersection(row).width >= 40 }
    }

    private static func screen(under frame: CGRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.maxY - 1)) }
    }
}
