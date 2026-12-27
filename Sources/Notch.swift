import AppKit
import SwiftUI

/// The camera housing of a display, in screen coordinates.
struct NotchArea: Equatable {
    let size: CGSize
    let top: CGPoint            // middle of the top edge
    let available: CGFloat      // usable height below the top edge

    init?(_ screen: NSScreen) {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX else { return nil }
        size = CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
        top = CGPoint(x: (left.maxX + right.minX) / 2, y: screen.frame.maxY)
        available = screen.frame.maxY - screen.visibleFrame.minY
    }

    func frame(_ size: CGSize) -> NSRect {
        NSRect(x: top.x - size.width / 2, y: top.y - size.height, width: size.width, height: size.height)
    }
}

@MainActor
final class NotchModel: ObservableObject {
    enum Phase { case collapsed, peek, full }

    @Published var phase = Phase.collapsed
    @Published var housing = CGSize.zero
    @Published var collapsed = CGSize.zero
    @Published var peek = CGSize.zero
    @Published var full = CGSize.zero

    func size(_ phase: Phase) -> CGSize {
        switch phase {
        case .collapsed: collapsed
        case .peek: peek
        case .full: full
        }
    }
}

private final class NotchPanel: NSPanel {
    var cancel: (() -> Void)?
    /// Only the opened panel takes the keyboard, never a hover or launch.
    var takesKeyboard = false
    override var canBecomeKey: Bool { takesKeyboard }
    // AppKit would otherwise push the window below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { cancel?() }
}

private final class NotchHost: NSHostingView<NotchView> {
    // The panel is usually not key, and the first click should already count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns hover tracking, because a hosting view manages its own tracking areas.
private final class NotchContainer: NSView {
    private let entered: () -> Void

    init(_ content: NSView, entered: @escaping () -> Void) {
        self.entered = entered
        super.init(frame: .zero)
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { entered() }
}

/// Usage around the camera housing: always visible, peeks on hover, opens on click.
@MainActor
final class NotchController: NSObject {
    private static let animation: TimeInterval = 0.32

    private let store: UsageStore
    private let model = NotchModel()
    private var area: NotchArea?
    private var panel: NotchPanel?
    private var hover: Timer?
    private var outside = 0
    private var clicks: Any?
    private var shrink: DispatchWorkItem?
    var changed: (() -> Void)?

    init(store: UsageStore) {
        self.store = store
        super.init()
    }

    static var hasNotch: Bool { NSScreen.screens.contains { NotchArea($0) != nil } }
    /// The menu bar item cannot be hidden per display, so it stays while any display lacks a notch.
    static var coversEveryDisplay: Bool { !NSScreen.screens.isEmpty && NSScreen.screens.allSatisfy { NotchArea($0) != nil } }

    var isShown: Bool { panel != nil }
    var isOpen: Bool { model.phase == .full }

    /// Matches the panel to the current displays, preference and usage.
    func update() {
        guard store.notch, let area = NSScreen.screens.lazy.compactMap(NotchArea.init).first else { return remove() }
        let moved = area != self.area
        self.area = area
        let old = model.size(model.phase)
        measure(area)
        if panel == nil { create() }
        if moved { place(model.size(model.phase)) }
        else if old != model.size(model.phase) { resize(from: old) }
    }

    func toggle() { go(isOpen ? .collapsed : .full) }

    private func create() {
        let panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua) // the housing is black in either appearance
        panel.cancel = { [weak self] in self?.go(.collapsed) }
        let host = NotchHost(rootView: NotchView(store: store, model: model) { [weak self] in self?.toggle() })
        host.sizingOptions = []
        panel.contentView = NotchContainer(host) { [weak self] in self?.pointerEntered() }
        self.panel = panel
        place(model.size(model.phase))
        panel.orderFrontRegardless()
    }

    private func remove() {
        guard let panel else { return }
        stopTracking()
        shrink?.cancel()
        model.phase = .collapsed
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        area = nil
    }

    // MARK: Layout

    private func measure(_ area: NotchArea) {
        let sides = store.notchSides
        let shoulder = ceil(max(sides.left.width, sides.right.width)) + NotchView.shoulderPadding
        let rows = store.highlights.count + (store.highlights.isEmpty || store.error != nil ? 1 : 0)
        let collapsed = CGSize(width: area.size.width + 2 * shoulder, height: area.size.height)
        let peek = CGSize(width: max(320, collapsed.width), height: area.size.height + 14 + CGFloat(rows) * CompactRow.height)
        let full = store.insights
            ? CGSize(width: 380, height: min(440, area.available - 24))
            : CGSize(width: 340, height: min(area.size.height + store.compactHeight, area.available - 24))
        // Assign only real changes: each one redraws.
        if model.housing != area.size { model.housing = area.size }
        if model.collapsed != collapsed { model.collapsed = collapsed }
        if model.peek != peek { model.peek = peek }
        if model.full != full { model.full = full }
    }

