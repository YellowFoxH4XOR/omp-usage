import SwiftUI
import ServiceManagement

extension UsageStore {
    /// Estimated height of the usage panel. `chrome` is everything except the filter row and reports.
    func panelHeight(chrome: CGFloat, limit: CGFloat) -> CGFloat {
        if insights { return min(640, limit) }
        guard snapshot?.reports.isEmpty == false else { return min(236, limit) }
        let chips: CGFloat = (snapshot?.providers.count ?? 0) > 1 ? 36 : 0
        var height = chrome + chips
        for (_, report) in visibleReports {
            let quantities = report.limits.filter { $0.amount.quantity != nil }.count
            height += 58 + CGFloat(max(1, report.limits.count) * 33 + quantities * 17)
            if (report.resetCredits?.availableCount ?? 0) > 0 { height += 21 }
        }
        return min(height, 700, limit)
    }
}

extension Limit {
    /// Warning color for high usage, or nil when there is nothing to warn about.
    var severity: Color? {
        let used = amount.fraction ?? 0
        if used >= 0.95 || status == "exhausted" { return .red }
        if used >= 0.8 || status == "warning" { return .orange }
        return nil
    }
}

func providerStyle(_ id: String) -> (icon: String, tint: Color) {
    switch id {
    case "anthropic": ("sun.max.fill", Color(red: 0.82, green: 0.4, blue: 0.24))
    case "github-copilot": ("eyeglasses", .purple)
    case "opencode-go": ("terminal.fill", .blue)
    case "openai-codex": ("chevron.left.forwardslash.chevron.right", .teal)
    default: ("cpu", .indigo)
    }
}

func countdown(_ reset: Date, _ now: Date) -> String {
    let minutes = Int(ceil(reset.timeIntervalSince(now) / 60))
    if minutes <= 0 { return "Reset due" }
    if minutes < 60 { return "Resets in \(minutes)m" }
    if minutes < 1440 { return "Resets in \(minutes / 60)h \(minutes % 60)m" }
    return "Resets in \(minutes / 1440)d \(minutes / 60 % 24)h"
}

struct UsageView: View {
    @ObservedObject var store: UsageStore
    /// Size of the camera housing when shown around it, or nil in the popover.
    var notch: CGSize?
    @AppStorage("showAccounts") private var showAccounts = false
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    private let accent = Color.indigo

