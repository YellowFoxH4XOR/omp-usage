import AppKit
import SwiftUI

/// Layout of the sheet that hangs below the notch.
enum Sheet {
    static let width: CGFloat = 300
    static let inset: CGFloat = 14
    static let row: CGFloat = 22
    static let groupGap: CGFloat = 5
    static let line: CGFloat = 20       // one caption line
    static let note: CGFloat = 32       // an error, up to two lines
    static let empty: CGFloat = 60
    static let toolbar: CGFloat = 32
    static let top: CGFloat = 6
    static let bottom: CGFloat = 8
    static let corner: CGFloat = 14
}

/// The camera housing of a display, in screen coordinates.
struct NotchArea: Equatable {
    let housing: NSRect
    /// Usable height below the menu bar.
    let available: CGFloat

    init?(_ screen: NSScreen) {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        // The housing is centered, so the widths are enough and the areas' coordinate space does not matter.
        let width = screen.frame.width - left.width - right.width
        guard width > 0 else { return nil }
        let height = screen.safeAreaInsets.top
        housing = NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
        available = housing.minY - screen.visibleFrame.minY
    }

    /// A sheet of this size hanging below the menu bar, centered on the housing.
    func sheet(_ size: CGSize) -> NSRect {
        NSRect(x: (housing.midX - size.width / 2).rounded(), y: housing.minY - size.height, width: size.width, height: size.height)
    }
}

/// Decides when resting on the housing opens the peek and when leaving it closes it, one reading per tick.
struct Hover {
    static let interval: TimeInterval = 0.08
    static let dwell = 3    // readings inside before opening, so passing through opens nothing
    static let grace = 3    // readings outside before closing

    enum Change { case open, close, stop }
    private var count = 0

    /// - Parameters:
    ///   - shown: the peek is showing.
    ///   - inside: the pointer is over the housing, or over the peek while it shows.
    mutating func tick(shown: Bool, inside: Bool) -> Change? {
        if shown {
            count = inside ? 0 : count + 1
            guard count >= Self.grace else { return nil }
        } else {
            guard inside else { return .stop }
            count += 1
            guard count >= Self.dwell else { return nil }
        }
        count = 0
        return shown ? .close : .open
    }
}

@MainActor
final class NotchModel: ObservableObject {
    /// What the sheet shows. Kept while it retracts.
    @Published var content = NotchController.Phase.closed
    @Published var size = CGSize.zero
    @Published var revealed = false
    /// First launch: says how to bring the sheet back.
    @Published var hint = false
}

private final class NotchPanel: NSPanel {
    var cancel: (() -> Void)?
    /// Only the opened sheet takes the keyboard, never a hover.
    var takesKeyboard = false
    override var canBecomeKey: Bool { takesKeyboard }
    // AppKit would otherwise push a window off the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { cancel?() }

    convenience init() {
        self.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "OMP Usage" // for VoiceOver's window list
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none // the sheet draws its own drop; the system's pop would fight it
        appearance = NSAppearance(named: .darkAqua) // the housing is black in either appearance
    }
}

/// Covers the housing, where nothing can be seen: it only senses the pointer and takes the click.
private final class NotchSensor: NSView {
    var entered: (() -> Void)?
    var moved: (() -> Void)?
    var pressed: (() -> Void)?
    /// Black while the sheet shows, so the two read as one shape in screenshots and on mirrored displays.
    var solid = false { didSet { paint() } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        paint()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("OMP Usage")
        setAccessibilityHelp("Shows your usage limits")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // A fully clear window receives no mouse events.
    private func paint() { layer?.backgroundColor = NSColor(white: 0, alpha: solid ? 1 : 0.02).cgColor }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { entered?() }
    override func mouseMoved(with event: NSEvent) { moved?() }
    // Acting on the press, like a menu bar item, leaves no gap for the peek to open mid-click.
    override func mouseDown(with event: NSEvent) { pressed?() }
    override func accessibilityPerformPress() -> Bool {
        pressed?()
        return true
    }
}

private final class SheetHost: NSHostingView<NotchSheet> {
    /// Set while the peek shows: a click anywhere on it opens the full list.
    var press: (() -> Void)?

    // The sheet is usually not key, and the first click should already count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        press == nil ? super.hitTest(point) : (frame.contains(point) ? self : nil)
    }
    override func mouseDown(with event: NSEvent) {
        if let press { press() } else { super.mouseDown(with: event) }
    }
}

