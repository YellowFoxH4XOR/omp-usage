import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBar: NSObject, NSApplicationDelegate {
    let store = UsageStore()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    private var changes: AnyCancellable?
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(toggle)
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        popover.behavior = .transient
        changes = store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in
            self?.updateStatus()
        }
        updateStatus()
        store.refresh()
        timer = Timer.scheduledTimer(timeInterval: 120, target: self, selector: #selector(poll(_:)), userInfo: nil, repeats: true)
        timer?.tolerance = 10
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(poll(_:)),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func poll(_ sender: Any) { store.refresh(ifOlderThan: 30) }

    private func updateStatus() {
        guard let button = item.button else { return }
        if popover.isShown { popover.contentSize = panelSize }
        let icon = store.error == nil ? "gauge.with.dots.needle.67percent" : "exclamationmark.triangle.fill"
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: "OMP Usage")
        guard let (report, limit) = store.selection, let percent = limit.amount.percentage else {
            button.title = store.missing ? " OMP not installed" : " OMP"
            button.toolTip = store.error ?? "OMP Usage"
            return
        }
        button.title = " " + [report.names.short, limit.interval, percent].filter { !$0.isEmpty }.joined(separator: " ")
        let details = "\(report.names.full) · \(limit.label): \(percent) used"
        button.toolTip = store.error.map { "\($0)\nLast known: \(details)" } ?? details
    }

    private var panelSize: NSSize {
        let available = item.button?.window?.screen?.visibleFrame.height ?? 800
        let rows = store.snapshot?.reports ?? []
        let height = rows.isEmpty ? 236 : rows.reduce(112) { sum, report in
            sum + 58 + max(1, report.limits.count) * 33
                + report.limits.filter { $0.amount.quantity != nil }.count * 17
                + ((report.resetCredits?.availableCount ?? 0) > 0 ? 21 : 0)
        }
        return NSSize(width: 398, height: min(CGFloat(height), 700, available - 50))
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        store.refresh(ifOlderThan: 30)
        let controller = NSHostingController(rootView: UsageView(store: store))
        controller.sizingOptions = []
        popover.contentViewController = controller
        popover.contentSize = panelSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
}