    private func place(_ size: CGSize) {
        guard let area, let panel else { return }
        shrink?.cancel()
        panel.setFrame(area.frame(size), display: true)
    }

    /// The window covers both sizes while the shape animates, then shrinks so it never blocks clicks beside it.
    private func resize(from old: CGSize) {
        let new = model.size(model.phase)
        place(CGSize(width: max(old.width, new.width), height: max(old.height, new.height)))
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            place(model.size(model.phase))
        }
        shrink = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.animation + 0.1, execute: work)
    }

    // MARK: Phases

    private func go(_ phase: NotchModel.Phase) {
        guard let panel, model.phase != phase else { return }
        stopTracking()
        let old = model.size(model.phase)
        if phase != .collapsed { store.refresh(ifOlderThan: 30) }
        if phase == .full { store.insights = false }
        if let area { measure(area) }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(still ? nil : .smooth(duration: Self.animation)) { model.phase = phase }
        resize(from: old)
        panel.takesKeyboard = phase == .full
        switch phase {
        case .collapsed: panel.resignKey()
        case .peek: track()
        case .full:
            panel.makeKey()
            clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.go(.collapsed) }
            }
        }
        changed?()
    }

    private func pointerEntered() {
        if model.phase == .collapsed, hover == nil { track() }
    }

    /// Exit events can be lost, so the real pointer position decides when a peek starts and ends.
    private func track() {
        outside = 0
        let timer = Timer(timeInterval: 0.12, target: self, selector: #selector(checkPointer), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        hover = timer
    }

    private func stopTracking() {
        hover?.invalidate()
        hover = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
    }

    @objc private func checkPointer() {
        guard let area else { return }
        // The pointer rests exactly on the top edge of the screen, which NSRect excludes.
        let inside = area.frame(model.size(model.phase)).insetBy(dx: -1, dy: -1).contains(NSEvent.mouseLocation)
        if model.phase == .collapsed {
            if inside { go(.peek) } else { stopTracking() }
        } else if inside {
            outside = 0
        } else {
            outside += 1
            if outside >= 2 { go(.collapsed) }
        }
    }
}

// MARK: - Content

/// Icon and figure beside the housing, kept narrow to leave the menu bar free.
struct NotchSide {
    static var font: NSFont { .monospacedDigitSystemFont(ofSize: 12, weight: .semibold) }
    static let iconWidth: CGFloat = 16
    static let gap: CGFloat = 4

    var provider: String?
    var symbol: String?
    var tint = Color.white
    var text = ""
    var color = Color.white

    var width: CGFloat {
        let icon = provider != nil || symbol != nil
        let label = text.isEmpty ? 0 : (text as NSString).size(withAttributes: [.font: Self.font]).width
        return label + (icon ? Self.iconWidth : 0) + (icon && !text.isEmpty ? Self.gap : 0)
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
    /// One limit puts its icon left and figure right. With several pins, the first two take a side each.
    var notchSides: (left: NotchSide, right: NotchSide) {
        let shown = selections.prefix(2)
        var left: NotchSide, right: NotchSide
        if let (report, limit) = shown.first {
            left = NotchSide(provider: report.provider)
            right = shown.count > 1 ? NotchSide(provider: shown[1].0.provider) : NotchSide()
            let figure = limit.compactPercent(remaining: remaining), color = limit.severity ?? .white
            if shown.count > 1 {
                (left.text, left.color) = (figure, color)
                (right.text, right.color) = (shown[1].1.compactPercent(remaining: remaining), shown[1].1.severity ?? .white)
            } else {
                (right.text, right.color) = (figure, color)
            }
        } else {
            left = NotchSide(symbol: "gauge.with.dots.needle.67percent")
            right = NotchSide(text: "–")
        }
        if error != nil { (left.provider, left.symbol, left.tint) = (nil, "exclamationmark.triangle.fill", .orange) }
        return (left, right)
    }

    /// Height of the opened list below the housing.
    var compactHeight: CGFloat {
        let groups = (snapshot?.reports ?? []).map(\.limits.count).filter { $0 > 0 }
        guard !groups.isEmpty else { return 110 }
        return 20 + CGFloat(groups.reduce(0, +)) * CompactRow.height + CGFloat(groups.count - 1) * CompactRow.groupGap
            + (error == nil ? 0 : 24)
    }

    /// Limits shown on hover: the pins, or the three most used.
    var highlights: [(Report, Limit)] {
        let pinned = pinned
        if !pinned.isEmpty { return pinned }
        let all = (snapshot?.reports ?? []).flatMap { report in report.limits.map { (report, $0) } }
        return Array(all.filter { $0.1.amount.fraction != nil }
            .sorted { ($0.1.amount.fraction ?? 0) > ($1.1.amount.fraction ?? 0) }.prefix(3))
    }
}

/// Flat against the top edge with small outward curves, like the housing itself.
private struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let left = rect.minX + top, right = rect.maxX - top
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + top), control: CGPoint(x: left, y: rect.minY))
            path.addLine(to: CGPoint(x: left, y: rect.maxY - bottom))
            path.addQuadCurve(to: CGPoint(x: left + bottom, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
            path.addLine(to: CGPoint(x: right - bottom, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - bottom), control: CGPoint(x: right, y: rect.maxY))
            path.addLine(to: CGPoint(x: right, y: rect.minY + top))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
            path.closeSubpath()
        }
    }
}

