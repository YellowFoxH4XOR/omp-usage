import AppKit

/// AppKit hides a tooltip only when it receives a mouse-exit event and never times it out. Menu bar
/// items and closing popovers can lose that event, which strands the tooltip on screen. This ends
/// every tooltip in the app once the pointer moves away or a few seconds pass.
@MainActor
final class TooltipGuard: NSObject {
    private static let lifetime: TimeInterval = 6
    private static let slack: CGFloat = 30

    private var timer: Timer?
    private var shown = Date.distantPast
    private var origin = NSPoint.zero

    // AppKit has no public API for its tooltip panel. If the class is renamed, nothing matches and
    // tooltips simply keep the system behavior.
    private static func isTooltip(_ window: NSWindow) -> Bool { window.className.contains("ToolTip") }
    private var visible: [NSWindow] { NSApp.windows.filter { $0.isVisible && Self.isTooltip($0) } }

    override init() {
        super.init()
        // Tooltip panels post no occlusion or key changes, but every window updates when it is shown.
        NotificationCenter.default.addObserver(self, selector: #selector(windowUpdated),
                                               name: NSWindow.didUpdateNotification, object: nil)
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        visible.forEach { $0.orderOut(nil) }
    }

    @objc private func windowUpdated(_ notification: Notification) {
        guard timer == nil, let window = notification.object as? NSWindow, Self.isTooltip(window) else { return }
        shown = Date()
        origin = NSEvent.mouseLocation
        let timer = Timer(timeInterval: 0.25, target: self, selector: #selector(check), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func check() {
        let pointer = NSEvent.mouseLocation
        let moved = hypot(pointer.x - origin.x, pointer.y - origin.y) > Self.slack
        if moved || -shown.timeIntervalSinceNow >= Self.lifetime || visible.isEmpty { dismiss() }
    }
}