/// Usage in the notch. Nothing shows while closed: resting the pointer on the housing drops a sheet
/// with the top limits, and a click or the shortcut opens every limit.
@MainActor
final class NotchController: NSObject {
    enum Phase { case closed, peek, open }

    private static let introducedKey = "notchIntroduced"
    private static var motion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.22)
    }

    private let store: UsageStore
    private let model = NotchModel()
    private var phase = Phase.closed
    private var area: NotchArea?
    private var sensor: NotchPanel?
    private var sheet: NotchPanel?
    private var hover = Hover()
    private var timer: Timer?
    private var hold = Date.distantPast
    /// Set when the sheet is dismissed with the pointer still on the housing: it has to leave and come
    /// back before resting there counts again, or the peek would pop right back.
    private var waitsForExit = false
    private var introduced = UserDefaults.standard.bool(forKey: NotchController.introducedKey)
    private var clicks: Any?
    private var resigned: NSObjectProtocol?
    var changed: (() -> Void)?

    init(store: UsageStore) {
        self.store = store
        super.init()
    }

    static var hasNotch: Bool { NSScreen.screens.contains { NotchArea($0) != nil } }
    /// The menu bar item cannot be hidden per display, so it stays while any display lacks a notch.
    static var coversEveryDisplay: Bool { !NSScreen.screens.isEmpty && NSScreen.screens.allSatisfy { NotchArea($0) != nil } }

    var isShown: Bool { sensor != nil }
    var isOpen: Bool { phase == .open }

    /// Matches the windows to the current displays, preference and usage.
    func update() {
        guard store.notch, let area = NSScreen.screens.lazy.compactMap(NotchArea.init).first else { return remove() }
        if sensor == nil { create() }
        if area != self.area {
            self.area = area
            sensor?.setFrame(area.housing, display: true)
        }
        if phase == .closed { introduce() } else { fit() }
    }

    func toggle() {
        if phase == .open { close() } else { show(.open) }
    }

    func open() { show(.open) }

    private var sensorView: NotchSensor? { sensor?.contentView as? NotchSensor }
    private var host: SheetHost? { sheet?.contentView as? SheetHost }

    private func create() {
        let view = NotchSensor()
        view.entered = { [weak self] in
            self?.waitsForExit = false
            self?.pointerArrived()
        }
        view.moved = { [weak self] in self?.pointerArrived() }
        view.pressed = { [weak self] in self?.toggle() }
        let sensor = NotchPanel()
        sensor.contentView = view
        sensor.orderFrontRegardless()

        let host = SheetHost(rootView: NotchSheet(store: store, model: model))
        host.sizingOptions = []
        let sheet = NotchPanel()
        sheet.cancel = { [weak self] in self?.close() }
        sheet.contentView = host
        resigned = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: sheet,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lostKeyboard() }
        }
        (self.sensor, self.sheet) = (sensor, sheet)
    }

    private func remove() {
        guard let sensor, let sheet else { return }
        close()
        hide()
        if let resigned { NotificationCenter.default.removeObserver(resigned) }
        resigned = nil
        sensor.orderOut(nil)
        sensor.contentView = nil
        sheet.contentView = nil
        (self.sensor, self.sheet, area) = (nil, nil, nil)
    }

    // MARK: Showing and closing

    private func size(_ phase: Phase, in area: NotchArea) -> CGSize {
        let limit = area.available - 24
        switch phase {
        case .closed: return model.size
        case .peek: return CGSize(width: Sheet.width, height: store.peekHeight(hint: model.hint))
        case .open:
            return store.insights ? CGSize(width: 380, height: min(440, limit))
                : CGSize(width: Sheet.width, height: min(store.listHeight, limit))
        }
    }

    private func show(_ next: Phase) {
        guard let area, let sheet, next != .closed, phase != next else { return }
        phase = next
        store.refresh(ifOlderThan: 30)
        if next == .open {
            store.insights = false
            hold = .distantPast
        }
        model.hint = next == .peek && Date() < hold
        model.content = next
        let size = size(next, in: area)
        sheet.setFrame(area.sheet(size), display: true)
        if !sheet.isVisible {
            model.size = size
            sheet.orderFrontRegardless()
        }
        sensorView?.solid = true
        // From closed this drops the sheet; from the peek it grows into the full list.
        withAnimation(Self.motion) {
            model.size = size
            model.revealed = true
        }
        if next == .open {
            host?.press = nil
            stopTimer()
            sheet.takesKeyboard = true
            sheet.makeKey()
            clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        } else {
            host?.press = { [weak self] in self?.show(.open) }
            hover = Hover()
            startTimer()
        }
        changed?()
    }

    func close() {
        guard let sheet, phase != .closed else { return }
        let wasOpen = phase == .open
        phase = .closed
        stopTimer()
        waitsForExit = area.map(onHousing) ?? false
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        hold = .distantPast
        host?.press = nil
        if let motion = Self.motion, !wasOpen {
            withAnimation(motion) { model.revealed = false } completion: { [weak self] in
                if self?.phase == .closed { self?.hide() }
            }
        } else {
            // Ordering a panel out is how it hands the keyboard back, so the full list closes at once.
            sheet.takesKeyboard = false
            model.revealed = false
            hide()
        }
        changed?()
    }

    private func hide() {
        sheet?.orderOut(nil)
        model.content = .closed
        sensorView?.solid = false
    }

    /// Keeps a showing sheet the size of its content, which changes with each refresh.
    private func fit() {
        guard let area, let sheet else { return }
        let size = size(phase, in: area), frame = area.sheet(size)
        if sheet.frame != frame { sheet.setFrame(frame, display: true) }
        if model.size != size { model.size = size }
    }

    /// Another app took over, for example with Command-Tab. A window of this app, such as an alert, does not count.
    private func lostKeyboard() {
        if phase == .open, NSApp.keyWindow == nil { close() }
    }

    /// Nothing shows while closed, so the first launch drops the sheet once to show where it lives.
    private func introduce() {
        guard !introduced, store.snapshot != nil || store.error != nil else { return }
        introduced = true
        UserDefaults.standard.set(true, forKey: Self.introducedKey)
        hold = Date().addingTimeInterval(6)
        show(.peek)
    }

    // MARK: Pointer

    private func pointerArrived() {
        guard phase == .closed, timer == nil, !waitsForExit else { return }
        hover = Hover()
        startTimer()
    }

    /// Exit events can be lost, so the real pointer position decides when the peek opens and closes.
    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Hover.interval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // The pointer rests exactly on the top edge of the screen, which NSRect excludes.
    private func onHousing(_ area: NotchArea) -> Bool {
        area.housing.insetBy(dx: -1, dy: -1).contains(NSEvent.mouseLocation)
    }

    @objc private func tick() {
        guard let area, let sheet else { return stopTimer() }
        var inside = onHousing(area)
        if phase == .peek {
            inside = inside || sheet.frame.insetBy(dx: -1, dy: -1).contains(NSEvent.mouseLocation) || Date() < hold
        }
        switch hover.tick(shown: phase == .peek, inside: inside) {
        case .open: show(.peek)
        case .close: close()
        case .stop: stopTimer()
        case nil: break
        }
    }
}