struct NotchView: View {
    static let shoulderPadding: CGFloat = 20 // outer curve and margin, plus a gap to the housing

    @ObservedObject var store: UsageStore
    @ObservedObject var model: NotchModel
    let open: () -> Void

    var body: some View {
        let phase = model.phase
        let size = model.size(phase)
        let shape = NotchShape(top: phase == .full ? 10 : 6, bottom: phase == .collapsed ? 10 : 18)
        ZStack(alignment: .top) {
            Color.black
            if phase == .full {
                UsageView(store: store, notch: model.housing)
                    .padding(.horizontal, 10)
                    .frame(width: model.full.width, height: model.full.height)
                    .transition(.opacity)
            } else {
                Button(action: open) {
                    VStack(spacing: 0) {
                        shoulders
                        if phase == .peek { peek.transition(.opacity) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("OMP Usage. " + store.statusParts.map(\.detail).joined(separator: ". "))
                .accessibilityHint("Shows all limits")
                .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipShape(shape)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
    }

    private var shoulders: some View {
        let sides = store.notchSides
        return HStack(spacing: 0) {
            side(sides.left).frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: model.housing.width)
            side(sides.right).frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.horizontal, 13).frame(height: model.housing.height)
    }

    private func side(_ side: NotchSide) -> some View {
        HStack(spacing: NotchSide.gap) {
            if let provider = side.provider {
                ProviderIcon(provider: provider, size: 14).frame(width: NotchSide.iconWidth)
            } else if let symbol = side.symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(side.tint)
                    .frame(width: NotchSide.iconWidth)
            }
            if !side.text.isEmpty { Text(side.text).font(Font(NotchSide.font)).foregroundStyle(side.color) }
        }.lineLimit(1).fixedSize()
    }

    private var peek: some View {
        let highlights = store.highlights
        return VStack(spacing: 0) {
            ForEach(Array(highlights.enumerated()), id: \.offset) { _, item in
                CompactRow(report: item.0, limit: item.1, remaining: store.remaining, now: .now)
            }
            if highlights.isEmpty || store.error != nil {
                Text(store.error ?? (store.refreshing ? "Checking usage…" : "No usage reported"))
                    .font(.system(size: 12)).foregroundStyle(store.error == nil ? Color.secondary : Color.orange)
                    .lineLimit(1).minimumScaleFactor(0.8).frame(height: CompactRow.height)
            }
        }.padding(.horizontal, 17).padding(.top, 4)
    }
}

/// One limit on a single line: provider icon, name, bar, time to reset, percentage.
struct CompactRow: View {
    static let height: CGFloat = 22
    static let groupGap: CGFloat = 6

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
        let bar: CGFloat = remaining ? 40 : 56
        HStack(spacing: 8) {
            ProviderIcon(provider: report.provider, size: 14)
            Text(name).foregroundStyle(.white).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Capsule().fill(.white.opacity(0.18)).frame(width: bar, height: 4).overlay(alignment: .leading) {
                Capsule().fill(limit.severity ?? providerTint(report.provider)).frame(width: bar * (shown ?? 0), height: 4)
            }
            Text(resets).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                .frame(width: 50, alignment: .trailing)
            Text(limit.compactPercent(remaining: remaining) + (remaining ? " left" : ""))
                .fontWeight(.semibold).monospacedDigit().foregroundStyle(limit.severity ?? .white).lineLimit(1)
                .frame(width: remaining ? 58 : 36, alignment: .trailing)
        }
        .font(.system(size: 12)).frame(height: Self.height).contentShape(Rectangle())
        .help(details).accessibilityElement(children: .combine)
    }
}