    var body: some View {
        VStack(spacing: 0) {
            header
            if let snapshot = store.snapshot, !snapshot.reports.isEmpty {
                if let error = store.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).padding(.bottom, 8)
                }
                if store.insights, let checked = store.checked {
                    InsightsView(model: store.insightsModel, snapshot: snapshot, checked: checked)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if notch != nil {
                    compact(snapshot)
                } else {
                    filters(snapshot)
                    TimelineView(.periodic(from: .now, by: 30)) { clock in
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(store.visibleReports, id: \.offset) { item in
                                    account(item.element, index: item.offset, now: clock.date)
                                }
                            }.padding(.horizontal, 12).padding(.bottom, 6)
                        }.scrollBounceBehavior(.basedOnSize)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    if store.refreshing && store.error == nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: store.missing ? "terminal" : "chart.bar.xaxis")
                            .font(.system(size: 28)).foregroundStyle(.secondary)
                    }
                    Text(store.error ?? (store.refreshing ? "Checking usage…" : "No usage reported"))
                        .font(.headline).multilineTextAlignment(.center)
                }.padding(.horizontal).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if notch == nil { footer }
        }
        .buttonStyle(.plain)
        .background(notch == nil ? Color(nsColor: .windowBackgroundColor) : .clear)
        .alert("Launch at Login", isPresented: Binding(get: { loginError != nil }, set: { if !$0 { loginError = nil } })) {
            Button("OK") { loginError = nil }
        } message: { Text(loginError ?? "") }
    }

    @ViewBuilder private var header: some View {
        if let notch {
            // Only the space on either side of the housing is visible.
            HStack(spacing: 0) {
                refreshButton(20).frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: notch.width)
                HStack(spacing: 6) {
                    insightsButton(20)
                    settings(20)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }.padding(.horizontal, 10).frame(height: notch.height).padding(.bottom, 6)
        } else {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("OMP Usage").font(.system(size: 16, weight: .semibold))
                    if let checked = store.checked {
                        Text("Checked \(checked, style: .time) · Auto-refresh").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                insightsButton(28)
                refreshButton(28)
                settings(28)
            }.padding(.leading, 10).padding(.trailing, 16).frame(height: 64)
        }
    }

    private func insightsButton(_ size: CGFloat) -> some View {
        Button { store.insights.toggle() } label: {
            Image(systemName: "chart.xyaxis.line")
                .foregroundStyle(store.insights ? Color.white : Color.primary)
                .frame(width: size, height: size)
                .background(store.insights ? AnyShapeStyle(accent) : AnyShapeStyle(.quaternary), in: Circle())
        }.disabled(store.snapshot == nil).help(store.insights ? "Back to usage" : "Show insights")
    }

    private func refreshButton(_ size: CGFloat) -> some View {
        Button { store.refresh() } label: {
            Group {
                if store.refreshing { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }.frame(width: size, height: size).background(.quaternary, in: Circle())
        }.disabled(store.refreshing).help("Refresh usage").keyboardShortcut("r")
    }

    private func settings(_ size: CGFloat) -> some View {
        Menu {
            if notch != nil {
                if let checked = store.checked { Text("Checked \(checked, style: .time)") }
                if !store.pins.isEmpty { Button("Unpin All") { store.clearPins() } }
                Divider()
            }
            Picker("Show Usage As", selection: $store.remaining) {
                Text("Used").tag(false)
                Text("Remaining").tag(true)
            }.pickerStyle(.inline)
            Toggle("Show Account Names", isOn: $showAccounts)
            if NotchController.hasNotch { Toggle("Show in Notch", isOn: $store.notch) }
            Divider()
            AlertSettings()
            ShortcutSettings(shortcut: store.shortcut)
            Divider()
            Toggle("Launch at Login", isOn: Binding(get: { loginStatus == .enabled }, set: setLogin))
            if loginStatus == .requiresApproval {
                Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Divider()
            Button("About OMP Usage") { NSApp.orderFrontStandardAboutPanel(nil) }
            if notch != nil { Button("Quit OMP Usage") { NSApp.terminate(nil) }.keyboardShortcut("q") }
        } label: {
            Image(systemName: "ellipsis").frame(width: size, height: size).background(.quaternary, in: Circle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Settings")
    }

    /// Every limit on its own line, grouped by account.
    private func compact(_ snapshot: Snapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { clock in
            ScrollView {
                VStack(spacing: CompactRow.groupGap) {
                    ForEach(Array(snapshot.reports.enumerated()).filter { !$0.element.limits.isEmpty }, id: \.offset) { index, report in
                        VStack(spacing: 0) {
                            ForEach(report.limits) { limit in
                                HStack(spacing: 4) {
                                    CompactRow(report: report, limit: limit, ordinal: snapshot.ordinal(at: index),
                                               remaining: store.remaining, now: clock.date)
                                    pinButton(limit, key: report.key(for: limit), size: 10)
                                }
                            }
                        }
                    }
                }.padding(.leading, 12).padding(.trailing, 6)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func pinButton(_ limit: Limit, key: String, size: CGFloat) -> some View {
        let pinned = store.isPinned(key)
        let blocked = !pinned && !store.canAddPin
        return Button { store.togglePin(key) } label: {
            Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: size))
                .foregroundStyle(pinned ? accent : Color.secondary)
                .frame(width: 20, height: 22).contentShape(Rectangle())
        }.disabled(blocked || limit.amount.fraction == nil).opacity(limit.amount.fraction == nil ? 0 : 1)
        .help(pinned ? "Unpin" : blocked ? "Up to \(UsageStore.maxPins) limits can be pinned"
              : "Show \(limit.label) in the \(notch == nil ? "menu bar" : "notch")")
    }

    @ViewBuilder private func filters(_ snapshot: Snapshot) -> some View {
        let providers = snapshot.providers
        if providers.count > 1 {
            let active = store.activeFilter
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    chip("All", tint: accent, selected: active.isEmpty) { store.filter = "" }
                    ForEach(providers, id: \.provider) { report in
                        let tint = providerStyle(report.provider).tint
                        chip(report.names.short, tint: tint, selected: active == report.provider) {
                            store.filter = report.provider
                        }
                    }
                }.padding(.horizontal, 12)
            }.scrollIndicators(.hidden).padding(.bottom, 8)
        }
    }

    private func chip(_ title: String, tint: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.medium)).lineLimit(1)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(selected ? AnyShapeStyle(tint) : AnyShapeStyle(.quaternary), in: Capsule())
        }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { loginError = error.localizedDescription }
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if store.snapshot?.reports.isEmpty == false && !store.insights {
                let count = store.pinned.count
                if count == 0 {
                    Image(systemName: "arrow.up.right.circle")
                    Text(store.pins.isEmpty ? "Menu bar: most used limit" : "Pins unavailable · showing most used")
                } else {
                    Image(systemName: "pin.fill").foregroundStyle(accent)
                    Text("\(count) pinned to menu bar")
                }
                if !store.pins.isEmpty {
                    Button("Unpin All") { store.clearPins() }.foregroundStyle(accent)
                }
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 40)
    }

    private func account(_ report: Report, index: Int, now: Date) -> some View {
        let style = providerStyle(report.provider)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: style.icon).foregroundStyle(style.tint)
                    .frame(width: 22, height: 22).background(style.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                Text(report.names.full).font(.headline).fixedSize()
                    .help(report.fetchedAt.map { "Reported \(Date(timeIntervalSince1970: $0 / 1000).formatted())" } ?? report.names.full)
                if let plan = report.plan, !plan.isEmpty, plan != report.names.full {
                    Text(plan).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer(minLength: 0)
                if showAccounts, let identity = report.account {
                    Text(identity).font(.caption).foregroundStyle(.secondary).truncationMode(.middle).help(identity)
                } else if let ordinal = store.snapshot?.ordinal(at: index) {
                    Text("Account \(ordinal)").font(.caption).foregroundStyle(.secondary)
                }
            }.lineLimit(1).padding(.bottom, 6)
            if report.limits.isEmpty { Text("No limits reported").foregroundStyle(.secondary) }
            ForEach(report.limits) { limit in
                let key = report.key(for: limit)
                limitRow(limit, key: key, tint: style.tint, now: now)
            }
            if let resets = report.resetCredits, let count = resets.availableCount, count > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise.circle")
                    Text("\(count) saved \(count == 1 ? "reset" : "resets")")
                    if let ready = resets.redeemableCount { Text("· \(ready) usable now") }
                }.foregroundStyle(.secondary).font(.caption).padding(.top, 7)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.07)))
    }

    private func limitRow(_ limit: Limit, key: String, tint: Color, now: Date) -> some View {
        let remaining = store.remaining
        let used = limit.amount.fraction
        let fraction = used.map { remaining ? max(0, 1 - $0) : $0 }
        let danger = limit.severity == .red
        let color = limit.severity ?? tint
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(limit.label).lineLimit(1).help(limit.label)
                    Spacer(minLength: 0)
                    if let reset = limit.reset {
                        Text(countdown(reset, now)).font(.caption).foregroundStyle(.secondary)
                            .help(reset.formatted(date: .abbreviated, time: .shortened))
                    }
                    Text(limit.amount.percentage(remaining: remaining) ?? limit.status ?? "—")
                        .fontWeight(.semibold).monospacedDigit().foregroundStyle(danger ? .red : Color.primary)
                        .frame(minWidth: 46, alignment: .trailing)
                    if remaining, fraction != nil { Text("left").font(.caption).foregroundStyle(.secondary) }
                }
                if let fraction {
                    GeometryReader { bounds in
                        Capsule().fill(.primary.opacity(0.08)).overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: bounds.size.width * min(1, max(0, fraction)))
                        }
                    }.frame(height: 4)
                }
                if let quantity = limit.amount.quantity {
                    Text(quantity).font(.caption).foregroundStyle(.secondary)
                }
            }
            if used != nil {
                pinButton(limit, key: key, size: 12)
            }
        }.padding(.vertical, 4)
    }
}