// MARK: - Content

extension Snapshot {
    /// The limits closest to running out, most used first, each with the position of its report.
    func mostUsed(_ count: Int) -> [(index: Int, limit: Limit)] {
        let all = reports.enumerated().flatMap { index, report in report.limits.map { (index: index, limit: $0) } }
        return Array(all.filter { $0.limit.amount.fraction != nil }
            .sorted { ($0.limit.amount.fraction ?? 0) > ($1.limit.amount.fraction ?? 0) }.prefix(count))
    }
}

extension Limit {
    /// Whole percent, rounded down so 100% always means the limit is reached.
    func compactPercent(remaining: Bool) -> String {
        guard let used = amount.fraction else { return "–" }
        return "\(Int((max(0, remaining ? 1 - used : used) * 100 + 1e-6).rounded(.down)))%"
    }
}

extension UsageStore {
    /// Limits shown on hover.
    var highlights: [(index: Int, limit: Limit)] { snapshot?.mostUsed(3) ?? [] }

    /// Height of the hover sheet: the top limits, or one line saying why there are none.
    func peekHeight(hint: Bool) -> CGFloat {
        let rows = highlights.count
        let message = rows == 0 ? Sheet.row : error != nil ? Sheet.line : 0
        return Sheet.top + CGFloat(rows) * Sheet.row + message + (hint ? Sheet.line : 0) + Sheet.bottom
    }

