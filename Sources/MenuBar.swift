import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBar: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = UsageStore()
    let alerts = UsageAlerts()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    private let tooltips = TooltipGuard()
    private lazy var notch = NotchController(store: store)
    private var changes: AnyCancellable?
    private var snapshots: AnyCancellable?
    private var timer: Timer?
    private var statusIcon: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(toggle)
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        changes = store.objectWillChange.debounce(for: .zero, scheduler: RunLoop.main).sink { [weak self] in
            self?.updateStatus()
        }
        snapshots = store.$snapshot.compactMap { $0 }.sink { [weak self] snapshot in
            guard let alerts = self?.alerts else { return }
            Task { await alerts.update(snapshot) }
        }
        store.shortcut.action = { [weak self] in self?.shortcut() }
        notch.changed = { [weak self] in self?.tooltips.dismiss() }
        updateStatus()
        store.refresh()
        // Cheap tick; the store decides whether a refresh is due based on how quickly usage is changing.
        timer = Timer.scheduledTimer(timeInterval: 30, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer?.tolerance = 5
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake),
            name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// Opening the app again shows it. With nothing in the Dock, and maybe nothing in the menu bar, that is how to find it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if notch.isShown { notch.open() } else if !popover.isShown { toggle() }
        return false
    }

    @objc private func tick() {
        store.refresh(ifOlderThan: popover.isShown || notch.isOpen ? min(store.interval, 60) : store.interval)
    }
    @objc private func displaysChanged() { updateStatus() }
    @objc private func wake() { store.refresh(ifOlderThan: 30) }

    private func updateStatus() {
        notch.update()
        let visible = !(notch.isShown && NotchController.coversEveryDisplay)
        if item.isVisible != visible {
            if !visible { popover.performClose(nil) }
            item.isVisible = visible
        }
        guard let button = item.button else { return }
        if popover.isShown {
            let size = panelSize
            if popover.contentSize != size { popover.contentSize = size }
        }
        let icon = store.error == nil ? "gauge.with.dots.needle.67percent" : "exclamationmark.triangle.fill"
        if statusIcon != icon {
            statusIcon = icon
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: "OMP Usage")
        }
        let parts = store.statusParts
        guard !parts.isEmpty else {
            button.title = store.missing ? " OMP not installed" : " OMP"
            button.toolTip = store.error ?? "OMP Usage"
            return
        }
        let title = " " + parts.map { "\($0.label) \($0.percent)" }.joined(separator: " · ")
            + (store.remaining && parts.count == 1 ? " left" : "")
        if button.title != title { button.title = title }
        let details = parts.map(\.detail).joined(separator: "\n")
        let tip = store.error.map { "\($0)\nLast known:\n\(details)" } ?? details
        if button.toolTip != tip { button.toolTip = tip }
    }

    private var panelSize: NSSize {
        let available = item.button?.window?.screen?.visibleFrame.height ?? 800
        return NSSize(width: store.insights ? 460 : 398, height: store.panelHeight(chrome: 112, limit: available - 50))
    }

    func popoverDidClose(_ notification: Notification) {
        tooltips.dismiss()
        // Keep the history cache, not a hidden view tree observing every refresh.
        popover.contentViewController = nil
    }

    /// Opens on the display being used: the notch where there is one, else the menu bar.
    private func shortcut() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        if notch.isShown, !item.isVisible || notch.isOpen || screen.flatMap(NotchArea.init) != nil { notch.toggle() } else { toggle() }
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        tooltips.dismiss()
        notch.close()
        store.insights = false
        store.refresh(ifOlderThan: 30)
        let controller = NSHostingController(rootView: UsageView(store: store))
        controller.sizingOptions = []
        popover.contentViewController = controller
        popover.contentSize = panelSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
}
