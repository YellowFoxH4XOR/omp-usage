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
        store.shortcut.action = { [weak self] in self?.toggle() }
        updateStatus()
        store.refresh()
        // Cheap tick; the store decides whether a refresh is due based on how quickly usage is changing.
        timer = Timer.scheduledTimer(timeInterval: 30, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer?.tolerance = 5
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func tick() { store.refresh(ifOlderThan: popover.isShown ? min(store.interval, 60) : store.interval) }
    @objc private func wake() { store.refresh(ifOlderThan: 30) }

    private func updateStatus() {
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
        let selections = store.selections
        guard !selections.isEmpty else {
            button.title = store.missing ? " OMP not installed" : " OMP"
            button.toolTip = store.error ?? "OMP Usage"
            return
        }
        let remaining = store.remaining
        let parts = selections.map { report, limit -> (title: String, detail: String) in
            let percent = limit.amount.percentage(remaining: remaining) ?? limit.status ?? "—"
            let title = [report.names.short, report.shortLabel(for: limit), percent].filter { !$0.isEmpty }.joined(separator: " ")
            return (title, "\(report.names.full) · \(report.label(for: limit)): \(percent) \(remaining ? "left" : "used")")
        }
        let title = " " + parts.map(\.title).joined(separator: " · ") + (remaining && parts.count == 1 ? " left" : "")
        if button.title != title { button.title = title }
        let details = parts.map(\.detail).joined(separator: "\n")
        let tip = store.error.map { "\($0)\nLast known:\n\(details)" } ?? details
        if button.toolTip != tip { button.toolTip = tip }
    }

    private var panelSize: NSSize {
        let available = item.button?.window?.screen?.visibleFrame.height ?? 800
        if store.insights { return NSSize(width: 460, height: min(640, available - 50)) }
        let rows = store.visibleReports.map(\.element)
        let chips = (store.snapshot?.providers.count ?? 0) > 1 ? 36 : 0
        let height = store.snapshot?.reports.isEmpty != false ? 236 : rows.reduce(112 + chips) { sum, report in
            sum + 58 + max(1, report.limits.count) * 33
                + report.limits.filter { $0.amount.quantity != nil }.count * 17
                + ((report.resetCredits?.availableCount ?? 0) > 0 ? 21 : 0)
        }
        return NSSize(width: 398, height: min(CGFloat(height), 700, available - 50))
    }

    func popoverDidClose(_ notification: Notification) {
        tooltips.dismiss()
        // Keep the history cache, not a hidden view tree observing every refresh.
        popover.contentViewController = nil
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        tooltips.dismiss()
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