    /// Height of the opened sheet listing every limit.
    var listHeight: CGFloat {
        let groups = (snapshot?.reports ?? []).map(\.limits.count).filter { $0 > 0 }
        var height = Sheet.top + Sheet.toolbar
        if groups.isEmpty { return height + Sheet.empty }
        if error != nil { height += Sheet.note }
        return height + CGFloat(groups.reduce(0, +)) * Sheet.row + CGFloat(groups.count - 1) * Sheet.groupGap
    }
}

struct NotchSheet: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var model: NotchModel

    var body: some View {
        let size = model.size
        content
            .frame(width: size.width, height: size.height, alignment: .top)
            .opacity(model.revealed ? 1 : 0)
            .frame(width: size.width, height: model.revealed ? size.height : 0, alignment: .top)
            .background(.black)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: Sheet.corner, bottomTrailingRadius: Sheet.corner,
                                              style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var content: some View {
        switch model.content {
        case .closed: EmptyView()
        case .peek: peek
        case .open: UsageView(store: store, compact: true)
        }
    }

    private var peek: some View {
        let top = store.highlights
        return VStack(spacing: 0) {
            if let snapshot = store.snapshot {
                ForEach(Array(top.enumerated()), id: \.offset) { _, item in
                    CompactRow(report: snapshot.reports[item.index], limit: item.limit, ordinal: snapshot.ordinal(at: item.index),
                               remaining: store.remaining, now: .now)
                }
            }
            if top.isEmpty || store.error != nil {
                Text(store.error ?? (store.refreshing ? "Checking usage…" : "No usage reported"))
                    .font(.system(size: 12)).foregroundStyle(store.error == nil ? Color.secondary : Color.orange)
                    .lineLimit(1).minimumScaleFactor(0.8).frame(height: top.isEmpty ? Sheet.row : Sheet.line)
            }
            if model.hint {
                Text("Point at the notch for this. Click it for every limit.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.9)
                    .frame(height: Sheet.line)
            }
        }.padding(.horizontal, Sheet.inset).padding(.top, Sheet.top)
    }
}

/// One limit on a single line: provider icon, name, bar, time to reset, percentage.
struct CompactRow: View {
    let report: Report
    let limit: Limit
    var ordinal: Int?
    let remaining: Bool
    let now: Date

    private var name: String {
        [report.names.short, ordinal.map(String.init) ?? "", report.shortLabel(for: limit)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var resets: String {
        guard let reset = limit.reset else { return "" }
        let minutes = Int(ceil(reset.timeIntervalSince(now) / 60))
        if minutes <= 0 { return "due" }
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 1440 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes / 1440)d \(minutes / 60 % 24)h"
    }

    private var details: String {
        var lines = ["\(report.names.full) · \(report.label(for: limit))"]
        if let plan = report.plan, !plan.isEmpty { lines[0] += " · \(plan)" }
        if let quantity = limit.amount.quantity { lines.append(quantity) }
        if let reset = limit.reset { lines.append("Resets \(reset.formatted(date: .abbreviated, time: .shortened))") }
        if let count = report.resetCredits?.availableCount, count > 0 { lines.append("\(count) saved \(count == 1 ? "reset" : "resets")") }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let shown = limit.amount.fraction.map { min(1, max(0, remaining ? 1 - $0 : $0)) }
        let bar: CGFloat = remaining ? 26 : 44
        HStack(spacing: 6) {
            ProviderIcon(provider: report.provider, size: 14)
            Text(name).foregroundStyle(.white).lineLimit(1).allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Capsule().fill(.white.opacity(0.18)).frame(width: bar, height: 4).overlay(alignment: .leading) {
                Capsule().fill(limit.severity ?? providerTint(report.provider)).frame(width: bar * (shown ?? 0), height: 4)
            }
            Text(resets).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                .frame(width: 48, alignment: .trailing)
            Text(limit.compactPercent(remaining: remaining) + (remaining ? " left" : ""))
                .fontWeight(.semibold).monospacedDigit().foregroundStyle(limit.severity ?? .white).lineLimit(1)
                .frame(width: remaining ? 60 : 36, alignment: .trailing)
        }
        .font(.system(size: 12)).frame(height: Sheet.row).contentShape(Rectangle())
        .help(details).accessibilityElement(children: .combine)
    }
}
